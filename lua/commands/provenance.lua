-- commands/provenance — build and verify the book's seal.
--
-- Design: kwik5-siteground docs/provenance-plan.md. User-facing: docs/guides/08-provenance.md.
-- The name is deliberate: the file is a *provenance document*, each signature is an
-- *attestation*, and "seal" is what we call the result — never "receipt", which asserts a
-- transaction between two parties and collides with 領収書 (a payment receipt).
--
-- Five of these verbs exist and are local-only:
--
--   build [dir]      hash the tree, write <dir>/book.provenance.json, sign with the device key
--   verify <file>    re-hash what is on disk, check the signature, report per artifact
--   link / unlink    add or remove `holder` (a public key, never a name) and re-sign
--   colophon [dir]   write the credits page (奥付) that prints the seal — opt-in, because printed
--   attest [dir]     ask the cloud for its half: `POST /v1/attest`, render hashes only, never a file
--   anchor [dir]     submit the one 32-byte leaf: `POST /v1/anchors/leaf`
--
-- `build`, `verify`, `link`, `unlink` and `colophon` are local and offline; they are the majority of the
-- work and they never need an account. `attest` and `anchor` are the two cloud verbs, and they are the
-- only ones that talk to the network — hashes out, a signature back. The service keeps no copy of the
-- document (docs/provenance-plan.md §2), so an unattested, unanchored seal leaves no trace at all.

local args = require("lib.args")
local log = require("lib.log")
local seal = require("lib.seal")

local M = {}

-- Not in the §13 taxonomy yet: a verification problem is neither a usage error nor a
-- doctor failure (SPEC.md §13, extended with 11 for this command).
local EXIT_VERIFY_FAILED = 11
local EXIT_NETWORK = 4

local USAGE = {
  "usage: kwik provenance build [<dir>] [--out <file>] [--include <glob>] [--exclude <glob>]",
  "       kwik provenance build [<dir>] --json",
  "       kwik provenance verify <file> [--dir <project>] [--no-files] [--json]",
  "       kwik provenance colophon [<dir>] --name <credit> [--title …] [--imprint …] [--edition …]",
  "       kwik provenance link [<dir>]",
  "       kwik provenance unlink [<dir>]",
  "       kwik provenance attest [<dir>] [--endpoint <url>] [--json]",
  "       kwik provenance anchor [<dir>] [--endpoint <url>] [--json]",
  "       kwik provenance publish [<dir>] [--endpoint <url>]      list this book in the club index",
  "       kwik provenance withdraw <bk_…> [--endpoint <url>]     remove a listing",
  "",
  "  build     hash everything under <dir>, write book.provenance.json, sign it locally",
  "  verify    re-hash the files and check the signature; 0 ok, 11 found a problem",
  "  attest    ask the cloud for its half (render hashes only); writes book.provenance.cloud.json",
  "  anchor    submit the one 32-byte leaf; the manifest publishes it unchanged",
  "  publish   list a sealed book in the club index (needs `link` first); withdraw removes it",
  "  colophon  write the credits page (奥付) that prints the seal; printed in the book, so opt-in",
  "  link      publish your public key as `holder` so a book can count towards a membership",
  "  unlink    remove `holder` and re-sign",
}

local function usage()
  for _, line in ipairs(USAGE) do
    print(line)
  end
  return 1
end

-- args.list returns {} for an absent flag, and an empty include list would mean
-- "include nothing" — which is how this command first refused to seal a directory
-- that plainly had four files in it. Absent has to stay absent.
local function flags_list(ctx, name)
  local list = args.list(ctx, name)
  if type(list) ~= "table" or #list == 0 then return nil end
  return list
end

local function dirname(path)
  local d = path:match("^(.*)/[^/]+$")
  return d or "."
end

local NOUN = function(n) return n == 1 and "artifact" or "artifacts" end

-- ── build ────────────────────────────────────────────────────────────────────

