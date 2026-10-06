--- exporter_spec.lua
-- `kwik exporter` — the CLI side of the mailbox protocol (SPEC.md §28).
--
-- All offline: no Photoshop, no panel, no network. The "panel" is the two files
-- a real one writes (PROTOCOL.md §2), so what these tests pin is the CLI's half
-- of the contract — including the failure that matters most in practice, a
-- project where the panel has never been opened.

local S = require("exporter_support")
local M = {}

S.suite(M)

-- ---------------------------------------------------------------------------
-- status
-- ---------------------------------------------------------------------------

function M.test_status_of_a_project_with_no_panel()
  local root = S.project()
  local code, doc = S.run({ "status" }, root)

  lunatest.assert_equal(0, code)
  lunatest.assert_equal("file", doc.transport)
  lunatest.assert_equal(1, doc.protocol)
  lunatest.assert_equal(root, doc.project.root)
  lunatest.assert_false(doc.plugin.connected)
  -- The queue is reportable even when the mailbox has never been written to,
  -- because "nothing is queued" and "not a project" are different answers.
  lunatest.assert_equal(0, doc.queue.outbox)
  lunatest.assert_equal(0, doc.queue.stale)
end

function M.test_status_reports_a_connected_panel()
  local root = S.project()
  S.heartbeat(root, 1)

  local code, doc = S.run({ "status" }, root)

  lunatest.assert_equal(0, code)
  lunatest.assert_true(doc.plugin.connected)
  lunatest.assert_equal("0.1.0-test", doc.plugin.plugin)
  lunatest.assert_equal("page01.psd", doc.plugin.active_document)
end

function M.test_status_treats_a_stale_heartbeat_as_disconnected()
  local root = S.project()
  S.heartbeat(root, 120)

  local _, doc = S.run({ "status" }, root)

  lunatest.assert_false(doc.plugin.connected)
  lunatest.assert_true(doc.plugin.heartbeat_age_s >= 120)
end

function M.test_status_outside_a_project_is_exit_9()
  local code = select(2, S.capture({ "exporter", "status", "--project", os.tmpname() }))
  lunatest.assert_equal(9, code)
end

-- ---------------------------------------------------------------------------
-- the catalog
-- ---------------------------------------------------------------------------

function M.test_verbs_lists_the_catalog_with_required_args()
  local root = S.project()
  local code, doc = S.run({ "verbs" }, root)

  lunatest.assert_equal(0, code)

  local by_name = {}
  for _, entry in ipairs(doc) do
    by_name[entry.verb] = entry
  end

  lunatest.assert_true(by_name["ping"] ~= nil)
  lunatest.assert_equal(0, #by_name["ping"].required)
  lunatest.assert_equal("root", by_name["project.open"].required[1])
  lunatest.assert_equal("path", by_name["simulator.load"].required[1])
  -- Advisory args are documented as advisory: the handler ignores them today.
  lunatest.assert_equal("psds", by_name["export.images"].advisory[1])
end

function M.test_verbs_json_is_deterministic()
  local root = S.project()
  local _, first = S.run({ "verbs" }, root)
  local _, second = S.run({ "verbs" }, root)
  lunatest.assert_equal(kwik.json_encode(first), kwik.json_encode(second))
end

-- ---------------------------------------------------------------------------
-- sending a command
-- ---------------------------------------------------------------------------

function M.test_run_writes_a_command_the_panel_can_execute()
  local root = S.project()
  S.heartbeat(root, 1)

  -- The panel answers from a second process in real life; here it is enough to
  -- check the command half, which is what the CLI owns.
  local _, _, out = S.run({ "run", "ping", "--dry-run" }, root)

  local preview = kwik.json_decode(out)
  lunatest.assert_equal("ping", preview.verb)
  lunatest.assert_equal(1, preview.protocol)
end

function M.test_dry_run_writes_nothing()
  local root = S.project()
  S.heartbeat(root, 1)

  local code = S.run({ "run", "ping", "--dry-run" }, root)
  lunatest.assert_equal(0, code)
  lunatest.assert_equal(0, #S.pending(root))
end

function M.test_run_without_a_panel_is_exit_12()
  local root = S.project()
  local code, err = S.run_err({ "run", "ping" }, root)

  lunatest.assert_equal(12, code)
  lunatest.assert_match("panel", err)
end

function M.test_ping_without_a_panel_is_exit_12_and_queues_nothing()
  local root = S.project()
  local code = S.run_err({ "ping" }, root)

  lunatest.assert_equal(12, code)
  -- require_panel refuses before the command is written: a refused command must
  -- not be left in the mailbox for a later panel to run.
  lunatest.assert_equal(0, #S.pending(root))
end

function M.test_a_protocol_mismatch_is_reported_not_ignored()
  local root = S.project()
  S.heartbeat(root, 1, 99)

  local code, err = S.run_err({ "run", "ping" }, root)

  lunatest.assert_equal(12, code)
  lunatest.assert_match("protocol 99", err)
  lunatest.assert_equal(0, #S.pending(root))
end

function M.test_unknown_verb_is_a_usage_error()
  local root = S.project()
  local code = select(2, S.capture({
    "exporter", "run", "export.everything", "--project", root,
  }))
  lunatest.assert_equal(1, code)
end

function M.test_unknown_subcommand_is_a_usage_error()
  local root = S.project()
  local code = select(2, S.capture({ "exporter", "nonsense", "--project", root }))
  lunatest.assert_equal(1, code)
end

-- ---------------------------------------------------------------------------
-- the export shortcuts
-- ---------------------------------------------------------------------------

function M.test_export_needs_pages_or_all()
  local root = S.project()
  S.heartbeat(root, 1)

  local code = select(2, S.capture({
    "exporter", "export", "--images", "--project", root,
  }))
  lunatest.assert_equal(1, code)
end

function M.test_export_needs_at_least_one_output()
  local root = S.project()
  S.heartbeat(root, 1)

  local code = select(2, S.capture({
    "exporter", "export", "page01", "--project", root,
  }))
  lunatest.assert_equal(1, code)
end

function M.test_export_previews_the_selections_arguments()
  local root = S.project()
  S.heartbeat(root, 1)

  local _, _, out = S.run({ "export", "page01", "page02", "--images", "--dry-run" }, root)
  local preview = kwik.json_decode(out)

  lunatest.assert_equal("export.selections", preview.verb)
  lunatest.assert_equal(2, #preview.args.selections)
  -- `page01` is normalised to the .psd the panel expects, with its alias.
  lunatest.assert_equal("page01.psd", preview.args.selections[1].name)
  lunatest.assert_equal("page01", preview.args.selections[1].alias)
  lunatest.assert_true(preview.args.images)
  lunatest.assert_false(preview.args.code)
  lunatest.assert_equal(0, #S.pending(root))
end

function M.test_publish_all_drops_the_page_list()
  local root = S.project()
  S.heartbeat(root, 1)

  local _, _, out = S.run({ "publish", "--code", "--dry-run" }, root)
  local preview = kwik.json_decode(out)

  lunatest.assert_equal("export.selections", preview.verb)
  lunatest.assert_true(preview.args.all)
  lunatest.assert_equal(0, #preview.args.selections)
  lunatest.assert_true(preview.args.code)
end

-- ---------------------------------------------------------------------------
-- serve
-- ---------------------------------------------------------------------------

function M.test_serve_needs_a_project()
  local code = select(2, S.capture({ "exporter", "serve", "--project", os.tmpname() }))
  lunatest.assert_equal(9, code)
end

return M
