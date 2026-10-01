--- book_rename_spec.lua
-- `kwik book rename` — App/<book> plus the one reference that names it, `env.book`
-- (SPEC.md §21.4).

local S = require("rename_support")
local M = {}

S.suite(M)

function M.test_moves_the_book_directory_and_repoints_env_book()
  S.reset()
  lunatest.assert_equal(0, S.run({ "book", "rename", S.BOOK, "bookB", "--project", S.root }))

  lunatest.assert_false(S.exists(S.book_dir(S.BOOK)))
  lunatest.assert_true(S.is_file(S.book_dir("bookB") .. "/index.lua"))
  -- the pages travel with the book
  lunatest.assert_true(S.is_file(S.book_dir("bookB") .. "/page1.lua"))
  lunatest.assert_true(S.is_file(S.book_dir("bookB") .. "/components/page1/layers/hat.lua"))
  lunatest.assert_true(S.is_file(S.book_dir("bookB") .. "/components/page2/layers/Layer_1_properties.lua"))
  lunatest.assert_true(S.is_file(S.book_dir("bookB") .. "/assets/images/page1/hat.png"))

  local main = S.read(S.main_path())
  lunatest.assert_true(main:find('env.book = "bookB"', 1, true) ~= nil, "env.book was not repointed")
  lunatest.assert_true(main:find('env.page = "' .. S.PAGE .. '"', 1, true) ~= nil, "env.page changed too")
  lunatest.assert_equal(0, #S.bak_files())
end

function M.test_a_book_main_lua_does_not_select_is_left_alone()
  S.reset()
  S.write(S.main_path(),
    'local env = require("env")\nenv.book = "otherBook"\nenv.page = "' .. S.PAGE .. '"\n')

  local code, out = S.capture({ "book", "rename", S.BOOK, "bookB", "--project", S.root })
  lunatest.assert_equal(0, code)
  lunatest.assert_true(out:find("does not select " .. S.BOOK, 1, true) ~= nil,
    "the plan should say main.lua was not touched")
  lunatest.assert_true(S.is_file(S.book_dir("bookB") .. "/index.lua"))
  lunatest.assert_true(S.read(S.main_path()):find('env.book = "otherBook"', 1, true) ~= nil)
end

function M.test_an_existing_destination_is_refused_even_with_force()
  S.reset()
  kwik.fs.mkdir(S.book_dir("bookB"))

  lunatest.assert_equal(3, S.run({ "book", "rename", S.BOOK, "bookB", "--project", S.root }))
  lunatest.assert_true(S.exists(S.book_dir(S.BOOK)), "the book was moved anyway")
  lunatest.assert_equal(3, S.run({ "book", "rename", S.BOOK, "bookB", "--project", S.root, "--force" }))
  lunatest.assert_true(S.exists(S.book_dir(S.BOOK)), "--force overwrote an existing destination (Q28)")
  lunatest.assert_true(S.read(S.main_path()):find('env.book = "' .. S.BOOK .. '"', 1, true) ~= nil)
end

function M.test_a_missing_book_is_exit_3_and_names_what_exists()
  S.reset()
  local code, out = S.capture({ "book", "rename", "nope", "other", "--project", S.root })
  lunatest.assert_equal(3, code)
  lunatest.assert_true(out == "", "a refusal prints no plan: " .. out)
  lunatest.assert_true(S.exists(S.book_dir(S.BOOK)))
end

function M.test_dry_run_reports_the_plan_and_writes_nothing()
  S.reset()
  local code, out = S.capture({ "book", "rename", S.BOOK, "bookB", "--project", S.root, "--dry-run" })

  lunatest.assert_equal(0, code)
  lunatest.assert_true(out:find("Solar2D/App/bookA -> Solar2D/App/bookB", 1, true) ~= nil,
    "the plan is missing the move")
  lunatest.assert_true(out:find("env.book", 1, true) ~= nil, "the plan is missing the env.book edit")

  lunatest.assert_true(S.exists(S.book_dir(S.BOOK)))
  lunatest.assert_false(S.exists(S.book_dir("bookB")))
  lunatest.assert_true(S.read(S.main_path()):find('env.book = "' .. S.BOOK .. '"', 1, true) ~= nil)
end

function M.test_json_reports_the_move_the_env_and_the_rule()
  S.reset()
  local code, obj = S.json({ "book", "rename", S.BOOK, "bookB", "--project", S.root, "--dry-run" })

  lunatest.assert_equal(0, code)
  lunatest.assert_equal("book", obj.kind)
  lunatest.assert_equal(S.BOOK, obj.old)
  lunatest.assert_equal("bookB", obj.new)
  lunatest.assert_equal(true, obj.dry_run)
  lunatest.assert_equal(false, obj.applied)
  lunatest.assert_equal(1, #obj.moves)
  lunatest.assert_equal(S.book_dir(S.BOOK), obj.moves[1].from)
  lunatest.assert_equal(S.book_dir("bookB"), obj.moves[1].to)
  lunatest.assert_equal(S.BOOK, obj.env.from)
  lunatest.assert_equal("bookB", obj.env.to)
end

function M.test_an_invalid_new_name_is_exit_3_with_a_reason()
  S.reset()
  for _, name in ipairs({ "a/b", "a.b", "a b", S.BOOK }) do
    local code, out = S.capture({ "book", "rename", S.BOOK, name, "--project", S.root })
    lunatest.assert_equal(3, code, "expected exit 3 for " .. name)
    lunatest.assert_true(out == "", "a name rejection is not a plan: " .. out)
  end
  lunatest.assert_true(S.exists(S.book_dir(S.BOOK)))
  lunatest.assert_true(S.read(S.main_path()):find('env.book = "' .. S.BOOK .. '"', 1, true) ~= nil)
end

function M.test_a_missing_new_name_is_exit_1()
  S.reset()
  lunatest.assert_equal(1, S.run({ "book", "rename", S.BOOK, "--project", S.root }))
  lunatest.assert_equal(1, S.run({ "book", "rename", "--project", S.root }))
end

function M.test_mv_is_an_alias_for_rename()
  S.reset()
  lunatest.assert_equal(0, S.run({ "book", "mv", S.BOOK, "bookB", "--project", S.root }))
  lunatest.assert_true(S.is_file(S.book_dir("bookB") .. "/index.lua"))
end

return M
