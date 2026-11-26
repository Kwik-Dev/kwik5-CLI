-- lib/seal — the provenance document, "the book's seal".
--
-- One file per book/artifact set: what was produced, from what, and a signature
-- that survives an editor re-formatting it. Design and rationale live in
-- kwik5-siteground docs/provenance-plan.md; the user-facing page is
-- docs/guides/08-provenance.md.
--
-- Four rules this module exists to keep:
--
--   * the *canonical* bytes are signed, never the file bytes — a document that
--     has been pretty-printed still verifies (kwik.json_canonical);
--   * the document carries its own public key (`seal.pub`), so anybody can
--     verify it on another machine with no key store and no network;
--   * nothing identifying goes in: no title, no author, no email, no prompt, no
--     cast name (C8). Only hashes, roles, versions and a timestamp;
--   * the service is never asked for a seal — `build` is local, and `attest`
--     only ever sends hashes (docs/provenance-plan.md §2: there is no seal
--     database, which is why an unattested seal leaves no trace at all).

local cloud = require("lib.cloud")

local M = {}

M.DOC_VERSION = 1
M.LEAF_TAG = "kwik-provenance/v1"
M.DOC_NAME = "book.provenance.json"

-- The cap exists so a mistaken `kwik provenance build ~` refuses instead of
-- grinding through a home directory and signing a document nobody can use. A
-- real project with icon sets and page assets runs into the thousands, so the
-- number is generous on purpose.
M.MAX_ARTIFACTS = 20000

-- Defaults are the noise of a repository and the artifacts of the seal itself.
-- Everything else is included on purpose: a seal that silently skipped files it
-- did not recognise would be worse than no seal.
M.DEFAULT_EXCLUDE = {
  ".git/",
  "node_modules/",
  "__pycache__/",
  ".DS_Store",
  "*.log",
  "*.tmp",
  "*.provenance.json",
}

-- ── canonical form and identity ───────────────────────────────────────────────

-- canonical(value) -> string. The bytes every signature is computed over.
function M.canonical(value)
  local encoded, err = kwik.json_encode(value)
  if not encoded then
    return nil, "encode: " .. tostring(err)
  end
  local canon, cerr = kwik.json_canonical(encoded)
  if not canon then
    return nil, "canonicalise: " .. tostring(cerr)
  end
  return canon
end

-- canonical_omit(raw, names) -> string | nil, err
--
-- The canonical form of a JSON *text* with some top-level keys removed. Used whenever a document
-- was signed somewhere else: Lua cannot tell `[]` from `{}`, so round-tripping a foreign document
-- through a table turns an empty array into an object and the signature stops matching. Working
-- from the text keeps it exact (host/json.go `json_canonical_omit`, and the reason is in its
-- comment).
function M.canonical_omit(raw, names, under)
  local canon, err = kwik.json_canonical_omit(raw, names, under)
  if not canon then return nil, tostring(err) end
  return canon
end