local function build(ctx)
  local root = ctx.positional[1] or "."
  if not kwik.fs.is_dir(root) then
    log.failure(1, "not a directory: " .. root, "kwik provenance build <dir>")
  end

  local out = ctx.flags.out or (root == "." and seal.DOC_NAME or (root:gsub("/+$", "") .. "/" .. seal.DOC_NAME))

  local doc, meta = seal.build(root, {
    include = flags_list(ctx, "include"),
    exclude = flags_list(ctx, "exclude"),
    out = out,
    sign = ctx.flags["no-sign"] ~= true,
  })
  if not doc then
    log.failure(1, "cannot seal " .. root .. ": " .. tostring(meta), "kwik provenance build <dir>")
  end

  local wrote, werr = seal.write(out, doc)
  if not wrote then
    log.failure(1, "cannot write " .. out .. ": " .. tostring(werr), "check the path and permissions")
  end

  local leaf = seal.leaf(doc)

  if ctx.flags.json == true then
    print(kwik.json_encode({ document = doc, path = out, leaf = leaf, skipped = meta.skipped }))
    return 0
  end

  log.ok("sealed %d %s under %s", meta.count, NOUN(meta.count), root)
  log.note("book id   %s", doc.book_id)
  log.note("issuer    %s (device key %s)", doc.issuer, tostring(meta.kid or "unsigned"))
  log.note("leaf      %s", leaf)
  if meta.skipped > 0 then
    log.note("skipped   %d ignored path(s) — .git, node_modules, logs and seal files", meta.skipped)
  end
  log.note("wrote     %s", out)
  if meta.kid then
    log.note("nothing left this machine: the document is yours, and only `attest` would send hashes")
  end
  return 0
end

-- ── verify ───────────────────────────────────────────────────────────────────

