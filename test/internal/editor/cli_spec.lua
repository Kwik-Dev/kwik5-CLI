--- cli_spec.lua
-- `kwik editor` through the real dispatch (docs/EDITOR-TESTING.md §3.5, L2).
--
-- The controller specs drive `editor_controller.dispatch`; this suite drives
-- `cli.main`, so it proves the argv layer: the positional `<name>` and the
-- `--layer`/`--class`/… address flags reach the same target, `--json` prints the
-- result document, and the exit codes are the controller's (SPEC.md §13).
--
-- The equality case is the "one writer" test in argv form: `kwik editor layer
-- get <name> --json`'s `data` must be byte-identical to `kwik layer get <name>
-- --json`, because both call the same `lib.layer_ops` core.

local E = require("editor_support")

local M = {}

E.suite(M)

-- ---------------------------------------------------------------------------
-- inspect
-- ---------------------------------------------------------------------------

function M.test_state_json_is_the_result_document()
  E.reset()
  local code, out = E.cli{ "editor", "state", "--project", E.root, "--json" }
  lunatest.assert_equal(0, code)

  local result = kwik.json_decode(out)
  lunatest.assert_equal(true, result.ok)
  lunatest.assert_equal("state", result.cmd)
  lunatest.assert_equal(false, result.changed)
  lunatest.assert_equal(E.BOOK, result.data.book)

  -- the selection's books are the `book list --json` document, unmodified
  lunatest.assert_equal(E.cli_json{ "book", "list", "--project", E.root, "--json" },
    kwik.json_encode(result.data.books))
end

function M.test_the_json_document_carries_the_normalized_target()
  E.reset()
  local code, out = E.cli{ "editor", "layer", "get", "hero", "--project", E.root, "--json" }
  lunatest.assert_equal(0, code)

  local result = kwik.json_decode(out)
  lunatest.assert_equal("layer.get", result.cmd)
  lunatest.assert_equal(E.BOOK, result.target.book)
  lunatest.assert_equal("hero", result.target.layer)
end

-- `--class` is an address flag, and the positional names the layer it is on
function M.test_explicit_address_flags_reach_the_target()
  E.reset()
  local code, out = E.cli{ "editor", "class", "get", "hero", "--class", "video",
    "--project", E.root, "--json" }
  lunatest.assert_equal(0, code)

  local result = kwik.json_decode(out)
  lunatest.assert_equal("class.get", result.cmd)
  lunatest.assert_equal("hero", result.target.layer)
  lunatest.assert_equal("video", result.target.class)
end

-- ---------------------------------------------------------------------------
-- the one writer (docs/EDITOR-TESTING.md §3.5)
-- ---------------------------------------------------------------------------

function M.test_layer_get_equals_the_layer_verb()
  E.reset()
  local verb = E.cli_json{ "layer", "get", "hero", "--book", E.BOOK,
    "--project", E.root, "--json" }

  local code, out = E.cli{ "editor", "layer", "get", "hero", "--book", E.BOOK,
    "--project", E.root, "--json" }
  lunatest.assert_equal(0, code)

  local result = kwik.json_decode(out)
  lunatest.assert_equal("layer.get", result.cmd)
  lunatest.assert_equal(false, result.changed)
  lunatest.assert_equal(verb, kwik.json_encode(result.data))
end

-- ---------------------------------------------------------------------------
-- exit codes
-- ---------------------------------------------------------------------------

function M.test_a_miss_is_exit_3()
  E.reset()
  -- `asset show` reports a book it cannot find (SPEC.md §23.2), the fixture's
  -- own miss: the book has no assets/ directory
  lunatest.assert_equal(3,
    (E.cli{ "editor", "asset", "show", "--book", "Nope", "--project", E.root }))
end

function M.test_an_unknown_noun_is_exit_1()
  E.reset()
  lunatest.assert_equal(1, (E.cli{ "editor", "widget", "--project", E.root }))
  lunatest.assert_equal(1, (E.cli{ "editor", "layer", "explode", "--project", E.root }))
end

function M.test_an_unknown_option_is_exit_1()
  E.reset()
  lunatest.assert_equal(1,
    (E.cli{ "editor", "layer", "get", "hero", "--widht", "200", "--project", E.root }))
end

function M.test_a_directory_that_is_not_a_project_is_exit_9()
  local root = E.path("cli-no-project")
  kwik.fs.rm_rf(root)
  kwik.fs.mkdir(root)

  lunatest.assert_equal(9, (E.cli{ "editor", "state", "--project", root }))

  kwik.fs.rm_rf(root)
end

function M.test_continue_without_headless_is_exit_1()
  E.reset()
  lunatest.assert_equal(1, (E.cli{ "editor", "state", "--continue", "--project", E.root }))
end

-- ---------------------------------------------------------------------------
-- --help, and the headless stream through the command
-- ---------------------------------------------------------------------------

function M.test_help_prints_the_usage_and_exits_0()
  local code, out = E.cli{ "editor", "--help" }
  lunatest.assert_equal(0, code)
  lunatest.assert_true(out:find("usage: kwik editor", 1, true) ~= nil, "the usage line")
  lunatest.assert_true(out:find("--headless", 1, true) ~= nil, "the headless flag")
end

function M.test_headless_reads_a_jsonl_stream_and_answers_it()
  E.reset()

  local lines = {
    '{"id":1,"cmd":"state"}',
    '{"id":2,"cmd":"layer.get","book":"' .. E.BOOK .. '","layer":"hero"}',
    '{"id":3,"cmd":"quit"}',
  }
  local real_read = io.read
  local cursor = 0
  io.read = function()
    cursor = cursor + 1
    return lines[cursor]
  end
  local ok, code, out = pcall(E.cli, { "editor", "--headless", "--project", E.root })
  io.read = real_read
  if not ok then
    error(code, 0)
  end

  lunatest.assert_equal(0, code)
  local answered = {}
  for line in out:gmatch("[^\n]+") do
    answered[#answered + 1] = kwik.json_decode(line)
  end
  lunatest.assert_equal(3, #answered)
  for i = 1, 3 do
    lunatest.assert_equal(i, answered[i].id)
    lunatest.assert_equal(true, answered[i].ok)
  end
  lunatest.assert_equal("state", answered[1].cmd)
  lunatest.assert_equal("layer.get", answered[2].cmd)
  lunatest.assert_equal("quit", answered[3].cmd)
end

return M
