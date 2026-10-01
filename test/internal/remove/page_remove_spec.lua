--- page_remove_spec.lua
-- `kwik page remove` — the delete half of page CRUD (SPEC.md §20.3).

local S = require("remove_support")
local M = {}

S.suite(M)

local function page_dir(page)
  return S.book_dir(S.BOOK) .. "/components/" .. page
end

function M.test_removes_the_page_files_and_the_index_entry()
  S.reset()
  lunatest.assert_equal(0, S.run({ "page", "remove", S.PAGE2, "--book", S.BOOK, "--project", S.root }))

  lunatest.assert_false(S.exists(S.scene_path(S.BOOK, S.PAGE2)))
  lunatest.assert_false(S.exists(page_dir(S.PAGE2)))
  lunatest.assert_false(S.exists(S.book_dir(S.BOOK) .. "/commands/" .. S.PAGE2))
  lunatest.assert_false(S.exists(S.book_dir(S.BOOK) .. "/models/" .. S.PAGE2))
  lunatest.assert_false(S.exists(S.book_dir(S.BOOK) .. "/assets/images/" .. S.PAGE2))

  local index = S.read(S.index_path(S.BOOK))
  lunatest.assert_true(index:find(S.PAGE2, 1, true) == nil, "page2 is still named in index.lua")
  lunatest.assert_true(index:find('"' .. S.PAGE .. '"', 1, true) ~= nil, "page1 left index.lua too")

  -- the other page, and the other book, are untouched
  lunatest.assert_true(S.exists(S.scene_path(S.BOOK, S.PAGE)))
  lunatest.assert_true(S.exists(page_dir(S.PAGE) .. "/layers/bg.lua"))
  lunatest.assert_true(S.exists(S.index_path(S.OTHER)))
end

function M.test_removes_several_pages_at_once()
  S.reset()
  lunatest.assert_equal(0, S.run({
    "page", "remove", S.PAGE, S.PAGE2, "--book", S.BOOK, "--project", S.root,
  }))

  lunatest.assert_false(S.exists(S.scene_path(S.BOOK, S.PAGE)))
  lunatest.assert_false(S.exists(S.scene_path(S.BOOK, S.PAGE2)))
  local index = S.read(S.index_path(S.BOOK))
  lunatest.assert_true(index:find(S.PAGE, 1, true) == nil)
  lunatest.assert_true(index:find(S.PAGE2, 1, true) == nil)
end

function M.test_a_missing_page_is_exit_3_and_deletes_nothing()
  S.reset()
  lunatest.assert_equal(3, S.run({ "page", "remove", "nope", "--book", S.BOOK, "--project", S.root }))
  lunatest.assert_true(S.exists(S.scene_path(S.BOOK, S.PAGE2)))
  lunatest.assert_true(S.exists(page_dir(S.PAGE2)))
end

-- all-or-nothing, both ways: a page named in index.lua but with no files, and a
-- page with files but no index entry, are each handled consistently.
function M.test_an_index_only_page_leaves_with_its_entry()
  S.reset()
  local index = S.read(S.index_path(S.BOOK))
    :gsub('"' .. S.PAGE2 .. '",', '"' .. S.PAGE2 .. '",\n  "ghost",')
  S.write(S.index_path(S.BOOK), index)

  lunatest.assert_equal(0, S.run({ "page", "remove", "ghost", "--book", S.BOOK, "--project", S.root }))
  lunatest.assert_true(S.read(S.index_path(S.BOOK)):find("ghost", 1, true) == nil)
  -- the real pages are untouched
  lunatest.assert_true(S.exists(S.scene_path(S.BOOK, S.PAGE2)))
  lunatest.assert_true(S.exists(page_dir(S.PAGE2)))
end

function M.test_a_disk_only_page_is_deleted_without_touching_the_index()
  S.reset()
  S.write(S.scene_path(S.BOOK, "page3"), S.scene_text())
  S.write(page_dir("page3") .. "/layers/bg.lua", "local M = {}\nreturn M\n")
  local before = S.read(S.index_path(S.BOOK))

  lunatest.assert_equal(0, S.run({ "page", "remove", "page3", "--book", S.BOOK, "--project", S.root }))
  lunatest.assert_false(S.exists(S.scene_path(S.BOOK, "page3")))
  lunatest.assert_false(S.exists(page_dir("page3")))
  lunatest.assert_equal(before, S.read(S.index_path(S.BOOK)))
end

function M.test_an_unreadable_index_is_exit_3_and_all_or_nothing()
  S.reset()
  S.write(S.index_path(S.BOOK), "this is not a scenes list\n")

  lunatest.assert_equal(3, S.run({ "page", "remove", S.PAGE2, "--book", S.BOOK, "--project", S.root }))
  lunatest.assert_true(S.exists(S.scene_path(S.BOOK, S.PAGE2)))
  lunatest.assert_true(S.exists(page_dir(S.PAGE2)))
end

function M.test_dry_run_reports_the_plan_and_writes_nothing()
  S.reset()
  local code, obj = S.json({
    "page", "remove", S.PAGE2, "--book", S.BOOK, "--project", S.root, "--dry-run",
  })

  lunatest.assert_equal(0, code)
  lunatest.assert_equal(true, obj.dry_run)
  lunatest.assert_equal(S.PAGE2, obj.pages[1].page)
  lunatest.assert_true(#obj.pages[1].paths > 0, "the plan lists no files")
  lunatest.assert_equal(S.PAGE2, obj.index.removed[1])

  -- nothing changed on disk
  lunatest.assert_true(S.exists(S.scene_path(S.BOOK, S.PAGE2)))
  lunatest.assert_true(S.read(S.index_path(S.BOOK)):find(S.PAGE2, 1, true) ~= nil)
end

function M.test_rm_is_an_alias_for_remove()
  S.reset()
  lunatest.assert_equal(0, S.run({ "page", "rm", S.PAGE2, "--book", S.BOOK, "--project", S.root }))
  lunatest.assert_false(S.exists(S.scene_path(S.BOOK, S.PAGE2)))
end

return M
