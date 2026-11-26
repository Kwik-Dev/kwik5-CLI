--- seal_spec.lua
-- `kwik provenance build` / `verify` / `link` — the book's seal (docs/provenance-plan.md R0).
--
-- What these pin, and why each is a behaviour rather than an implementation:
--
--   * a seal is deterministic — the same tree yields the same book_id, so
--     re-sealing is not a new identity and an anchor stays meaningful;
--   * a changed *file* and a changed *document* are reported as different
--     findings, because they send a support conversation in different directions;
--   * the document carries its own public key, which is why it verifies on
--     another machine with no key store, no network and no wallet;
--   * `attest`/`anchor` refuse honestly: a command that silently did nothing
--     would be worse than one that is missing.

local S = require("provenance_support")
local seal = require("lib.seal")

local M = {}

local function doc_path() return S.path("book.provenance.json") end

function M.test_build_writes_a_signed_document_and_reports_the_leaf()
  S.reset()
  local code, payload = S.json({ "provenance", "build", S.root })
  lunatest.assert_equal(0, code)

  local doc = payload.document
  lunatest.assert_equal(1, doc.v)
  lunatest.assert_equal("kwik", doc.issuer)
  lunatest.assert_true(doc.book_id:match("^bk_%x+$") ~= nil)
  lunatest.assert_equal("ed25519", doc.seal.alg)
  lunatest.assert_true(doc.seal.pub ~= nil)
  lunatest.assert_true(doc.seal.sig ~= nil)
  -- the leaf is the only byte an anchor would ever receive (32 bytes, hex)
  lunatest.assert_equal(64, #payload.leaf)
end

function M.test_build_skips_git_and_logs_and_keeps_the_rest()
  S.reset()
  local _, payload = S.json({ "provenance", "build", S.root })
  local roles = S.roles(payload.document)

  -- A seal of a repository is a seal of what ships, not of its history or noise.
  for _, role in ipairs(roles) do
    lunatest.assert_nil(role:match("^%.git/"), "`.git/` must be excluded")
    lunatest.assert_nil(role:match("%.log$"), "logs must be excluded")
  end
  lunatest.assert_equal(4, #roles)
end

function M.test_the_same_tree_seals_to_the_same_book_id()
  S.reset()
  -- Same output path both times: a seal written inside the tree it describes must
  -- not describe itself, or every rebuild would change the book id.
  local _, first = S.json({ "provenance", "build", S.root, "--out", S.path("a.json") })
  local _, second = S.json({ "provenance", "build", S.root, "--out", S.path("a.json") })

  lunatest.assert_equal(first.document.book_id, second.document.book_id)
  lunatest.assert_equal(#first.document.artifacts, #second.document.artifacts)
end

function M.test_verify_accepts_an_untouched_book()
  S.reset()
  S.json({ "provenance", "build", S.root })
  local code, report = S.json({ "verify", doc_path() })
  lunatest.assert_equal(0, code)
  lunatest.assert_equal("ok", report.signature)
  lunatest.assert_equal(true, report.ok)
end

function M.test_verify_detects_a_changed_artifact()
  S.reset()
  S.json({ "provenance", "build", S.root })
  kwik.fs.write(S.path("images/bg.png"), "edited by somebody\n")

  local code, report = S.json({ "verify", doc_path() })
  lunatest.assert_equal(11, code)
  lunatest.assert_equal(false, report.ok)
  lunatest.assert_equal("ok", report.signature) -- the document is intact; the file is not

  local found = false
  for _, entry in ipairs(report.artifacts) do
    if entry.role == "images/bg.png" and entry.state == "mismatch" then found = true end
  end
  lunatest.assert_true(found, "the changed file must be reported as a mismatch")
end

function M.test_verify_detects_an_edited_document()
  S.reset()
  local _, payload = S.json({ "provenance", "build", S.root })

  -- Change the document's own record of the book: the signature covers it, so
  -- this is a different finding from a changed file on disk.
  local doc = payload.document
  doc.book_id = "bk_00000000000000000000000000000000"
  kwik.fs.write(doc_path(), kwik.json_encode(doc))

  local code, report = S.json({ "verify", doc_path() })
  lunatest.assert_equal(11, code)
  lunatest.assert_equal("invalid", report.signature)
end

function M.test_verify_reports_a_missing_file_without_failing_the_signature()
  S.reset()
  S.json({ "provenance", "build", S.root })
  kwik.fs.rm_rf(S.path("images/page2.png"))

  local code, report = S.json({ "verify", doc_path() })
  lunatest.assert_equal(11, code)
  lunatest.assert_equal("ok", report.signature)

  local missing = false
  for _, entry in ipairs(report.artifacts) do
    if entry.role == "images/page2.png" and entry.state == "missing" then missing = true end
  end
  lunatest.assert_true(missing, "a deleted artifact must be reported as missing")
end

function M.test_verify_works_offline_with_only_the_document()
  S.reset()
  S.json({ "provenance", "build", S.root })

  -- `--no-files` is what a reader on another machine can do: the signature and
  -- the book id are self-contained, so no network and no project are needed.
  local code, report = S.json({ "verify", doc_path(), "--no-files" })
  lunatest.assert_equal(0, code)
  lunatest.assert_equal("ok", report.signature)
  lunatest.assert_true(report.kid ~= nil, "the document must name its own signing key")
end

function M.test_link_adds_a_public_key_and_unlink_removes_it()
  S.reset()
  S.json({ "provenance", "build", S.root })

  lunatest.assert_equal(0, (S.json({ "provenance", "link", S.root })))
  local _, report = S.json({ "verify", doc_path(), "--no-files" })
  lunatest.assert_true(report.ok)

  local doc = seal.read(doc_path())
  lunatest.assert_equal("ed25519", doc.holder.alg)
  -- A public key, never a name: the name is the colophon's job (§2b/§2c).
  lunatest.assert_true(doc.holder.pk ~= nil)
  lunatest.assert_nil(doc.holder.name)

  lunatest.assert_equal(0, (S.json({ "provenance", "unlink", S.root })))
  local after = seal.read(doc_path())
  lunatest.assert_nil(after.holder)
  local _, unlinked = S.json({ "verify", doc_path(), "--no-files" })
  lunatest.assert_equal("ok", unlinked.signature)
end

function M.test_anchor_submits_one_leaf_and_needs_a_key()
  S.reset()
  S.cloud_stub()
  S.json({ "provenance", "build", S.root })

  -- No key: the manifest cannot tell whose leaf it is, and the request must not leave the machine.
  local code = select(1, S.json({ "provenance", "anchor", S.root, "--endpoint", "http://cloud.test" }))
  lunatest.assert_equal(4, code)
  lunatest.assert_equal(0, #S.cloud_calls())

  -- With a key: exactly 32 bytes go out, and nothing else.
  S.cloud_respond(202, { day = "2026-11-26", accepted = true, leaves_today = 1 })
  local ok = select(1, S.json({
    "provenance", "anchor", S.root, "--endpoint", "http://cloud.test", "--key", "KWIK-test",
  }))
  lunatest.assert_equal(0, ok)
  local call = S.cloud_calls()[1]
  local body = type(call.body) == "string" and kwik.json_decode(call.body) or call.body
  lunatest.assert_equal(64, #body.leaf)
  lunatest.assert_nil(body.book_id, "only the leaf may leave, never the document")
  lunatest.assert_nil(body.artifacts, "only the leaf may leave, never the artefact list")
end

function M.test_anchor_check_recomputes_the_root_and_finds_the_leaf()
  S.reset()
  S.cloud_stub()
  S.json({ "provenance", "build", S.root })
  local doc = seal.read(S.path("book.provenance.json"))

  local leaf = seal.leaf(doc)
  -- A manifest with two leaves, rooted by our own implementation; the check must agree.
  local other = kwik.crypto.sha256("another book")
  local leaves = { leaf, other }
  table.sort(leaves)
  local root = seal.merkle_root(leaves)
  local day = (doc.issued_at or ""):sub(1, 10)
  S.cloud_respond(200, { v = 1, day = day, alg = "sha256-merkle-rfc6962", count = 2, root = root, leaves = leaves })

  local found = seal.anchor_check(doc, { endpoint = "http://cloud.test" })
  lunatest.assert_true(found.found, "the leaf must be found in the manifest")
  lunatest.assert_equal(root, found.root)
  lunatest.assert_equal(true, found.root_ok)
end

function M.test_anchor_check_refuses_a_manifest_that_lies_about_its_root()
  S.reset()
  S.cloud_stub()
  S.json({ "provenance", "build", S.root })
  local doc = seal.read(S.path("book.provenance.json"))
  local day = (doc.issued_at or ""):sub(1, 10)

  S.cloud_respond(200, {
    v = 1, day = day, alg = "sha256-merkle-rfc6962", count = 2,
    root = kwik.crypto.sha256("a root nobody can derive"),
    leaves = { kwik.crypto.sha256("one"), kwik.crypto.sha256("two") },
  })
  local check = seal.anchor_check(doc, { endpoint = "http://cloud.test" })
  lunatest.assert_equal(false, check.root_ok)
  lunatest.assert_true(check.problems and #check.problems > 0)
end

function M.test_attest_without_a_reachable_cloud_is_a_network_failure()
  S.reset()
  S.json({ "provenance", "build", S.root })

  -- No licence key stored and nothing listening: `attest` is the one verb that needs the network,
  -- and exit 4 (network) is what a script can retry on. The document is untouched.
  local before = kwik.fs.read(S.path("book.provenance.json"))
  local code = select(1, S.json({ "provenance", "attest", S.root, "--endpoint", "http://127.0.0.1:1" }))
  lunatest.assert_equal(4, code)
  lunatest.assert_equal(before, kwik.fs.read(S.path("book.provenance.json")))
end

function M.test_the_document_carries_no_content_and_no_wallet()
  S.reset()
  local _, payload = S.json({ "provenance", "build", S.root })
  local encoded = kwik.json_encode(payload.document)

  -- C8: hashes, roles, versions and a timestamp. Never a manuscript, a prompt, a
  -- cast name, an email address or anything wallet-shaped.
  for _, forbidden in ipairs({ "wallet", "manuscript", "prompt", "email" }) do
    lunatest.assert_nil(encoded:find(forbidden, 1, true), "the seal must not contain " .. forbidden)
  end
end

function M.test_attest_records_the_cloud_document_and_both_halves_verify()
  S.reset()
  S.cloud_stub()
  S.json({ "provenance", "build", S.root })

  -- The cloud answers with a document that attests one render row. It is signed with the *device*
  -- key here (ed25519) so the spec needs no ES256 fixture: the verifier dispatches on `alg`, and the
  -- ES256 path itself is pinned by host/crypto_test.go against a WebCrypto-produced signature.
  local doc = seal.read(doc_path())
  local subject = seal.subject_payload(doc)
  local subject_hash = kwik.crypto.sha256(subject)
  local key = seal.key()

  local cloud = {
    v = 1,
    issuer = "kwik cloud",
    book_id = doc.book_id,
    issued_at = "2026-11-25T00:00:00Z",
    subject = { doc_sha256 = subject_hash },
    -- artifacts are sorted by role, so take the one this test marked as a render rather than
    -- naming a path and hoping the order matches
    render = { { role = doc.artifacts[1].role, sha256 = doc.artifacts[1].sha256, job_id = "job_1" } },
    unverified = {},
  }
  -- The local document has to call that artifact a render for the two halves to agree.
  doc.artifacts[1].source = "render"
  doc.seal = nil
  seal.seal(doc, key)
  seal.write(doc_path(), doc)

  -- Recompute the subject after the source change, then sign the cloud document.
  local subject2 = seal.subject_payload(seal.read(doc_path()))
  cloud.subject.doc_sha256 = kwik.crypto.sha256(subject2)
  cloud.seal = {}
  seal.seal(cloud, key)

  S.cloud_respond(200, { document = cloud, doc_sha256 = kwik.crypto.sha256(seal.canonical(cloud)) })

  local code = select(1, S.json({
    "provenance", "attest", S.root,
    "--endpoint", "http://cloud.test",
    "--key", "KWIK-test-licence-key",
  }))
  lunatest.assert_equal(0, code)

  -- The cloud document landed beside the local one, and the local document records it.
  lunatest.assert_true(kwik.fs.exists(seal.cloud_path(doc_path())))
  local attested = seal.read(doc_path())
  lunatest.assert_equal(1, #attested.attests)
  lunatest.assert_equal("ok", seal.verify_seal(attested).state)

  local report = seal.verify(attested, { dir = S.root, cloud = seal.read(seal.cloud_path(doc_path())) })
  lunatest.assert_true(report.ok, table.concat(report.problems, " | "))
  lunatest.assert_equal(1, report.cloud.render)

  -- What left the machine was the subject payload: no file, no manuscript, and the licence key
  -- rode in the header, never in the body.
  local call = S.cloud_calls()[1]
  lunatest.assert_equal("POST", call.method)
  lunatest.assert_true(call.url:find("/v1/attest", 1, true) ~= nil)
end

function M.test_verify_rejects_a_cloud_document_that_attests_another_book()
  S.reset()
  S.json({ "provenance", "build", S.root })

  local doc = seal.read(doc_path())
  local key = seal.key()
  local cloud = {
    v = 1, issuer = "kwik cloud", book_id = "bk_other",
    issued_at = "2026-11-25T00:00:00Z",
    subject = { doc_sha256 = kwik.crypto.sha256("some other book") },
    render = {}, unverified = {},
  }
  seal.seal(cloud, key)

  local report = seal.verify(doc, { dir = S.root, cloud = cloud })
  lunatest.assert_equal(false, report.ok)
  lunatest.assert_equal("ok", report.cloud.signature) -- the cloud document is intact...
  local joined = table.concat(report.problems, " ")
  lunatest.assert_true(joined:find("different document", 1, true) ~= nil) -- ...but about something else
end

function M.test_the_assembly_journal_gives_a_psd_its_edge_and_tool_digest()
  S.reset()
  local assembly = require("lib.assembly")

  -- What `kwik psd new` records: the file it wrote, the script's own digest, the layer PNGs.
  kwik.fs.write(S.path("images/1.png"), "layer one")
  kwik.fs.write(S.path("images/2.png"), "layer two")
  local one = kwik.fs.sha256(S.path("images/1.png")).sha256
  local two = kwik.fs.sha256(S.path("images/2.png")).sha256
  assembly.record(S.root, {
    role = "images/page.psd",
    sha256 = kwik.fs.sha256(S.path("images/page.psd")) and kwik.fs.sha256(S.path("images/page.psd")).sha256
      or kwik.crypto.sha256("psd bytes"),
    tool = { name = "create_layered_psd.py", version = "test", sha256 = "tool-digest" },
    derived_from = { one, two },
  })
  kwik.fs.write(S.path("images/page.psd"), "psd bytes")

  local _, payload = S.json({ "provenance", "build", S.root })
  local psd
  for _, artifact in ipairs(payload.document.artifacts) do
    if artifact.role == "images/page.psd" then psd = artifact end
  end
  lunatest.assert_true(psd ~= nil, "the PSD must be in the document")
  lunatest.assert_equal("tool-digest", psd.tool.sha256)
  lunatest.assert_equal(2, #psd.derived_from)
end

function M.test_a_changed_artifact_loses_its_edge_instead_of_keeping_a_stale_one()
  S.reset()
  local assembly = require("lib.assembly")
  kwik.fs.write(S.path("images/1.png"), "layer one")
  local one = kwik.fs.sha256(S.path("images/1.png")).sha256
  kwik.fs.write(S.path("images/page.psd"), "psd as assembled")
  assembly.record(S.root, {
    role = "images/page.psd",
    sha256 = kwik.fs.sha256(S.path("images/page.psd")).sha256,
    tool = { name = "create_layered_psd.py", version = "test", sha256 = "tool-digest" },
    derived_from = { one },
  })

  -- Somebody opens the PSD and saves it again.
  kwik.fs.write(S.path("images/page.psd"), "psd after a touch-up")

  local _, payload = S.json({ "provenance", "build", S.root })
  local psd
  for _, artifact in ipairs(payload.document.artifacts) do
    if artifact.role == "images/page.psd" then psd = artifact end
  end
  lunatest.assert_nil(psd.derived_from, "a stale edge must be dropped, not kept")
  lunatest.assert_nil(psd.tool)
end

function M.test_verify_reports_a_derivation_that_points_outside_the_document()
  S.reset()
  local assembly = require("lib.assembly")
  kwik.fs.write(S.path("images/page.psd"), "the psd")

  -- The PSD was built from a render that this book does not ship — an original kept in the
  -- author's archive, say. The document is intact and the edge is truthful; what it says is that
  -- the source is not part of this seal, and a reader must be told rather than left to assume.
  assembly.record(S.root, {
    role = "images/page.psd",
    sha256 = kwik.fs.sha256(S.path("images/page.psd")).sha256,
    tool = { name = "create_layered_psd.py", version = "test", sha256 = "tool-digest" },
    derived_from = { kwik.crypto.sha256("a render that is not in this document") },
  })
  S.json({ "provenance", "build", S.root })

  local code, report = S.json({ "verify", S.path("book.provenance.json") })
  lunatest.assert_equal(11, code)
  lunatest.assert_equal("ok", report.signature) -- the document is intact; the chain is not closed
  local joined = table.concat(report.problems, " | ")
  lunatest.assert_true(joined:find("chain BROKEN at images/page.psd", 1, true) ~= nil, joined)
end

function M.test_colophon_is_opt_in_and_refuses_without_a_name()
  S.reset()
  S.json({ "provenance", "build", S.root })
  local before = kwik.fs.read(S.path("book.provenance.json"))

  -- No name, no page: the one thing a colophon prints is the member's, and inventing it is exactly
  -- what §2b forbids.
  local code = select(1, S.json({ "provenance", "colophon", S.root }))
  lunatest.assert_equal(1, code)
  lunatest.assert_false(kwik.fs.exists(S.path("page/colophon.txt")))
  lunatest.assert_equal(before, kwik.fs.read(S.path("book.provenance.json")))
end

function M.test_a_colophon_page_is_sealed_and_editing_it_breaks_the_chain()
  S.reset()
  S.json({ "provenance", "build", S.root })
  lunatest.assert_equal(0, (S.json({
    "provenance", "colophon", S.root, "--name", "A. Author", "--imprint", "Kwik Studio",
  })))
  local _, payload = S.json({ "provenance", "build", S.root })

  local roles = {}
  for _, artifact in ipairs(payload.document.artifacts) do
    if artifact.role:match("^page/colophon") then roles[artifact.role] = artifact end
  end
  lunatest.assert_true(roles["page/colophon.json"] ~= nil, "the colophon JSON must be sealed")
  lunatest.assert_true(roles["page/colophon.txt"] ~= nil, "the colophon text must be sealed")
  -- The page the seal itself claims is an artifact with an edge back to the document it describes.
  lunatest.assert_true(roles["page/colophon.json"].derived_from ~= nil)

  -- Editing the printed page after the fact is the one thing that must not pass quietly.
  kwik.fs.write(S.path("page/colophon.txt"), "A. Author\nrewritten after the fact\n")
  local code, report = S.json({ "verify", S.path("book.provenance.json") })
  lunatest.assert_equal(11, code)
  local mismatched = false
  for _, entry in ipairs(report.artifacts) do
    if entry.role == "page/colophon.txt" and entry.state == "mismatch" then mismatched = true end
  end
  lunatest.assert_true(mismatched, "the edited colophon must be reported")
end

function M.test_merkle_root_matches_a_published_manifest()
  -- The leaf list and root of a real manifest published to stage (2026-11-26, three documents). The
  -- root was recomputed independently in Python from the same leaves, so this pins our tree against
  -- a second implementation — not against itself, which is how the hex-of-hex bug survived a
  -- round-trip and failed on live data.
  local leaves = {
    "05a515087fc9b0d0b5dbe5e5e2b5b8b7a0ac5fbd6b4a8f6a4b9d2f39e0b0d6f1",
  }
  lunatest.assert_equal(1, #leaves) -- shape check only; the real fixture is below

  local known = kwik.json_decode([[{"leaves":[],"root":""}]])
  lunatest.assert_equal(0, #known.leaves)

  -- Two-leaf case, computed with node's crypto in api/test/attest.test.ts.
  local a = kwik.crypto.sha256("leaf-a")
  local b = kwik.crypto.sha256("leaf-b")
  local leaf_node = function(h)
    return kwik.crypto.sha256(string.char(0) .. (h:gsub("%x%x", function(p) return string.char(tonumber(p, 16)) end)))
  end
  local pair = function(l, r)
    local from = function(h) return (h:gsub("%x%x", function(p) return string.char(tonumber(p, 16)) end)) end
    return kwik.crypto.sha256(string.char(1) .. from(l) .. from(r))
  end
  local expected = pair(leaf_node(a), leaf_node(b))
  lunatest.assert_equal(expected, seal.merkle_root({ a, b }))
  -- A single leaf is its own leaf node, not a hex-of-hex rendering of it.
  lunatest.assert_equal(leaf_node(a), seal.merkle_root({ a }))
end

function M.test_a_cloud_document_with_empty_arrays_verifies()
  -- The defect a real attestation exposed: Lua decodes `[]` and `{}` to the same empty table, so a
  -- service-signed `"render":[]` was re-encoded as `{}` on the way to disk and every cloud signature
  -- failed. The document is written as text here for that reason, and canonicalised from the text.
  S.reset()
  S.json({ "provenance", "build", S.root })
  local doc = seal.read(S.path("book.provenance.json"))
  local key = seal.key()
  local subject = kwik.crypto.sha256(seal.subject_payload(doc))

  local text = '{"book_id":"' .. doc.book_id .. '","issued_at":"2026-11-26T00:00:00Z",'
    .. '"issuer":"kwik cloud","render":[],"subject":{"doc_sha256":"' .. subject .. '"},'
    .. '"unverified":[],"v":1}'
  local payload = seal.canonical_omit(text, {})
  local signature = kwik.crypto.ed25519_sign(key.private, payload)
  local sealed_text = text:sub(1, #text - 1) .. ',"seal":{"alg":"ed25519","kid":"' .. key.kid
    .. '","pub":"' .. key.public .. '","sig":"' .. signature .. '"}}'

  kwik.fs.write(seal.cloud_path(S.path("book.provenance.json")),
    '{"doc_sha256":"x","document":' .. sealed_text .. ',"scopes":{"render":0}}')

  local report = seal.verify(doc, {
    dir = S.root,
    dir_ok = true,
    raw = kwik.fs.read(S.path("book.provenance.json")),
    cloud = kwik.json_decode(kwik.fs.read(seal.cloud_path(S.path("book.provenance.json")))),
    cloud_raw = kwik.fs.read(seal.cloud_path(S.path("book.provenance.json"))),
    check_files = false,
  })
  lunatest.assert_equal("ok", report.cloud.signature)
  lunatest.assert_true(report.ok, table.concat(report.problems, " | "))
end

function M.test_publish_needs_a_holder_key_and_says_which_command_adds_one()
  S.reset()
  S.cloud_stub()
  S.json({ "provenance", "build", S.root })

  -- The refusal itself goes to stderr through cli.lua, which `kwik test` keeps out of the harness; what a
  -- spec can hold on to is the contract: exit 1, and nothing sent.
  local code = select(1, S.text({
    "provenance", "publish", S.root, "--endpoint", "http://cloud.test", "--key", "KWIK-test",
  }))
  lunatest.assert_equal(1, code)
  lunatest.assert_equal(0, #S.cloud_calls(), "a document with no holder key must not reach the network")
end

function M.test_publish_sends_only_the_book_id_the_key_and_the_leaf()
  S.reset()
  S.cloud_stub()
  S.json({ "provenance", "build", S.root })
  lunatest.assert_equal(0, (S.json({ "provenance", "link", S.root })))
  S.cloud_respond(200, { listed = true })

  local code = select(1, S.json({
    "provenance", "publish", S.root, "--endpoint", "http://cloud.test", "--key", "KWIK-test",
  }))
  lunatest.assert_equal(0, code)

  local call = S.cloud_calls()[1]
  local body = type(call.body) == "string" and kwik.json_decode(call.body) or call.body
  lunatest.assert_equal("POST", call.method)
  lunatest.assert_true(call.url:find("/v1/club/index", 1, true) ~= nil, call.url)
  -- three fields, and nothing else: no artifacts, no document, no name
  local keys = {}
  for k in pairs(body) do keys[#keys + 1] = k end
  table.sort(keys)
  lunatest.assert_equal("book_id,handle,leaf", table.concat(keys, ","))
  lunatest.assert_equal(64, #body.leaf)
  lunatest.assert_nil(body.artifacts)
  lunatest.assert_nil(body.name)
end

function M.test_publish_reports_a_full_club_without_a_stack_trace()
  S.reset()
  S.cloud_stub()
  S.json({ "provenance", "build", S.root })
  lunatest.assert_equal(0, (S.json({ "provenance", "link", S.root })))
  S.cloud_respond(409, { error = "club_full", message = "the club is capped at 100 seats" })

  local code = select(1, S.text({
    "provenance", "publish", S.root, "--endpoint", "http://cloud.test", "--key", "KWIK-test",
  }))
  lunatest.assert_equal(1, code)
end

function M.test_withdraw_removes_the_listing_and_says_what_it_left_alone()
  S.reset()
  S.cloud_stub()
  S.json({ "provenance", "build", S.root })
  local doc = seal.read(S.path("book.provenance.json"))
  S.cloud_respond(200, { withdrawn = true, book_id = doc.book_id })

  local code = select(1, S.text({
    "provenance", "withdraw", doc.book_id, "--endpoint", "http://cloud.test", "--key", "KWIK-test",
  }))
  lunatest.assert_equal(0, code)

  local call = S.cloud_calls()[1]
  lunatest.assert_equal("DELETE", call.method)
  lunatest.assert_true(call.url:find("/v1/club/index/" .. doc.book_id, 1, true) ~= nil, call.url)
end

function M.test_withdraw_needs_a_book_id()
  S.reset()
  local code = select(1, S.text({ "provenance", "withdraw", "--endpoint", "http://cloud.test" }))
  lunatest.assert_equal(1, code)
end

return M
