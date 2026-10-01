--- book_remove_spec.lua
-- `kwik book remove` — conservative, like the editor's `delete_book` (SPEC.md
-- §20.3, §21.5): no `--force` deletes nothing and only re-points main.lua.

local S = require("remove_support")
local M = {}

S.suite(M)

function M.test_without_force_detaches_and_deletes_nothing()
  S.reset()
  lunatest.assert_equal(0, S.run({ "book", "remove", S.BOOK, "--project", S.root }))

  -- nothing deleted
  lunatest.assert_true(S.exists(S.book_dir(S.BOOK)))
  lunatest.assert_true(S.exists(S.scene_path(S.BOOK, S.PAGE)))
  lunatest.assert_true(S.exists(S.book_dir(S.BOOK) .. "/components/" .. S.PAGE .. "/layers/bg.lua"))

  -- main.lua re-pointed at the other book's first page
  local main = S.read(S.main_path())
  lunatest.assert_true(main:find('env.book = "' .. S.OTHER .. '"', 1, true) ~= nil, "main.lua still selects " .. S.BOOK)
  lunatest.assert_true(main:find('env.page = "' .. S.OTHER_PAGE .. '"', 1, true) ~= nil)
end

function M.test_without_force_on_the_only_book_selects_no_book()
  S.reset()
  S.rm(S.book_dir(S.OTHER))

  lunatest.assert_equal(0, S.run({ "book", "remove", S.BOOK, "--project", S.root }))
  lunatest.assert_true(S.exists(S.book_dir(S.BOOK)))

  local main = S.read(S.main_path())
  lunatest.assert_true(main:find('env.book = ""', 1, true) ~= nil, "the no-book state was not written")
  lunatest.assert_true(main:find('env.page = ""', 1, true) ~= nil)
end

function M.test_force_deletes_the_book_directory()
  S.reset()
  lunatest.assert_equal(0, S.run({ "book", "remove", S.BOOK, "--force", "--project", S.root }))

  lunatest.assert_false(S.exists(S.book_dir(S.BOOK)))
  lunatest.assert_true(S.exists(S.book_dir(S.OTHER)), "the other book was deleted too")
  lunatest.assert_true(S.read(S.main_path()):find('env.book = "' .. S.OTHER .. '"', 1, true) ~= nil)
end

function M.test_force_refuses_when_it_is_the_only_book()
  S.reset()
  S.rm(S.book_dir(S.OTHER))

  lunatest.assert_equal(3, S.run({ "book", "remove", S.BOOK, "--force", "--project", S.root }))
  lunatest.assert_true(S.exists(S.book_dir(S.BOOK)))
end

function M.test_a_missing_book_is_exit_3()
  S.reset()
  lunatest.assert_equal(3, S.run({ "book", "remove", "nope", "--project", S.root }))
  -- and the real books are untouched
  lunatest.assert_true(S.exists(S.book_dir(S.BOOK)))
end

function M.test_dry_run_deletes_nothing_and_reports_the_repoint()
  S.reset()
  local code, obj = S.json({ "book", "remove", S.BOOK, "--force", "--project", S.root, "--dry-run" })

  lunatest.assert_equal(0, code)
  lunatest.assert_equal(true, obj.dry_run)
  lunatest.assert_equal(true, obj.deleted)
  lunatest.assert_equal(S.OTHER, obj.repointed_book)
  lunatest.assert_equal(S.OTHER_PAGE, obj.repointed_page)

  lunatest.assert_true(S.exists(S.book_dir(S.BOOK)))
  lunatest.assert_true(S.read(S.main_path()):find('env.book = "' .. S.BOOK .. '"', 1, true) ~= nil,
    "dry-run edited main.lua")
end

function M.test_rm_is_an_alias_for_remove()
  S.reset()
  lunatest.assert_equal(0, S.run({ "book", "rm", S.BOOK, "--project", S.root }))
  lunatest.assert_true(S.exists(S.book_dir(S.BOOK)))
end

return M
