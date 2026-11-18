--- resume_wiring_spec.lua
-- `kwik tui` picks a half-built book back up (docs/TUI-PLAN.md §4.2, step 4.8).
--
-- The seam (`lib.tui.save` / `lib.tui.load`) was written and pinned first on purpose; this
-- is the wiring, and what it must not do: resume a file that is corrupt, that is about a
-- different book, or that points at a step this build no longer has. It also must never
-- make the wizard fail to start.

local S = require("tui_support")

local M = {}

S.suite(M)

function M.suite_teardown() require("lib.tui").root = nil end

local tui = require("lib.tui")

local root = nil

local function make_project(book)
  root = (kwik.env("TMPDIR") or "/tmp") .. "/kwik-lunatest-resume-wiring"
  kwik.exec("rm -rf '" .. root .. "'")
  kwik.fs.mkdir(root .. "/.kwik")
  kwik.fs.mkdir(root .. "/Solar2D/App/" .. book)
  kwik.fs.write(root .. "/.kwik/project.json",
    '{"manifestVersion":1,"project":"MyBook"}\n')
  kwik.fs.write(root .. "/Solar2D/main.lua",
    'local env = require("env")\nenv.book = "' .. book .. '"\n')
  kwik.fs.write(root .. "/Solar2D/App/" .. book .. "/index.lua",
    'local scenes = {\n  "p1",\n  "p2",\n}\nreturn scenes\n')
  kwik.fs.write(root .. "/.kwik/tui.json", "")
  kwik.exec("rm -f '" .. root .. "/.kwik/tui.json'")
  tui.root = root
  tui.probe = function() return { { name = "git", ok = true } } end
  tui.project = function() return { project = "MyBook" } end
  -- the walk runs page add and the scenes write; a spec must not run them for real
  tui.run_cmd = function() return 0 end
end

local function notice_of(frame)
  for _, item in ipairs(frame.body or {}) do
    if item.style == "ok" and tostring(item.text):find("resumed", 1, true) then return item.text end
  end
  return nil
end

function M.test_a_wizard_that_reaches_step_six_opens_at_step_six()
  make_project("book")
  local state = tui.init({})
  lunatest.assert_equal(1, state.index, "a clean project starts at step 1")
  lunatest.assert_equal(nil, state.notice)

  -- walk to the scenes step (6) and quit, as the acceptance does
  for _, key in ipairs({ "enter", "enter", "s", "enter", "enter" }) do
    local reduced = tui.reduce(state, { type = "key", key = key })
    state = reduced
  end
  lunatest.assert_equal(6, state.index)
  lunatest.assert_true(kwik.fs.exists(root .. "/.kwik/tui.json"), "the position must be on disk")

  local again = tui.init({})
  lunatest.assert_equal(6, again.index, "the next run must open where the last one stopped")
  local notice = notice_of(tui.frame(again))
  lunatest.assert_true(notice ~= nil, "a resume must say so on screen")
  lunatest.assert_true(notice:find("Step 6 of 8", 1, true) ~= nil, notice)
end

function M.test_a_missing_file_is_a_clean_start()
  make_project("book")
  local state = tui.init({})
  lunatest.assert_equal(1, state.index)
  lunatest.assert_equal(nil, notice_of(tui.frame(state)))
end

function M.test_a_corrupt_file_is_a_clean_start_not_an_error()
  make_project("book")
  kwik.fs.write(root .. "/.kwik/tui.json", "{ this is not json")
  local ok, state = pcall(tui.init, {})
  lunatest.assert_true(ok, "a corrupt resume file must not stop the wizard")
  lunatest.assert_equal(1, state.index)
  lunatest.assert_equal(nil, notice_of(tui.frame(state)))
end

function M.test_a_file_about_another_book_is_stale_and_ignored()
  -- saved by a project whose book was `other`, now the pages live in `book`
  make_project("book")
  tui.save({ index = 6, book = "other", pages = { "p1" } }, root .. "/.kwik/tui.json")
  local state = tui.init({})
  lunatest.assert_equal(1, state.index, "a position for a book this project does not have is stale")
end

function M.test_an_index_the_step_list_has_outgrown_is_ignored()
  make_project("book")
  tui.save({ index = 99, book = "book" }, root .. "/.kwik/tui.json")
  lunatest.assert_equal(1, tui.init({}).index)
end

function M.test_the_resumed_file_holds_no_key()
  make_project("book")
  local state = tui.init({})
  for _, key in ipairs({ "enter", "enter", "s", "enter" }) do
    state = tui.reduce(state, { type = "key", key = key })
  end
  local text = kwik.fs.read(root .. "/.kwik/tui.json"):lower()
  lunatest.assert_true(text:find('"key"', 1, true) == nil, text)
  lunatest.assert_true(text:find("polar", 1, true) == nil, text)
end

return M
