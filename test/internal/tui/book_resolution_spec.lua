--- book_resolution_spec.lua
-- The wizard writes its scenes into the book its pages are actually in.
--
-- `kwik new MyBook` records the *project* name ("MyBook") in .kwik/project.json while
-- `kwik page add` creates the pages in the book called `book`. The wizard used
-- manifest.project as the book, so it ran `kwik book set MyBook p1`, which is refused
-- (`MyBook has no page "p1"`) — and a project made by the wizard's own first step could
-- not author a single scene (#9).

local S = require("tui_support")

local M = {}

S.suite(M)

-- The suite owns tui.root; leaving it set would point every later tui spec at a
-- directory that is about to be deleted.
function M.suite_teardown() require("lib.tui").root = nil end

local tui = require("lib.tui")

local root = nil

-- A project shaped exactly like `kwik new MyBook`: the manifest says MyBook, the pages
-- live in Solar2D/App/book/index.lua.
local function make_project()
  root = (kwik.env("TMPDIR") or "/tmp") .. "/kwik-lunatest-book-resolution"
  kwik.exec("rm -rf '" .. root .. "'")
  kwik.fs.mkdir(root .. "/.kwik")
  kwik.fs.mkdir(root .. "/Solar2D/App/book")
  kwik.fs.write(root .. "/.kwik/project.json", '{"manifestVersion":1,"project":"MyBook"}\n')
  kwik.fs.write(root .. "/Solar2D/main.lua",
    'local env = require("env")\nenv.book = "book"\nenv.page = "p1"\n')
  kwik.fs.write(root .. "/Solar2D/App/book/index.lua",
    'local scenes = {\n  "p1",\n  "p2",\n}\nreturn scenes\n')
  tui.root = root
  tui.project = function() return { project = "MyBook" } end
  tui.probe = function() return { { name = "git", ok = true } } end
  tui.balance = function() return 100 end
end

local function body_text(frame)
  local out = {}
  for _, item in ipairs(frame.body or {}) do out[#out + 1] = item.text or "" end
  return table.concat(out, "\n")
end

function M.test_the_project_step_resolves_the_book_the_pages_are_in()
  make_project()
  local state = tui.init({ screen = "project" })
  lunatest.assert_equal("book", state.book)
end

function M.test_the_scenes_step_writes_into_that_book()
  make_project()
  local calls = {}
  tui.run_cmd = function(argv)
    calls[#calls + 1] = argv
    return 0
  end

  local state = tui.init({ screen = "scenes" })
  -- p1 and p2 need a tags and an action each; entering a character then enter fills one
  for _ = 1, 4 do
    state = tui.reduce(state, { type = "key", key = "e" })
    state = tui.reduce(state, { type = "key", key = "enter" })
  end

  local set
  for _, argv in ipairs(calls) do
    if argv[1] == "book" and argv[2] == "set" then set = set or argv end
  end
  lunatest.assert_true(set ~= nil, "no scene was written")
  lunatest.assert_equal("book", set[3], "the wizard asked for a book that has the page")
  lunatest.assert_equal("p1", set[4])
  lunatest.assert_true(body_text(tui.frame(state)):find("has no page", 1, true) == nil)
end

function M.test_starting_mid_wizard_still_finds_the_book()
  -- --screen render runs without the project step behind it, so the book has to be
  -- resolved from the project rather than from whatever the previous screen left
  make_project()
  tui.pages = nil
  local state = tui.init({ screen = "render" })
  tui.enter(state)
  lunatest.assert_equal("book", state.book)
  lunatest.assert_true(body_text(tui.frame(state)):find("0 of 2 pages", 1, true) ~= nil,
    "the pages of book must be counted, not none: " .. body_text(tui.frame(state)))
end

return M
