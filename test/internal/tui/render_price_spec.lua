--- render_price_spec.lua
-- The wizard's render price — `N pages x 2 credits`, decided from what is on disk.
--
-- Two separate ways this said the wrong number, and both are pinned here because a
-- price that is wrong in the wizard is a price the paid path never reaches:
--
--   1. the scenes step memoised `{}` before anything was written, and the render step
--      trusted a non-nil table as "already scanned", so the price was 0 forever;
--   2. the page list counted the template's demo scenes (landscape, portrait, shape),
--      so a three-page book was priced as "2 of 6 pages".

local S = require("tui_support")

local M = {}

S.suite(M)

-- The suite owns tui.root; leaving it set would point every later tui spec at a
-- directory that is about to be deleted.
function M.suite_teardown() require("lib.tui").root = nil end

local tui = require("lib.tui")

-- A throwaway project. `M.root` is the reducer's project seam: the specs cannot chdir,
-- and nothing here may touch the repository it runs in.
local root = nil

local function make_project(project_name, index_pages)
  root = (kwik.env("TMPDIR") or "/tmp") .. "/kwik-lunatest-render-price"
  kwik.exec("rm -rf '" .. root .. "'")
  kwik.fs.mkdir(root .. "/.kwik")
  kwik.fs.mkdir(root .. "/Solar2D/App/" .. project_name)
  kwik.fs.write(root .. "/.kwik/project.json",
    '{"manifestVersion":1,"project":"' .. project_name .. '"}\n')
  local lines = { "local scenes = {" }
  for _, name in ipairs(index_pages) do lines[#lines + 1] = '  "' .. name .. '",' end
  lines[#lines + 1] = "}"
  lines[#lines + 1] = "return scenes"
  kwik.fs.write(root .. "/Solar2D/App/" .. project_name .. "/index.lua",
    table.concat(lines, "\n") .. "\n")
  tui.root = root
end

local function write_scene(book, page)
  local dir = root .. "/.kwik/scenes/" .. book
  kwik.fs.mkdir(dir)
  kwik.fs.write(dir .. "/" .. page .. ".json", kwik.json_encode({
    book = book, page = page, kind = "flat",
    scene = { tags = { "t1" }, action = "@t1 stands" },
  }))
end

local function body_text(frame)
  local out = {}
  for _, item in ipairs(frame.body or {}) do out[#out + 1] = item.text or "" end
  return table.concat(out, "\n")
end

local function frame_titled(result, needle)
  for _, frame in ipairs(result.frames) do
    if frame.title and frame.title:find(needle, 1, true) then return frame end
  end
  return nil
end

local function stub_run_writing_scenes()
  tui.run_cmd = function(argv)
    -- `kwik book set <book> <page> --tags … --action …` is what the scenes step runs;
    -- a stub that only returns 0 would leave the disk empty and make this spec lie.
    if argv[1] == "book" and argv[2] == "set" then write_scene(argv[3], argv[4]) end
    return 0
  end
end

local ADVANCE = "enter,enter,enter,enter,enter"

function M.test_the_render_step_prices_what_the_scenes_step_just_wrote()
  make_project("MyBook", { "landscape", "portrait", "shape", "p1", "p2", "p3" })
  tui.project = function() return { project = "MyBook" } end
  tui.pages = function() return { "p1", "p2", "p3" } end
  tui.scenes = nil
  tui.balance = function() return 100 end
  stub_run_writing_scenes()
  kwik.fs.write(require("lib.cloud").config_path(), kwik.json_encode({ key = "k", endpoint = "http://x" }))

  -- p1 and p2 are authored; p3 is left blank on purpose (an empty field writes nothing)
  local keys = ADVANCE .. ",e,enter,@,e,enter,e,enter,@,e,enter,enter,enter"
  local out = S.capture({ "tui", "--headless", "--keys", keys, "--json" })
  local result = kwik.json_decode(out)
  local frame = frame_titled(result, "Render")
  lunatest.assert_true(frame ~= nil, "the walk never reached the render step")
  local text = body_text(frame)
  lunatest.assert_true(text:find("2 of 3 pages have a scene file", 1, true) ~= nil, text)
  lunatest.assert_true(text:find("2 pages x 2 credits = 4 credits", 1, true) ~= nil, text)
  lunatest.assert_true(frame.subtitle:find("4 credits", 1, true) ~= nil, frame.subtitle)
end

function M.test_the_template_demo_scenes_are_not_pages()
  -- The render step reached mid-wizard (--screen render) has no pages step behind it, so
  -- the list comes from the project — and a template project's index.lua names three demo
  -- scenes. Counting them prices a 3-page book as "2 of 6 pages".
  make_project("book", { "landscape", "portrait", "shape", "p1", "p2", "p3" })
  write_scene("book", "p1")
  write_scene("book", "p2")
  tui.project = function() return { project = "book" } end
  -- what `scaffold.list_pages` returns for a freshly created project
  tui.pages = function() return { "landscape", "portrait", "shape", "p1", "p2", "p3" } end
  tui.scenes = nil
  tui.balance = function() return 100 end

  local state = tui.init({ screen = "render" })
  state.book = "book"
  tui.enter(state)
  local frame = tui.frame(state)
  local text = body_text(frame)
  lunatest.assert_true(text:find("2 of 3 pages have a scene file", 1, true) ~= nil, text)
  lunatest.assert_true(text:find("2 pages x 2 credits = 4 credits", 1, true) ~= nil, text)
end

function M.test_a_scene_written_after_the_scan_is_seen_by_the_next_screen()
  -- the memoisation bug in one line: scan, then write, then ask again
  make_project("book", { "p1" })
  tui.project = function() return { project = "book" } end
  tui.pages = function() return { "p1" } end
  tui.scenes = nil
  tui.balance = function() return 100 end

  local state = { index = 7, book = "book", render_signed_in = true }
  tui.enter(state)                                       -- scans: nothing on disk
  lunatest.assert_equal(0, (function()
    local n = 0
    for _ in pairs(state.scene_files) do n = n + 1 end
    return n
  end)())

  write_scene("book", "p1")
  tui.enter(state)                                       -- must rescan, not trust the table
  lunatest.assert_equal(root .. "/.kwik/scenes/book/p1.json", state.scene_files.p1)
end

return M