-- payload(doc, raw) -> string. What is signed: everything except the signature and
-- the anchor. Both are added after signing, so they cannot be part of it.
-- Pass `raw` (the file's text) for a document that was signed elsewhere.
function M.payload(doc, raw, under)
  if raw then return M.canonical_omit(raw, { "seal", "anchor" }, under) end
  local stripped = {}
  for k, v in pairs(doc) do
    if k ~= "seal" and k ~= "anchor" then
      stripped[k] = v
    end
  end
  return M.canonical(stripped)
end

-- subject_payload(doc) -> string. What the *cloud* signs about: the document without the
-- signature, the anchor and the attestation list. `attests` is derived state added after the
-- cloud answered, so including it would make the binding circular.
function M.subject_payload(doc, raw)
  if raw then return M.canonical_omit(raw, { "seal", "anchor", "attests" }) end
  local stripped = {}
  for k, v in pairs(doc) do
    if k ~= "seal" and k ~= "anchor" and k ~= "attests" then
      stripped[k] = v
    end
  end
  return M.canonical(stripped)
end

-- verify_seal(doc) -> { state = "ok"|"invalid"|"absent", kid, alg, problems }
--
-- The algorithm is a field, not an assumption: the local issuer signs Ed25519 in Go, the cloud
-- signs ES256 through WebCrypto (raw r‖s, not DER). A document is checked with the verifier its
-- own `alg` names, and an unknown algorithm is a problem rather than a silent pass.
function M.verify_seal(doc, raw, under)
  local report = { state = "absent", problems = {} }
  local seal = doc.seal
  if type(seal) ~= "table" or not seal.pub or not seal.sig then
    report.problems[#report.problems + 1] = "the document is not signed (no seal block)"
    return report
  end
  report.kid = seal.kid
  report.alg = seal.alg

  local bytes, berr = M.payload(doc, raw, under)
  if not bytes then
    report.state = "invalid"
    report.problems[#report.problems + 1] = "cannot canonicalise the document: " .. tostring(berr)
    return report
  end

  local valid, verr
  if seal.alg == "ed25519" then
    valid, verr = kwik.crypto.ed25519_verify(seal.pub, bytes, seal.sig)
  elseif seal.alg == "es256" then
    valid, verr = kwik.crypto.es256_verify(seal.pub, bytes, seal.sig)
  else
    report.state = "invalid"
    report.problems[#report.problems + 1] = "unknown signature algorithm: " .. tostring(seal.alg)
    return report
  end

  if valid == nil then
    report.state = "invalid"
    report.problems[#report.problems + 1] = "the seal is unreadable: " .. tostring(verr)
  elseif valid then
    report.state = "ok"
  else
    report.state = "invalid"
    report.problems[#report.problems + 1] =
      "the signature does not match this document — it was edited after it was sealed"
  end
  return report
end

-- leaf(doc) -> hex. The 32 bytes an anchor timestamps
-- (docs/provenance-plan.md §5.3) — the only thing that ever leaves the machine.
function M.leaf(doc)
  local bytes, err = M.payload(doc)
  if not bytes then return nil, err end
  return kwik.crypto.sha256(M.LEAF_TAG .. bytes)
end

-- ── the device key ───────────────────────────────────────────────────────────

-- One key per machine, created on first use. `kid` is derived from the public
-- key, so a new machine means a new kid and old documents still verify: the
-- public key travels inside each one.
function M.key_dir() return cloud.support_dir() .. "/keys" end
function M.key_path() return M.key_dir() .. "/device.json" end

function M.kid(public_b64)
  return "local-" .. kwik.crypto.sha256(public_b64):sub(1, 8)
end

-- key() -> {private, public, kid}, or nil, err. Creates the key when absent.
function M.key()
  local path = M.key_path()
  if kwik.fs.exists(path) then
    local raw = kwik.fs.read(path)
    local decoded = raw and kwik.json_decode(raw)
    if type(decoded) == "table" and decoded.private and decoded.public then
      return { private = decoded.private, public = decoded.public, kid = M.kid(decoded.public) }
    end
    return nil, "the device key at " .. path .. " is not readable; move it aside and rebuild"
  end

  local pair, err = kwik.crypto.ed25519_keygen()
  if not pair then
    return nil, "could not generate a device key: " .. tostring(err)
  end

  kwik.fs.mkdir(M.key_dir())
  local doc = {
    alg = "ed25519",
    v = M.DOC_VERSION,
    private = pair.private,
    public = pair.public,
    kid = M.kid(pair.public),
    created_at = os.date("!%Y-%m-%dT%H:%M:%SZ"),
  }
  local encoded = kwik.json_encode(doc)
  kwik.fs.write(path, encoded)
  -- 0600: the private half is a secret about *you*, not about the book. The
  -- chmod is a shell call because the host fs surface has no mode setter, the
  -- same reason lib/cloud.lua does it.
  if kwik.platform().os ~= "windows" then
    kwik.exec("chmod 600 '" .. path:gsub("'", "'\\''") .. "'")
  end

  return { private = pair.private, public = pair.public, kid = doc.kid }
end

-- seal(doc, key) -> doc with a signature (mutates and returns).
function M.seal(doc, key)
  local bytes, err = M.payload(doc)
  if not bytes then return nil, err end
  local sig = kwik.crypto.ed25519_sign(key.private, bytes)
  doc.seal = { alg = "ed25519", kid = key.kid, pub = key.public, sig = sig }
  return doc
end

-- holder_pk() -> the public key a `link` publishes, or nil, err.
-- Linking adds a *public key*, never a name: the name is the colophon's job
-- (membership-model.md §2b/§2c).
function M.holder_pk()
  local key, err = M.key()
  if not key then return nil, err end
  return key.public
end

-- ── collecting artifacts ─────────────────────────────────────────────────────

-- relative_to(root, path) -> relpath or nil. Used to keep a seal from describing
-- itself: `--out book.provenance.json` inside the tree is excluded automatically,
-- or the second build would see the first one's output and change the book id.
local function relative_to(root, path)
  local r = root:gsub("/+$", "")
  if r == "." or r == "" then return path end
  if path:sub(1, #r + 1) == r .. "/" then return path:sub(#r + 2) end
  return nil
end

-- collect(root, opts) -> artifacts[], skipped, err, applied_exclude
--
-- The walk itself is `kwik.fs.hash_tree`: one host call for the whole tree. A
-- Lua walk that called three primitives per file overflowed gopher-lua's registry
-- at about 2 700 files, which is an ordinary size for a book with page assets.
-- The *policy* stays here — which patterns, what is skipped, what is recorded in
-- `scope` — and the Go side only applies the finished lists.
--
-- Deterministic by construction: the host sorts by role, so two builds of the same
-- tree produce the same document (and therefore the same leaf) on any machine.
function M.collect(root, opts)
  opts = opts or {}
  local exclude = {}
  for _, p in ipairs(M.DEFAULT_EXCLUDE) do exclude[#exclude + 1] = p end
  for _, p in ipairs(opts.exclude or {}) do exclude[#exclude + 1] = p end
  local include = opts.include
  if type(include) == "table" and #include == 0 then include = nil end

  -- Everything that is applied, minus the seal's own output path: the document
  -- records the patterns a reader can reason about, not this machine's layout.
  local applied = {}
  local derived = opts.out and relative_to(root, opts.out) or nil
  for _, p in ipairs(exclude) do
    if p ~= derived then applied[#applied + 1] = p end
  end
  table.sort(applied)

  local result, err = kwik.fs.hash_tree(root, {
    include = include,
    exclude = exclude,
    out = opts.out,
    source = opts.source or "assembly",
  })
  if not result then return nil, nil, tostring(err) end

  local artifacts = result.artifacts or {}

  -- Fold in what the assembly commands recorded. An edge survives only when the artifact on disk
  -- still has the digest it had when it was assembled: a page touched up afterwards loses its
  -- derivation rather than keeping one that no longer describes it.
  local graph = { attached = 0, stale = 0 }
  if opts.assembly ~= false then
    local ok_load, assembly = pcall(require, "lib.assembly")
    if ok_load and assembly then
      local journal = assembly.load(root)
      for _, artifact in ipairs(artifacts) do
        local entry = journal[artifact.role]
        if entry then
          if entry.sha256 == artifact.sha256 then
            artifact.tool = entry.tool
            artifact.derived_from = entry.derived_from
            graph.attached = graph.attached + 1
          else
            graph.stale = graph.stale + 1
          end
        end
      end
    end
  end
  if #artifacts > M.MAX_ARTIFACTS then
    return nil, nil, "more than " .. M.MAX_ARTIFACTS .. " files under " .. root
      .. "; seal a book directory or pass --include"
  end

  return artifacts, result.skipped or 0, nil, applied, result.key
end

-- book_id(key) -> "bk_<32 hex>". Deterministic from the artifact set, so
-- re-sealing the same bytes yields the same id (docs/provenance-plan.md §3).
-- `key` is the digest kwik.fs.hash_tree computed over the same "role:sha256" lines
-- in role order — one pass in the host rather than a loop over thousands of
-- tables, which is what gopher-lua's registry could not take.
function M.book_id(key)
  return "bk_" .. tostring(key):sub(1, 32)
end

-- tree_key(artifacts) -> hex. The same digest `kwik.fs.hash_tree` returns, for a
-- document that was read back from disk (`verify` recomputes it from the list).
function M.tree_key(artifacts)
  return kwik.crypto.tree_key(artifacts)
end

-- ── build / read / write ─────────────────────────────────────────────────────

-- build(root, opts) -> doc, meta | nil, err
-- opts: include, exclude, sign (default true), now (tests)
function M.build(root, opts)
  opts = opts or {}
  local artifacts, skipped, err, applied, key = M.collect(root, opts)
  if not artifacts then return nil, err end
  if #artifacts == 0 then
    return nil, "no files to seal under " .. root
  end

  local doc = {
    v = M.DOC_VERSION,
    book_id = M.book_id(key),
    issued_at = opts.now or os.date("!%Y-%m-%dT%H:%M:%SZ"),
    issuer = "kwik",
    pipeline = { kwik = kwik.host_version() },
    -- What the seal does NOT cover, recorded so a reader is not misled by the
    -- count: a document that silently skipped files would be weaker than none.
    scope = { exclude = applied },
    artifacts = artifacts,
  }
  if opts.include then
    local sorted = {}
    for _, p in ipairs(opts.include) do sorted[#sorted + 1] = p end
    table.sort(sorted)
    doc.scope.include = sorted
  end

  local meta = { skipped = skipped, count = #artifacts }
  if opts.sign ~= false then
    local key, kerr = M.key()
    if not key then return nil, kerr end
    local sealed, serr = M.seal(doc, key)
    if not sealed then return nil, serr end
    meta.kid = key.kid
  end

  meta.root = root
  meta.graph = graph
  return doc, meta
end

function M.cloud_path(root)
  local dir = root
  if kwik.fs.is_file(root) then
    dir = root:match("^(.*)/[^/]+$") or "."
  end
  return (dir:gsub("/+$", "")) .. "/" .. M.CLOUD_NAME
end

function M.read(path)
  local raw = kwik.fs.read(path)
  if not raw then return nil, "cannot read " .. path end
  local doc = kwik.json_decode(raw)
  if type(doc) ~= "table" then return nil, path .. " is not a provenance document (invalid JSON)" end
  return doc, nil, raw
end

-- write(path, doc) -> true | nil, err. Pretty-printed on purpose: a human opens
-- this file, and the signature is over the canonical form, not the layout.
function M.write(path, doc)
  local pretty = kwik.json_encode(doc)
  if not pretty then return nil, "encode failed" end
  return kwik.fs.write(path, pretty .. "\n")
end

-- ── the cloud's half ─────────────────────────────────────────────────────────

M.CLOUD_NAME = "book.provenance.cloud.json"

-- attest(doc, opts) -> cloud_document, outcome | nil, err, response
-- opts: key (licence key), endpoint, path override
--
-- Sends the *subject* payload — hashes, roles and versions, never a file — and writes nothing
-- itself. The caller stores the answer and records it in the local document, because the binding
-- only works in that order (`subject_payload` exists for exactly that reason).
function M.attest(doc, opts)
  opts = opts or {}
  local subject, serr = M.subject_payload(doc)
  if not subject then return nil, "cannot canonicalise: " .. tostring(serr) end

  local cloud = require("lib.cloud")
  -- `raw = true`: the answer is stored and verified byte-for-byte. Re-encoding it through a Lua
  -- table would turn the empty `render: []` of a book with no attested renders into `{}`, and the
  -- signature would no longer match the bytes it was computed over. Found on the first real cloud
  -- document; the file on disk had `{}` where the service signed `[]`.
  local res = cloud.request("/v1/attest", {
    method = "POST",
    key = opts.key,
    endpoint = opts.endpoint,
    raw = true,
    body = { provenance = kwik.json_decode(subject) },
  })

  if not res.ok then
    return nil, nil, res
  end

  local text = res.text or ""
  local body = kwik.json_decode(text) or {}
  if type(body.document) ~= "table" then
    return nil, "the service answered 200 without a document", res
  end

  -- The service signs the document it received; it must be *our* document, or a signature could be
  -- pasted onto another book. Checked here rather than trusted.
  local expected = kwik.crypto.sha256(subject)
  if type(body.document.subject) ~= "table" or body.document.subject.doc_sha256 ~= expected then
    return nil, "the cloud document attests a different document", res
  end

  -- The text to store verbatim, plus the parsed pieces the caller reports on.
  return body.document, body, res, text
end

-- ── anchors ───────────────────────────────────────────────────────────────────

local function from_hex(text)
  return (text:gsub("%x%x", function(pair) return string.char(tonumber(pair, 16)) end))
end

-- merkle_root(leaves) -> hex. RFC 6962 over the published leaf list: a leaf node is
-- sha256(0x00 ‖ leaf) and an interior node sha256(0x01 ‖ left ‖ right). The domain bytes are what
-- stop a leaf being re-presented as an interior node.
function M.merkle_root(leaves)
  if #leaves == 0 then return nil end
  local level = {}
  for i, leaf in ipairs(leaves) do
    level[i] = kwik.crypto.sha256("\0" .. from_hex(leaf))
  end
  while #level > 1 do
    local next_level = {}
    local i = 1
    while i <= #level do
      if i + 1 > #level then
        next_level[#next_level + 1] = level[i]
      else
        next_level[#next_level + 1] = kwik.crypto.sha256("\1" .. from_hex(level[i]) .. from_hex(level[i + 1]))
      end
      i = i + 2
    end
    level = next_level
  end
  -- Every level already holds a hex digest (`kwik.crypto.sha256` returns hex), so the root is the
  -- value itself. Converting it again produced the hex *of the hex* — the bug a published manifest
  -- caught, and the reason the spec below pins a real 3-leaf root.
  return level[1]
end

-- anchor_check(doc, opts) -> { found = bool, day, count, root, root_ok }, problems
--
-- Fetches the published manifest(s) and answers the only question an anchor can: was this document
-- in a tree that was timestamped? The root is recomputed from the manifest's own leaf list, so a
-- manifest that lies about its root is caught here rather than trusted.
function M.anchor_check(doc, opts)
  opts = opts or {}
  local cloud = require("lib.cloud")
  local leaf, lerr = M.leaf(doc)
  if not leaf then return nil, tostring(lerr) end

  -- A leaf submitted on the day a book is sealed lands in the *next* nightly manifest, so the window
  -- runs forward; two days back covers a book built just before midnight and sealed just after. Both
  -- directions, because "the manifest must be findable" is the point of anchoring at all.
  local issued = (doc.issued_at or ""):sub(1, 10)
  local candidates = {}
  local now = os.time({ year = tonumber(issued:sub(1, 4)), month = tonumber(issued:sub(6, 7)),
    day = tonumber(issued:sub(9, 10)), hour = 12 })
  if now then
    for offset = -2, 7 do
      local day = os.date("!%Y-%m-%d", now + offset * 86400)
      if day ~= issued then candidates[#candidates + 1] = day end
    end
  end
  table.insert(candidates, 1, issued)

  local tried = {}
  for _, day in ipairs(candidates) do
    if day:match("^%d%d%d%d%-%d%d%-%d%d$") then
      local res = cloud.request("/.well-known/kwik-anchors/" .. day .. ".json", { endpoint = opts.endpoint })
      tried[#tried + 1] = day
      if res.ok and type(res.body) == "table" and type(res.body.leaves) == "table" then
        local manifest = res.body
        local recomputed = M.merkle_root(manifest.leaves)
        local root_ok = recomputed == manifest.root
        for _, candidate_leaf in ipairs(manifest.leaves) do
          if candidate_leaf == leaf then
            return {
              found = true, day = day, count = #manifest.leaves,
              root = manifest.root, root_ok = root_ok, leaf = leaf,
            }
          end
        end
        if not root_ok then
          return { found = false, day = day, root_ok = false, tried = tried,
                   problems = { "the manifest for " .. day .. " does not match its own root" } }
        end
      end
    end
  end
  return { found = false, leaf = leaf, tried = tried }
end

-- ── verify ───────────────────────────────────────────────────────────────────

-- verify(doc, opts) -> report
--   ok: bool, problems: {..}, signature: "ok"|"invalid"|"absent",
--   artifacts: { {role, state=ok|mismatch|missing} }, kid, issuer
-- opts: dir (re-hash files under here), check_files (default true when dir set)
--
-- The signature is checked over the *recomputed* canonical payload, so editing
-- any field of the document invalidates it, and a hash mismatch on disk is
-- reported separately: "your document was altered" and "your file changed" are
-- different findings and must not collapse into one message.
function M.verify(doc, opts)
  opts = opts or {}
  local report = { problems = {}, artifacts = {}, ok = true, signature = "absent" }

  local function problem(msg)
    report.problems[#report.problems + 1] = msg
    report.ok = false
  end

  if doc.v ~= M.DOC_VERSION then
    problem("document version is " .. tostring(doc.v) .. ", this CLI verifies v" .. M.DOC_VERSION)
  end
  if type(doc.artifacts) ~= "table" or #doc.artifacts == 0 then
    problem("no artifacts in the document")
  end
  if type(doc.book_id) ~= "string" or not doc.book_id:match("^bk_%x+$") then
    problem("book_id is missing or malformed")
  end

  report.issuer = doc.issuer
  local sealed = M.verify_seal(doc, opts.raw, opts.under)
  report.signature = sealed.state
  report.kid = sealed.kid
  report.alg = sealed.alg
  for _, issue in ipairs(sealed.problems) do problem(issue) end

  if sealed.state == "ok" and sealed.alg == "ed25519" then
    -- The device key's kid is derived from its public half, so a mismatch means the document was
    -- assembled by hand. A cloud key's kid is a rotation label, not a digest, and is not checked here.
    local expected = M.kid(doc.seal.pub)
    if doc.seal.kid ~= expected then
      problem("seal.kid does not match seal.pub (" .. tostring(doc.seal.kid) .. " vs " .. expected .. ")")
    end
  end

  -- The cloud's half, when the caller found it: it attests render rows for *this* document, so
  -- both directions are checked — the cloud's subject digest must be the local document, and every
  -- render row it signed must exist in the local artifact list.
  if opts.cloud then
    local cloud = opts.cloud
    -- An attestation is stored as the service's response envelope (it carries `scopes` and the
    -- day's counter as evidence); the signed thing is its `document`, named here so the bytes are
    -- read from the text rather than re-encoded from a table.
    local cloud_doc = type(cloud.document) == "table" and cloud.document or cloud
    local under = type(cloud.document) == "table" and "document" or nil
    local cloud_seal = M.verify_seal(cloud_doc, opts.cloud_raw, under)
    report.cloud = { signature = cloud_seal.state, kid = cloud_seal.kid, render = 0, unverified = 0 }
    for _, issue in ipairs(cloud_seal.problems) do problem("cloud document: " .. issue) end

    local subject, serr = M.subject_payload(doc, opts.raw)
    if not subject then
      problem("cannot canonicalise the subject: " .. tostring(serr))
    elseif type(cloud_doc.subject) ~= "table"
      or cloud_doc.subject.doc_sha256 ~= kwik.crypto.sha256(subject) then
      problem("the cloud document attests a different document (subject.doc_sha256 mismatch)")
    end

    local by_role = {}
    for _, a in ipairs(doc.artifacts or {}) do by_role[a.role] = a end
    for _, row in ipairs(cloud_doc.render or {}) do
      report.cloud.render = report.cloud.render + 1
      local local_artifact = by_role[row.role]
      if not local_artifact then
        problem("the cloud attested " .. tostring(row.role) .. ", which this document does not list")
      elseif local_artifact.sha256 ~= row.sha256 or local_artifact.source ~= "render" then
        problem("the cloud attested " .. tostring(row.role) .. ", but this document calls it "
          .. tostring(local_artifact.source) .. " with a different digest")
      end
    end
    report.cloud.unverified = #(cloud_doc.unverified or {})
  end

  -- The artifact list must agree with the book id, or a re-ordered/replaced list
  -- could keep a valid signature over a document that says something else.
  if type(doc.artifacts) == "table" and #doc.artifacts > 0 and doc.book_id then
    local recomputed = M.book_id(M.tree_key(doc.artifacts))
    if recomputed ~= doc.book_id then
      problem("book_id does not match the artifact list (" .. recomputed .. ")")
    end
  end

  -- The derivation edges. A `derived_from` digest that is no longer one of this document's
  -- artifacts means the file was rebuilt from something the seal does not contain — a page
  -- pasted in, or a source re-rendered after assembly. That is a *broken chain*, not a bad
  -- signature: the document is intact and describes a book that no longer exists as built.
  local digests = {}
  for _, artifact in ipairs(doc.artifacts or {}) do digests[artifact.sha256] = artifact end
  for _, artifact in ipairs(doc.artifacts or {}) do
    for _, source in ipairs(artifact.derived_from or {}) do
      if not digests[source] then
        problem("chain BROKEN at " .. artifact.role .. " ← " .. tostring(source)
          .. " (the source it was built from is not in this document)")
      end
    end
  end

  local check_files = opts.check_files
  if check_files == nil then check_files = opts.dir ~= nil end
  if check_files then
    for _, a in ipairs(doc.artifacts or {}) do
      local path = (opts.dir or ".") .. "/" .. a.role
      local entry = { role = a.role, state = "ok" }
      if not kwik.fs.exists(path) then
        entry.state = "missing"
      else
        local digest = kwik.fs.sha256(path)
        if not digest or digest.sha256 ~= a.sha256 then
          entry.state = "mismatch"
        end
      end
      report.artifacts[#report.artifacts + 1] = entry
    end
  end

  return report
end

return M
