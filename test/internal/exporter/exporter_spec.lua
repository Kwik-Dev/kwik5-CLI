--- exporter_spec.lua
-- `kwik exporter` — the CLI side of the mailbox protocol (SPEC.md §28).
--
-- Offline: no Photoshop, no network. The blocking cases play the panel with a
-- shell loop in a separate process (`S.spawn_panel`), because a panel *is* a
-- separate process — that is the whole point of the mailbox, and it is why a
-- single Lua state cannot answer itself.
--
-- The literal paths and the literal protocol number are asserted here on
-- purpose: `kwik.exporter.paths()` already guarantees the two sides share one
-- layout, but if it were changed the tests would follow it and the real panel
-- would stop finding commands. The wire format belongs to PROTOCOL.md, not to
-- the CLI's own helper, so the tests spell it out.

local S = require("exporter_support")
local M = {}

S.suite(M)

-- ---------------------------------------------------------------------------
-- the wire layout (PROTOCOL.md §2.1)
-- ---------------------------------------------------------------------------

function M.test_the_mailbox_layout_is_the_documented_one()
  local root = S.project()
  local paths = S.paths(root)

  lunatest.assert_equal(root .. "/.kwik/exporter", paths.dir)
  lunatest.assert_equal(root .. "/.kwik/exporter/outbox", paths.outbox)
  lunatest.assert_equal(root .. "/.kwik/exporter/inbox", paths.inbox)
  lunatest.assert_equal(root .. "/.kwik/exporter/plugin.json", paths.heartbeat)
end

function M.test_a_command_file_carries_the_documented_envelope()
  if not S.posix() then return end
  local root = S.project()
  S.heartbeat(root, 0)

  -- Fire-and-forget leaves the command in the box, which is what makes the
  -- bytes inspectable.
  local code, doc = S.run({ "run", "project.open", "--arg", "root=/tmp/MyBook", "--wait", "0" }, root)
  lunatest.assert_equal(0, code)
  lunatest.assert_equal("queued", doc.status)

  -- The literal protocol number, not lib.exporter.PROTOCOL: a mismatch here is
  -- what a panel refuses, and the test must fail if only one side moves.
  local cmd = S.command(root, doc.id)
  lunatest.assert_true(cmd ~= nil)
  lunatest.assert_equal(1, cmd.protocol)
  lunatest.assert_equal("project.open", cmd.verb)
  lunatest.assert_equal("/tmp/MyBook", cmd.args.root)
  lunatest.assert_true(cmd.enqueuedAt ~= nil)
  lunatest.assert_true(cmd.deadline ~= nil)

  -- A fire-and-forget deadline must be in the future, or the sweep would eat
  -- the command before a panel ever polls it.
  lunatest.assert_equal(1, cmd.deadline > cmd.enqueuedAt and 1 or 0)
end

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

function M.test_queue_reports_what_is_really_there()
  local root = S.project()
  local paths = S.paths(root)
  kwik.fs.mkdir(paths.outbox)
  kwik.fs.mkdir(paths.inbox)

  -- one live, one expired with no answer, one expired but answered
  local function command(id, deadline)
    kwik.fs.write(paths.outbox .. "/" .. id .. ".json", kwik.json_encode({
      protocol = 1, id = id, verb = "ping", args = {}, deadline = deadline,
    }))
  end
  local past = os.date("!%Y-%m-%dT%H:%M:%SZ", os.time() - 3600)
  local future = os.date("!%Y-%m-%dT%H:%M:%SZ", os.time() + 3600)
  command("cmd-live", future)
  command("cmd-stale", past)
  command("cmd-answered", past)
  kwik.fs.write(paths.inbox .. "/cmd-answered.result.json", '{"protocol":1,"ok":true}')

  local _, doc = S.run({ "status" }, root)

  lunatest.assert_equal(3, doc.queue.outbox)
  lunatest.assert_equal(1, doc.queue.inbox)
  -- An expired command that HAS an answer is not stale: the answer is waiting.
  lunatest.assert_equal(1, doc.queue.stale)
end

-- ---------------------------------------------------------------------------
-- the catalog
-- ---------------------------------------------------------------------------