local function verify(ctx)
  local path = ctx.positional[1]
  if not path then
    return usage()
  end
  local anchor = nil
  if ctx.flags.anchor == true then
    anchor = select(1, seal.anchor_check(seal.read(path), { endpoint = ctx.flags["base-url"] }))
  end

  local doc, err, raw = seal.read(path)
  if not doc then
    log.failure(1, tostring(err), "kwik provenance verify <book.provenance.json>")
  end

  local dir = ctx.flags.dir or dirname(path)

  -- The cloud's half lives beside the local document. When it is there, both are checked; when it
  -- is not, an unsealed book is still a verifiable book (the local issuer is the one that made it).
  local cloud = nil
  local cloud_raw = nil
  local cloud_path = seal.cloud_path(path)
  if kwik.fs.exists(cloud_path) then
    local loaded, cerr, craw = seal.read(cloud_path)
    if loaded then
      cloud = loaded
      cloud_raw = craw
    else
      log.warn("%s is unreadable: %s", cloud_path, tostring(cerr))
    end
  end

  local report = seal.verify(doc, {
    dir = dir,
    raw = raw,
    cloud = cloud,
    cloud_raw = cloud_raw,
    check_files = ctx.flags["no-files"] ~= true,
  })

  local bad_files = 0
  for _, entry in ipairs(report.artifacts) do
    if entry.state ~= "ok" then bad_files = bad_files + 1 end
  end
  if bad_files > 0 then
    report.problems[#report.problems + 1] = bad_files .. " artifact(s) no longer match the document"
    report.ok = false
  end

  -- "not published yet" is the retry class, and it must never read as verified: a script that
  -- treats 0 as "the timestamp holds" would be wrong for a day that has no manifest at all.
  local anchor_missing = anchor ~= nil and anchor.found ~= true
  local function verdict()
    if not report.ok then return EXIT_VERIFY_FAILED end
    if anchor_missing then return EXIT_NETWORK end
    return 0
  end

  if ctx.flags.json == true then
    report.anchor = anchor
    print(kwik.json_encode(report))
    return verdict()
  end

  log.step("verify %s", path)
  if report.signature == "ok" then
    log.ok("signature ok (%s, device key %s)", doc.issuer or "unknown", tostring(report.kid))
  elseif report.signature == "invalid" then
    log.fail("signature INVALID — the document was edited after it was sealed")
  else
    log.warn("the document is not signed")
  end

  local total = #(doc.artifacts or {})
  if #report.artifacts > 0 then
    log.note("artifacts %d/%d ok", total - bad_files, total)
    for _, entry in ipairs(report.artifacts) do
      if entry.state == "mismatch" then
        log.fail("%s  changed since it was sealed", entry.role)
      elseif entry.state == "missing" then
        log.warn("%s  not found under %s", entry.role, dir)
      end
    end
  else
    log.note("artifacts %d (not checked against disk; --no-files)", total)
  end

  -- Which issuer stands behind which row. A reader trusts a render row to the strength of the GPU's
  -- own record and an assembly row to the strength of the local key; printing the split is the whole
  -- point of having two issuers (`docs/provenance-plan.md` §4.3).
  do
    local counts = { render = 0, assembly = 0, other = 0 }
    for _, artifact in ipairs(doc.artifacts or {}) do
      local source = artifact.source
      if source ~= "render" and source ~= "assembly" then source = "other" end
      counts[source] = counts[source] + 1
    end
    log.note("issuers   render %d (kwik cloud%s) · assembly %d (kwik) · unscoped %d",
      counts.render, cloud and "" or ", not attested", counts.assembly, counts.other)
  end

  if report.cloud then
    local cloud_state = report.cloud.signature == "ok" and "ok" or report.cloud.signature
    log.note("cloud     %s · %d render row(s) attested · %d unverified", cloud_state,
      report.cloud.render, report.cloud.unverified)
  end

  log.note("book id   %s", tostring(doc.book_id))
  if anchor then
    if anchor.found then
      log.note("anchor    leaf present in %s (%d document(s), root %s%s)", anchor.day, anchor.count,
        tostring(anchor.root):sub(1, 12) .. "…", anchor.root_ok and ", recomputed ok" or ", ROOT MISMATCH")
      if not anchor.root_ok then
        report.problems[#report.problems + 1] =
          "the published manifest does not match its own root — do not trust that day"
        report.ok = false
      end
    else
      log.warn("anchor    not found in %s", table.concat(anchor.tried or {}, ", "))
      log.note("the document itself is verifiable; only the timestamp is missing (submit the leaf with `kwik provenance anchor`)")
    end
  else
    log.note("anchored  %s", doc.anchor and tostring(doc.anchor.day) or "no — the date is claimed, not proven")
  end
  for _, problem in ipairs(report.problems) do
    log.fail("%s", problem)
  end
  log.note("provenance is not authorship")

  return verdict()
end

-- ── link / unlink ────────────────────────────────────────────────────────────

local function relink(ctx, link)
  local target = ctx.positional[1] or "."
  local path = target
  if kwik.fs.is_dir(target) then
    path = target:gsub("/+$", "") .. "/" .. seal.DOC_NAME
  end
  if not kwik.fs.exists(path) then
    log.failure(1, "no seal at " .. path, "run `kwik provenance build` there first")
  end

  local doc, err = seal.read(path)
  if not doc then
    log.failure(1, tostring(err), "kwik provenance verify " .. path)
  end

  local pk
  if link then
    local kerr
    pk, kerr = seal.holder_pk()
    if not pk then
      log.failure(1, "cannot read the device key: " .. tostring(kerr), "kwik doctor")
    end
    doc.holder = { alg = "ed25519", pk = pk }
  else
    doc.holder = nil
  end

  local key = seal.key()
  if not key then
    log.failure(1, "cannot read the device key", "kwik doctor")
  end
  doc.seal = nil
  local sealed, serr = seal.seal(doc, key)
  if not sealed then
    log.failure(1, "cannot re-sign: " .. tostring(serr), "kwik provenance build")
  end
  seal.write(path, doc)

  if link then
    log.ok("linked %s", path)
    log.note("holder    %s (a public key — no name, no email)", seal.kid(pk))
    log.note("what this reveals: that books carrying this key are yours. `unlink` removes it from your document; "
      .. "`kwik provenance withdraw <bk_…>` removes a club-index listing")
  else
    log.ok("unlinked %s", path)
    log.note("the document was re-issued and re-signed; previously anchored days keep their hash and prove nothing")
  end
  return 0
end

-- ── colophon (奥付) ─────────────────────────────────────────────────────────────

-- The seal's visible face: a page at the back of the book carrying the credits and the seal line.
--
-- Two things make this a *third* consent, not an extension of `link` (membership-model.md §2c):
-- it prints a **name**, and it ships **inside the book**. So it is opt-in per book, it refuses
-- without --name, and it says what cannot be undone.
local function colophon(ctx)
  local target = ctx.positional[1] or "."
  local dir = kwik.fs.is_dir(target) and target:gsub("/+$", "") or dirname(target)
  local name = ctx.flags.name
  if type(name) ~= "string" or name == "" then
    log.failure(1, "a colophon prints a name, and only you can supply it",
      "kwik provenance colophon <dir> --name \"A. Author\" [--imprint …] [--edition …]")
  end

  local path = dir .. "/" .. seal.DOC_NAME
  if not kwik.fs.exists(path) then
    log.failure(1, "no seal at " .. path, "run `kwik provenance build` first, then add the colophon")
  end
  local doc, err = seal.read(path)
  if not doc then log.failure(1, tostring(err), "kwik verify " .. path) end

  -- Everything printed here was supplied by the member or read from their own document. Nothing is
  -- filled in from our records: we do not have their name, and that was the point (§2b).
  local page = {
    v = 1,
    role = "page/colophon",
    title = ctx.flags.title,
    credit = name,
    imprint = ctx.flags.imprint,
    edition = ctx.flags.edition,
    issued_at = doc.issued_at,
    pipeline = doc.pipeline,
    seal = { book_id = doc.book_id, kid = doc.seal and doc.seal.kid, line = "verify with `kwik verify`" },
  }

  kwik.fs.mkdir(dir .. "/page")
  local json_path = dir .. "/page/colophon.json"
  local text_path = dir .. "/page/colophon.txt"
  seal.write(json_path, page)

  local lines = {}
  if page.title and page.title ~= "" then lines[#lines + 1] = page.title end
  lines[#lines + 1] = name
  if page.imprint and page.imprint ~= "" then
    lines[#lines + 1] = page.imprint .. ((page.edition and (" · " .. page.edition)) or "")
  end
  lines[#lines + 1] = ""
  lines[#lines + 1] = "rendered with the Kwik pipeline " .. tostring((doc.pipeline or {}).kwik or "?")
  lines[#lines + 1] = "seal " .. doc.book_id:sub(1, 12) .. "… · " .. tostring(doc.issued_at) .. " · verify with `kwik verify`"
  kwik.fs.write(text_path, table.concat(lines, "\n") .. "\n")

  -- The page is an artifact of the book, so it goes in the journal like any other assembled file;
  -- the next `build` picks it up as an `assembly` artifact with no edge; editing it afterwards is reported
  -- as a hash mismatch, the same as an edited page image.
  local assembly = require("lib.assembly")
  -- Roles are relative to the sealed root (`build` walks from there), so the journal is keyed the
  -- same way; an absolute path here would never match an artifact and the edge would be lost.
  local written = { { role = "page/colophon.json", path = json_path },
                    { role = "page/colophon.txt", path = text_path } }
  for _, file in ipairs(written) do
    local digest = kwik.fs.sha256(file.path)
    if digest then
      assembly.record(dir, {
        role = file.role,
        sha256 = digest.sha256,
        tool = { name = "kwik provenance colophon", version = kwik.host_version() },
        -- No edge. It used to record `sha256(subject_payload(doc))`, the digest of the *unsigned*
        -- document — which can never be an artifact hash, so every book with a colophon failed
        -- verification with "chain BROKEN at page/colophon.json" without anything being edited. The page
        -- is generated from the book's metadata, not from artifact bytes, so it has no derivation to
        -- declare. The artifact's own sha256 is what makes it checkable; the tool is named and versioned.
        derived_from = {},
      })
    end
  end

  log.ok("colophon written for %s", name)
  log.note("files     %s, %s", json_path, text_path)
  log.note("this is printed in the book: the name goes to a reader, and only a rebuild takes it back")
  log.note("run `kwik provenance build` again (or `attest`) to seal the page into the document")
  return 0
end

-- ── publish / withdraw: the club index ─────────────────────────────────────────

-- The one public place a member's key may appear. Publishing sends three things — the opaque book id, the
-- `holder.pk` the document already carries, and its leaf (already public in the manifest) — and nothing
-- else. Withdrawing removes the listing; the document and its receipts are untouched, which is what "a
-- member who withdraws disappears and their book still verifies" has to mean. `unlink` is the local half: it
-- drops holder.pk from the document and re-signs it, without calling this route.
local function club_key(ctx)
  local cloudconf = require("lib.cloud")
  local key = ctx.flags.key or (cloudconf.load() and cloudconf.load().key) or ""
  if key == "" then
    log.failure(4, "no licence key: the index cannot tell whose listing this is",
      "kwik cloud login   (the key is the identity, D4)")
  end
  return key
end

local function withdraw(ctx)
  local book = ctx.positional[1]
  if type(book) ~= "string" or not book:match("^bk_%x+$") then
    log.failure(1, "withdraw needs the book id", "kwik provenance withdraw bk_… [--endpoint <url>]")
  end
  local cloudconf = require("lib.cloud")
  local res = cloudconf.request("/v1/club/index/" .. book, {
    method = "DELETE", key = club_key(ctx), endpoint = ctx.flags.endpoint,
  })
  if not res.ok then
    local body = res.body or {}
    log.failure(res.status == 404 and 1 or 4,
      "withdraw failed: " .. tostring(body.message or body.error
        or (res.offline and ("cannot reach " .. cloudconf.endpoint())) or ("HTTP " .. tostring(res.status))),
      "the listing may already be withdrawn: curl " .. cloudconf.endpoint() .. "/v1/club/index")
  end
  log.ok("withdrawn %s", book)
  log.note("the document and its receipts are untouched: only the listing is gone")
  return 0
end

local function publish(ctx)
  local target = ctx.positional[1] or "."
  local path = target
  if kwik.fs.is_dir(target) then
    path = target:gsub("/+$", "") .. "/" .. seal.DOC_NAME
  end
  if not kwik.fs.exists(path) then
    log.failure(1, "no seal at " .. path, "run `kwik provenance build` there first")
  end
  local doc, err = seal.read(path)
  if not doc then log.failure(1, tostring(err), "kwik verify " .. path) end

  local cloudconf = require("lib.cloud")
  local key = club_key(ctx)

  if type(doc.holder) ~= "table" or type(doc.holder.pk) ~= "string" then
    log.failure(1, "this document carries no holder key, so there is nothing to list",
      "kwik provenance link   (it adds holder.pk — a public key, never your name)")
  end

  local res = cloudconf.request("/v1/club/index", {
    method = "POST", key = key, endpoint = ctx.flags.endpoint,
    body = { book_id = doc.book_id, handle = doc.holder.pk, leaf = seal.leaf(doc) },
  })
  if not res.ok then
    local body = res.body or {}
    log.failure(res.status == 409 and 1 or 4,
      "publish failed: " .. tostring(body.message or body.error or ("HTTP " .. tostring(res.status))),
      "kwik provenance withdraw <bk_…>   (frees a seat), or ask to join the waitlist")
  end
  log.ok("listed %s", doc.book_id)
  log.note("handle    %s…", tostring(doc.holder.pk):sub(1, 16))
  log.note("this is the only thing the club page can count; `kwik provenance withdraw` removes it")
  return 0
end

-- ── anchor: one 32-byte leaf ───────────────────────────────────────────────────

local function anchor_leaf(ctx)
  local target = ctx.positional[1] or "."
  local path = target
  if kwik.fs.is_dir(target) then
    path = target:gsub("/+$", "") .. "/" .. seal.DOC_NAME
  end
  if not kwik.fs.exists(path) then
    log.failure(1, "no seal at " .. path, "run `kwik provenance build` there first")
  end
  local doc, err = seal.read(path)
  if not doc then log.failure(1, tostring(err), "kwik verify " .. path) end

  local cloudconf = require("lib.cloud")
  local key = ctx.flags.key or (cloudconf.load() and cloudconf.load().key) or ""
  if key == "" then
    log.failure(4, "no licence key: the manifest cannot tell whose leaf this is",
      "kwik cloud login   (the key is the identity, D4)")
  end

  local leaf = seal.leaf(doc)
  local res = cloudconf.request("/v1/anchors/leaf", {
    method = "POST", key = key, endpoint = ctx.flags.endpoint, body = { leaf = leaf },
  })
  if not res.ok then
    local body = res.body or {}
    local code = res.offline and EXIT_NETWORK or (res.status == 401 and 4 or 1)
    log.failure(code, "anchor failed: " .. tostring(res.offline and ("cannot reach " .. cloudconf.endpoint())
      or body.message or body.error or ("HTTP " .. tostring(res.status))),
      "kwik cloud login   (the key is the identity, D4)")
  end

  local body = res.body or {}
  if ctx.flags.json == true then
    print(kwik.json_encode({ leaf = leaf, day = body.day, accepted = body.accepted, leaves_today = body.leaves_today }))
    return 0
  end
  log.ok("leaf submitted for %s", tostring(body.day))
  log.note("leaf      %s", leaf)
  log.note("that is the whole upload: 32 bytes, and the manifest publishes it unchanged")
  log.note("the timestamp lands with the nightly anchor job; `kwik verify --anchor` finds it afterwards")
  return 0
end

-- ── attest ───────────────────────────────────────────────────────────────────

-- The one step that talks to the service, and the only one that can say "our GPU wrote these bytes".
-- It sends hashes; it never sends a file, and the service keeps no copy of the answer
-- (docs/provenance-plan.md §2).
local function attest(ctx)
  local target = ctx.positional[1] or "."
  local path = target
  if kwik.fs.is_dir(target) then
    path = target:gsub("/+$", "") .. "/" .. seal.DOC_NAME
  end
  if not kwik.fs.exists(path) then
    log.failure(1, "no seal at " .. path, "run `kwik provenance build` there first")
  end

  local doc, err = seal.read(path)
  if not doc then
    log.failure(1, tostring(err), "kwik verify " .. path)
  end

  local cloudconf = require("lib.cloud")
  local key = cloudconf.load() and cloudconf.load().key or ""
  local endpoint = ctx.flags.endpoint
  if (not key or key == "") and not ctx.flags.key then
    log.failure(4, "no licence key: the cloud cannot tell who you are",
      "kwik cloud login   (then re-run; the key is the identity, D4)")
  end

  local cloud, outcome, res, cloud_text = seal.attest(doc, {
    key = ctx.flags.key or key,
    endpoint = endpoint,
  })
  if not cloud then
    local status = res and res.status or 0
    local body = (res and res.body) or {}
    local code = status == 0 and EXIT_NETWORK or (status == 401 and 4 or 1)
    -- Say which failure it is: a wrong key, a deployment with no attestation key (503), a cap
    -- (429), or no network. "unknown error" is the one message nobody can act on.
    local reason
    if outcome then
      reason = tostring(outcome)
    elseif res and res.offline then
      reason = "cannot reach " .. tostring(cloudconf.endpoint())
    elseif body.message then
      reason = tostring(body.message)
    elseif body.error then
      reason = tostring(body.error)
    else
      reason = "HTTP " .. tostring(status)
    end
    log.failure(code, "attest failed: " .. reason,
      status == 401 and "kwik cloud login   (the key is the identity, D4)" or "kwik verify " .. path)
  end

  local cloud_path = seal.cloud_path(path)
  -- Verbatim: the service's own bytes, because the signature covers exactly those. Pretty-printing a
  -- foreign document here would be enough to break it.
  kwik.fs.write(cloud_path, cloud_text)

  -- Record the cloud document in the local one and re-sign. The order matters: the cloud signed
  -- the subject payload, which is this document *without* `attests`, so adding it afterwards keeps
  -- the binding checkable in both directions.
  local keypair = seal.key()
  -- The digest recorded in `attests` is over the document *as the service signed it*, so it is taken
  -- from the response text, never from a table round-trip (which would turn `[]` into `{}`).
  local signed, cerr = seal.canonical_omit(cloud_text, {}, "document")
  if not signed then
    log.failure(1, "cannot read the cloud document: " .. tostring(cerr), "kwik provenance attest")
  end
  doc.attests = { { doc_sha256 = kwik.crypto.sha256(signed) } }
  doc.seal = nil
  local sealed, serr = seal.seal(doc, keypair)
  if not sealed then
    log.failure(1, "cannot re-sign the local document: " .. tostring(serr), "kwik provenance build")
  end
  seal.write(path, doc)

  if ctx.flags.json == true then
    print(kwik.json_encode({ cloud = cloud, cloud_path = cloud_path, scopes = outcome.scopes,
      unverified = outcome.unverified, attestations_today = outcome.attestations_today }))
    return 0
  end

  log.ok("attested %s", path)
  log.note("issuer    kwik cloud (%s)", tostring(cloud.seal and cloud.seal.kid))
  log.note("render    %d row(s) checked against our own job records", outcome.scopes.render)
  log.note("assembly  %d row(s) declared by you — the cloud did not produce those bytes",
    outcome.scopes.assembly)
  if #(outcome.unverified or {}) > 0 then
    for _, row in ipairs(outcome.unverified) do
      log.warn("%s  %s", row.role, row.reason)
    end
  end
  log.note("wrote     %s", cloud_path)
  log.note("nothing was stored: the signature came back, the document never left the machine")
  return 0
end

-- ── dispatch ─────────────────────────────────────────────────────────────────

function M.run(ctx)
  local verb = ctx.positional[1]
  if verb == nil then
    return usage()
  end
  table.remove(ctx.positional, 1)

  if verb == "build" then return build(ctx) end
  if verb == "verify" then return verify(ctx) end
  if verb == "link" then return relink(ctx, true) end
  if verb == "unlink" then return relink(ctx, false) end

  -- Not built yet, and said as a failure rather than a warning: SPEC §13 wants what
  -- failed, why, and the next command, and a `warn` that exits 0 would be worse —
  -- an operator script could not tell the difference from success.
  if verb == "attest" then return attest(ctx) end
  if verb == "colophon" then return colophon(ctx) end
  if verb == "anchor" then return anchor_leaf(ctx) end
  if verb == "publish" then return publish(ctx) end
  if verb == "withdraw" then return withdraw(ctx) end

  return usage()
end

return M
