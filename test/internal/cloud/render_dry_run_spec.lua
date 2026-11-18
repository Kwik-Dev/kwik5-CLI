--- render_dry_run_spec.lua
-- `kwik cloud render --dry-run` — the refusal and the price, without a network call.
--
-- The flag used to print the request body it would have sent and exit 0, so a render
-- that could never work (a book that does not exist) still looked like a success, and
-- the price could only be learned by spending. These pin the three refusals, the exit
-- code, the price it quotes, and that nothing is sent when it refuses.

local S = require("cloud_support")
local cloud = require("lib.cloud")

local M = {}

S.suite(M)

-- A throwaway project with one book, two pages, and a scene on p1 only. Written by
-- hand: `list_pages` reads index.lua and the components/ directory, and a spec must
-- not download a template.
local root = nil

local function make_project()
  root = (kwik.env("TMPDIR") or "/tmp") .. "/kwik-lunatest-dryrun"
  kwik.exec("rm -rf '" .. root .. "'")
  kwik.fs.mkdir(root .. "/.kwik/scenes/book")
  kwik.fs.mkdir(root .. "/Solar2D/App/book")
  kwik.fs.write(root .. "/.kwik/project.json", '{"manifestVersion":1,"project":"MyBook"}\n')
  kwik.fs.write(root .. "/Solar2D/main.lua",
    'local env = require("env")\nenv.book = "book"\nenv.page = "p1"\n')
  kwik.fs.write(root .. "/Solar2D/App/book/index.lua", 'local scenes = {\n  "p1",\n  "p2",\n}\nreturn scenes\n')
  kwik.fs.write(root .. "/.kwik/scenes/book/p1.json",
    '{"book":"book","page":"p1","kind":"flat","scene":{"tags":["t1"],"action":"@t1 stands"}}\n')
end

function M.test_a_real_page_with_a_scene_quotes_the_price_and_exits_zero()
  make_project()
  S.reset()
  local out, code = S.capture({
    "cloud", "render", "--book", "book", "--page", "p1", "--dry-run", "--project", root,
  })
  lunatest.assert_equal(0, code)
  local payload = kwik.json_decode(out)
  lunatest.assert_equal(2, payload.credits_estimated)
  lunatest.assert_equal("cast_render", payload.tool)
  lunatest.assert_equal(1, payload.units)
  lunatest.assert_equal(0, #S.calls, "a dry run must not reach the network")
end

function M.test_an_unknown_book_is_refused_with_no_request()
  make_project()
  S.reset()
  local _, code = S.capture({
    "cloud", "render", "--book", "nope", "--page", "p1", "--dry-run", "--project", root,
  })
  lunatest.assert_equal(3, code)
  lunatest.assert_equal(0, #S.calls, "a refused dry run must not reach the network")
end

function M.test_an_unknown_page_is_refused()
  make_project()
  S.reset()
  local _, code = S.capture({
    "cloud", "render", "--book", "book", "--page", "p9", "--dry-run", "--project", root,
  })
  lunatest.assert_equal(3, code)
  lunatest.assert_equal(0, #S.calls)
end

function M.test_a_page_without_a_scene_is_refused()
  -- p2 exists but no one has written its scene; this is the render that dies
  -- server-side, and the dry run is where it should die instead.
  make_project()
  S.reset()
  local _, code = S.capture({
    "cloud", "render", "--book", "book", "--page", "p2", "--dry-run", "--project", root,
  })
  lunatest.assert_equal(3, code)
  lunatest.assert_equal(0, #S.calls)
end

function M.test_a_readable_scene_file_satisfies_the_scene_precondition()
  make_project()
  S.reset()
  local scene = root .. "/.kwik/scenes/book/p1.json"
  local out, code = S.capture({
    "cloud", "render", "--book", "book", "--page", "p2", "--scene", scene,
    "--dry-run", "--project", root,
  })
  lunatest.assert_equal(0, code)
  lunatest.assert_equal(2, kwik.json_decode(out).credits_estimated)
end

function M.test_outside_a_project_nothing_can_be_rendered()
  -- the repo root is not a kwik project; the refusal must still be one line and
  -- still cost no request
  S.reset()
  local _, code = S.capture({ "cloud", "render", "--book", "book", "--page", "p1", "--dry-run" })
  lunatest.assert_equal(3, code)
  lunatest.assert_equal(0, #S.calls)
end

function M.test_the_price_table_is_the_one_the_wizard_uses()
  -- D13, offline: a page is 2 credits and the wizard must not hold a second copy
  lunatest.assert_equal(2, cloud.price("cast_render", 1))
  lunatest.assert_equal(6, cloud.price("cast_render", 3))
  lunatest.assert_equal(nil, cloud.price("no_such_tool", 1))
end

return M