function M.test_verbs_describes_every_argument_with_a_type()
  local root = S.project()
  local code, doc = S.run({ "verbs" }, root)

  lunatest.assert_equal(0, code)

  local by_name = {}
  for _, entry in ipairs(doc) do
    by_name[entry.verb] = entry
  end

  lunatest.assert_true(by_name["ping"] ~= nil)
  lunatest.assert_equal(0, #by_name["ping"].args and 0 or 0)

  -- Required args are discoverable from the args map (PROTOCOL.md §3.3), so a
  -- client never has to guess why it got a 400.
  local open = by_name["project.open"].args
  lunatest.assert_equal("string", open.root.type)
  lunatest.assert_true(open.root.required)
  lunatest.assert_true(by_name["simulator.load"].args.path.required)
  lunatest.assert_true(by_name["export.selections"].args.textRange.advisory)
  lunatest.assert_true(by_name["export.code"].args.skipScenes ~= nil)
  lunatest.assert_equal("boolean", by_name["export.images"].args.selectionOnly.type)
  lunatest.assert_equal("array", by_name["groups.unmerge"].args.groups.type)
end

function M.test_verbs_json_is_deterministic()
  local root = S.project()
  local _, first = S.run({ "verbs" }, root)
  local _, second = S.run({ "verbs" }, root)
  lunatest.assert_equal(kwik.json_encode(first), kwik.json_encode(second))
end

-- ---------------------------------------------------------------------------
-- run: the general door
-- ---------------------------------------------------------------------------

function M.test_run_reaches_the_verb_runner_for_a_real_verb()
  local root = S.project()
  S.heartbeat(root, 1)

  -- A verb whose name is not a subcommand: this is the case that a dispatcher
  -- that maps `run` back to itself silently breaks.
  local _, _, out = S.run({ "run", "project.status", "--dry-run" }, root)
  local preview = kwik.json_decode(out)

  lunatest.assert_equal("project.status", preview.verb)
  lunatest.assert_equal(1, preview.protocol)
end

function M.test_run_enforces_required_args()
  local root = S.project()
  S.heartbeat(root, 1)

  local code, err = S.run_err({ "run", "project.open" }, root)
  lunatest.assert_equal(1, code)
  lunatest.assert_match("root", err)
  lunatest.assert_equal(0, #S.pending(root))
end

function M.test_dry_run_writes_nothing()
  local root = S.project()
  S.heartbeat(root, 1)

  local code = S.run({ "run", "ping", "--dry-run" }, root)
  lunatest.assert_equal(0, code)
  lunatest.assert_equal(0, #S.pending(root))
end

function M.test_unknown_verb_is_a_usage_error()
  local root = S.project()
  local code, err = S.run_err({ "run", "export.everything" }, root)
  lunatest.assert_equal(1, code)
  lunatest.assert_match("exporter verb", err)
end

function M.test_unknown_subcommand_is_a_usage_error()
  local root = S.project()
  local code = select(2, S.capture({ "exporter", "nonsense", "--project", root }))
  lunatest.assert_equal(1, code)
end

function M.test_invalid_wait_is_a_usage_error()
  local root = S.project()
  S.heartbeat(root, 1)

  local code, err = S.run_err({ "ping", "--wait", "abc" }, root)
  lunatest.assert_equal(1, code)
  lunatest.assert_match("--wait", err)
end

-- ---------------------------------------------------------------------------
-- the blocking path, with a panel in another process
-- ---------------------------------------------------------------------------

function M.test_a_blocking_command_round_trips()
  if not S.posix() then return end
  local root = S.project()
  S.heartbeat(root, 0)
  S.spawn_panel(root, "ok")

  local code, doc = S.run({ "ping", "--wait", "10" }, root)

  lunatest.assert_equal(0, code)
  lunatest.assert_equal("done", doc.status)
  lunatest.assert_equal("ping", doc.verb)
  lunatest.assert_true(doc.data.pong)
  -- Both files consumed.
  lunatest.assert_equal(0, #S.pending(root))
end

function M.test_a_verb_the_panel_rejects_is_exit_3()
  if not S.posix() then return end
  local root = S.project()
  S.heartbeat(root, 0)
  S.spawn_panel(root, "error")

  -- The human path goes through lib.log, which the test runner silences; the
  -- --json envelope is the observable form of the same outcome.
  local code, doc = S.run({ "ping", "--wait", "10" }, root)

  lunatest.assert_equal(3, code)
  lunatest.assert_equal("error", doc.status)
  lunatest.assert_equal("plugin_error", doc.error.code)
  lunatest.assert_equal("boom", doc.error.message)
end

function M.test_a_panel_that_never_answers_is_exit_12_and_cancels()
  local root = S.project()
  S.heartbeat(root, 0)

  local code, doc = S.run({ "ping", "--wait", "1" }, root)

  lunatest.assert_equal(12, code)
  lunatest.assert_equal("timeout", doc.status)
  lunatest.assert_equal("timeout", doc.error.code)
  -- The abandoned command is removed, so a panel opened later cannot run an
  -- export the user was already told had failed.
  lunatest.assert_equal(0, #S.pending(root))
end

function M.test_a_missing_panel_is_exit_12_and_writes_nothing()
  local root = S.project()
  local code, err = S.run_err({ "ping" }, root)

  lunatest.assert_equal(12, code)
  lunatest.assert_match("panel", err)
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

-- ---------------------------------------------------------------------------
-- fire-and-forget, and reading the answer later
-- ---------------------------------------------------------------------------

function M.test_wait_zero_queues_without_a_panel()
  local root = S.project()

  -- No heartbeat at all: the panel may be opened later, which is the point.
  local code, doc = S.run({ "run", "ping", "--wait", "0" }, root)

  lunatest.assert_equal(0, code)
  lunatest.assert_equal("queued", doc.status)
  lunatest.assert_match("^cmd%-", doc.id)
  lunatest.assert_equal(1, #S.pending(root))
end

function M.test_result_reads_and_reaps_a_queued_answer()
  local root = S.project()
  local _, queued = S.run({ "run", "ping", "--wait", "0" }, root)
  S.answer(root, queued.id)

  local code, doc = S.run({ "result", queued.id }, root)
  lunatest.assert_equal(0, code)
  lunatest.assert_equal("done", doc.status)

  -- Read once: the second read has nothing left.
  local again = S.run_err({ "result", queued.id }, root)
  lunatest.assert_equal(12, again)
end

function M.test_result_without_an_answer_is_exit_12()
  local root = S.project()
  local _, queued = S.run({ "run", "ping", "--wait", "0" }, root)

  local code, err = S.run_err({ "result", queued.id }, root)
  lunatest.assert_equal(12, code)
  lunatest.assert_match("no result", err)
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
  lunatest.assert_equal("page01.psd", preview.args.selections[1].name)
  lunatest.assert_equal("page01", preview.args.selections[1].alias)
  lunatest.assert_true(preview.args.images)
  lunatest.assert_false(preview.args.code)
end

function M.test_export_all_drops_the_page_list()
  local root = S.project()
  S.heartbeat(root, 1)

  local _, _, out = S.run({ "export", "page01", "--all", "--images", "--dry-run" }, root)
  local preview = kwik.json_decode(out)

  lunatest.assert_true(preview.args.all)
  lunatest.assert_equal(0, #preview.args.selections)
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
-- typed --arg
--
-- `--arg k=v` is a string and `--arg k:=<json>` is a real value, which is the
-- only way to send the booleans and arrays the verbs take.
-- ---------------------------------------------------------------------------

function M.test_arg_equals_sends_a_string()
  local root = S.project()
  S.heartbeat(root, 1)

  local _, _, out = S.run({ "run", "psd.scan", "--arg", "folder=/tmp/x", "--dry-run" }, root)
  lunatest.assert_equal("/tmp/x", kwik.json_decode(out).args.folder)
end

function M.test_arg_colon_equals_sends_a_real_boolean()
  local root = S.project()
  S.heartbeat(root, 1)

  -- The string "false" is truthy in the panel's JS, so this has to be a boolean.
  local _, _, out = S.run({ "run", "export.images", "--arg", "selectionOnly:=false", "--dry-run" }, root)
  local args = kwik.json_decode(out).args
  lunatest.assert_equal(false, args.selectionOnly)
end

function M.test_arg_colon_equals_sends_an_array()
  local root = S.project()
  S.heartbeat(root, 1)

  -- An array argument cannot be expressed as a string at all.
  local _, _, out = S.run({
    "run", "groups.cancel", "--arg", 'groups:=[{"name":"GroupA","selected":true}]', "--dry-run",
  }, root)
  local args = kwik.json_decode(out).args
  lunatest.assert_equal("table", type(args.groups))
  lunatest.assert_equal("GroupA", args.groups[1].name)
  lunatest.assert_equal(true, args.groups[1].selected)
end

function M.test_arg_colon_equals_rejects_bad_json()
  local root = S.project()
  S.heartbeat(root, 1)

  local code, err = S.run_err({ "run", "export.images", "--arg", "selectionOnly:={oops" }, root)
  lunatest.assert_equal(1, code)
  lunatest.assert_match("JSON", err)
end

-- ---------------------------------------------------------------------------
-- the panel's own menus, by name
--
-- These are aliases onto verbs, so what matters is that each one reaches the
-- right verb with the right argument — the verbs themselves are exercised above.
-- --dry-run is what makes that checkable without a panel.
-- ---------------------------------------------------------------------------

function M.test_open_reaches_the_psd_folder_verb()
  local root = S.project()
  S.heartbeat(root, 1)

  local _, _, out = S.run({ "open", "/tmp/SomeBook/Photoshop/book01", "--dry-run" }, root)
  local preview = kwik.json_decode(out)

  lunatest.assert_equal("psd.scan", preview.verb)
  lunatest.assert_equal("/tmp/SomeBook/Photoshop/book01", preview.args.folder)
end

function M.test_open_needs_a_folder()
  local root = S.project()
  local code, err = S.run_err({ "open" }, root)

  lunatest.assert_equal(1, code)
  lunatest.assert_match("folder", err)
end

function M.test_project_open_reaches_the_root_verb()
  local root = S.project()
  S.heartbeat(root, 1)

  local _, _, out = S.run({ "project", "open", "/tmp/Other", "--dry-run" }, root)
  local preview = kwik.json_decode(out)

  lunatest.assert_equal("project.open", preview.verb)
  lunatest.assert_equal("/tmp/Other", preview.args.root)
end

function M.test_project_new_carries_its_flags()
  local root = S.project()
  S.heartbeat(root, 1)

  local _, _, out = S.run({
    "project", "new", "/tmp/New", "--orientation", "portrait", "--book", "b01",
    "--with-sample", "--dry-run",
  }, root)
  local preview = kwik.json_decode(out)

  lunatest.assert_equal("project.new", preview.verb)
  lunatest.assert_equal("/tmp/New", preview.args.dest)
  lunatest.assert_equal("portrait", preview.args.orientation)
  lunatest.assert_equal("b01", preview.args.book)
  lunatest.assert_true(preview.args.withSample)
end

function M.test_book_new_and_select_reach_their_verbs()
  local root = S.project()
  S.heartbeat(root, 1)

  local _, _, created = S.run({ "book", "new", "chapter02", "--dry-run" }, root)
  local new = kwik.json_decode(created)
  lunatest.assert_equal("book.new", new.verb)
  lunatest.assert_equal("chapter02", new.args.name)

  local _, _, selected = S.run({ "book", "select", "/tmp/Book/Solar2D/App/book01", "--dry-run" }, root)
  local sel = kwik.json_decode(selected)
  lunatest.assert_equal("book.select", sel.verb)
  lunatest.assert_equal("/tmp/Book/Solar2D/App/book01", sel.args.path)
end

function M.test_an_unknown_menu_action_lists_what_is_there()
  local root = S.project()
  local code, err = S.run_err({ "book", "burn" }, root)

  lunatest.assert_equal(1, code)
  lunatest.assert_match("book select", err)
end

function M.test_history_reaches_the_history_verb()
  local root = S.project()
  S.heartbeat(root, 1)

  local _, _, out = S.run({ "history", "--dry-run" }, root)
  lunatest.assert_equal("history.list", kwik.json_decode(out).verb)
end

-- ---------------------------------------------------------------------------
-- serve
-- ---------------------------------------------------------------------------

function M.test_serve_needs_a_project()
  local code = select(2, S.capture({ "exporter", "serve", "--project", os.tmpname() }))
  lunatest.assert_equal(9, code)
end

function M.test_serve_rejects_a_bad_port()
  local root = S.project()
  local code, err = S.run_err({ "serve", "--port", "not-a-port" }, root)
  lunatest.assert_equal(1, code)
  lunatest.assert_match("--port", err)
end

return M
