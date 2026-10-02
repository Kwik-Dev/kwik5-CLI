--- equality_spec.lua
-- The "one writer" test (docs/EDITOR-TESTING.md §3.5): the controller's `data`
-- is the document the real CLI prints for `kwik <noun> <verb> --json`, on the
-- same project. Both go through the same `*_ops` core, so a difference here is
-- a controller bug, not a test to adjust.
--
-- The `edit` half runs the operation twice — once through the controller, once
-- through the verb — on two copies of the fixture, and compares both the
-- document and the resulting file tree.

local E = require("editor_support")

local M = {}

E.suite(M)

-- same_document(cmd, argv[, code]) -> the controller result, asserting both
-- agree. `code` is the verb's own exit code: the CLI owns the verdict (0, or 3
-- for a check that found something) while `data` is the report. Both sides are
-- reads, so the tree must be untouched as well (docs/EDITOR-TESTING §3.5).
local function same_document(cmd, argv, code)
  E.reset()
  local before = E.serialize()
  local result = E.dispatch(cmd)
  lunatest.assert_equal(E.cli_json(argv, code), kwik.json_encode(result.data), result.cmd)
  lunatest.assert_equal(false, result.changed)
  local same, why = E.same_tree(before, E.serialize())
  lunatest.assert_equal(true, same, "the tree moved: " .. why)
  return result
end

-- ---------------------------------------------------------------------------
-- inspect
-- ---------------------------------------------------------------------------

function M.test_layer_list_equals_the_verb()
  same_document({ noun = "layer", verb = "list" },
    { "layer", "list", "--book", E.BOOK, "--project", E.root, "--json" })
end

function M.test_layer_get_equals_the_verb()
  same_document({ noun = "layer", verb = "get", target = { layer = "hero" } },
    { "layer", "get", "hero", "--book", E.BOOK, "--project", E.root, "--json" })
end

function M.test_layer_get_summary_equals_the_verb()
  same_document(
    { noun = "layer", verb = "get", target = { layer = "hero", class = "video" }, flags = { summary = true } },
    { "layer", "get", "hero", "--class", "video", "--summary", "--book", E.BOOK, "--project", E.root, "--json" })
end

-- `class get` has no verb of its own; it must be exactly the layer verb narrowed
-- to the class and asked for the summary.
function M.test_class_get_equals_the_layer_verb()
  same_document(
    { noun = "class", verb = "get", target = { layer = "hero", class = "video" } },
    { "layer", "get", "hero", "--class", "video", "--summary", "--book", E.BOOK, "--project", E.root, "--json" })
end

function M.test_command_list_equals_the_verb()
  same_document({ noun = "command", verb = "list" },
    { "command", "list", "--book", E.BOOK, "--project", E.root, "--json" })
end

function M.test_asset_show_equals_the_verb()
  same_document({ noun = "asset", verb = "show", target = { book = E.BOOK } },
    { "asset", "show", "--book", E.BOOK, "--project", E.root, "--json" })
end

function M.test_asset_list_equals_the_verb()
  same_document({ noun = "asset", verb = "list", target = { book = E.BOOK } },
    { "asset", "list", "--book", E.BOOK, "--project", E.root, "--json" })
end

function M.test_asset_check_equals_the_verb()
  -- `check` exits 3 when it finds something; the report is the same document
  same_document({ noun = "asset", verb = "check", target = { book = E.BOOK } },
    { "asset", "check", "--book", E.BOOK, "--project", E.root, "--json" }, 3)
end

function M.test_page_list_equals_the_verb()
  same_document({ noun = "page", verb = "list", target = { book = E.BOOK } },
    { "page", "list", "--book", E.BOOK, "--project", E.root, "--json" })
end

function M.test_book_list_equals_the_verb()
  same_document({ noun = "book", verb = "list" },
    { "book", "list", "--project", E.root, "--json" })
end

-- `state` reuses the book-list reader, so its `books` is that document
function M.test_state_reuses_the_book_list_reader()
  E.reset()
  local result = E.dispatch{ noun = "state" }
  lunatest.assert_equal(E.cli_json{ "book", "list", "--project", E.root, "--json" },
    kwik.json_encode(result.data.books))
end

-- ---------------------------------------------------------------------------
-- edit: the same operation twice, on two copies of the fixture
-- ---------------------------------------------------------------------------

function M.test_layer_set_through_the_controller_equals_the_verb()
  local left = E.reset()
  local right = E.build("cli-copy")

  local result = E.dispatch({
    noun = "layer", verb = "set",
    target = { layer = "hero", page = "page1" },
    args = { width = 200 },
  }, left)

  -- `--json` last: the CLI's argument parser reads a bare flag's following
  -- non-dash argument as its value, so a `key=value` positional must precede it
  local document = E.cli_json{ "layer", "set", "hero", "--book", E.BOOK,
    "--pages", "page1", "--project", right, "width=200", "--json" }

  lunatest.assert_equal(true, result.changed)
  lunatest.assert_equal(E.rebase(document, right, left), kwik.json_encode(result.data))

  -- the tree too: the write is the same write
  local same, why = E.same_tree(E.serialize(left), E.serialize(right))
  lunatest.assert_equal(true, same, why)
end

function M.test_command_remove_through_the_controller_equals_the_verb()
  local left = E.reset()
  local right = E.build("cli-copy")

  local result = E.dispatch({
    noun = "command", verb = "remove",
    target = { command = "onTap", page = "page1" },
  }, left)

  local document = E.cli_json{ "command", "remove", "onTap", "--book", E.BOOK,
    "--pages", "page1", "--project", right, "--json" }

  lunatest.assert_equal(true, result.changed)
  lunatest.assert_equal(E.rebase(document, right, left), kwik.json_encode(result.data))

  local same, why = E.same_tree(E.serialize(left), E.serialize(right))
  lunatest.assert_equal(true, same, why)
end

return M
