-- test/internal/reference/health_spec.lua
--
-- The reference fixture (`test/reference-books/`) is the golden project the
-- `asset` specs and the editor tests read. It is deliberately hand-authored, so
-- nothing else would notice it rotting: a broken scene or an unreadable
-- `model.lua` would only surface deep inside an unrelated suite.
--
-- This is the cheap, offline gate that must stay green. It compiles every Lua
-- file, re-reads every scene, and runs the CLI's own `asset check`. It needs no
-- reference checkout and no Simulator, so it runs in the default `kwik test`
-- scan.
--
-- The Simulator boot is the other half of "runs fine" and cannot run here; it is
-- a manual/opt-in check (see docs/EDITOR-TESTING.md §2.4): symlink an installed
-- plugin tree to `Solar2D/lua_modules`, `kwik run test/reference-books`, and
-- assert `ERROR` never appears in `.kwik/logs/simulator.log`. Verified
-- 2026-10-01: exit 0, no ERROR.

local cli = require("cli")

local M = {}

local ROOT = "test/reference-books"
local APP = ROOT .. "/Solar2D/App/asset"
local PAGES = {
  "audio", "video", "video_png", "particles", "sprite", "sync", "web", "image", "thumbnails",
}

-- lua_files walks a directory, collecting every `.lua` path.
local function lua_files(dir, out)
  local entries = kwik.fs.list(dir)
  if not entries then
    return
  end
  for _, e in ipairs(entries) do
    local path = dir .. "/" .. e
    if kwik.fs.is_dir(path) then
      lua_files(path, out)
    elseif e:match("%.lua$") then
      out[#out + 1] = path
    end
  end
end

-- test_the_fixture_is_a_kwik_project: the editor's offline reader needs the
-- manifest the same way every other command does.
function M.test_the_fixture_is_a_kwik_project()
  lunatest.assert_true(
    kwik.fs.is_file(ROOT .. "/.kwik/project.json"),
    ROOT .. "/.kwik/project.json is missing"
  )
  lunatest.assert_true(
    kwik.fs.is_file(ROOT .. "/Solar2D/main.lua"),
    ROOT .. "/Solar2D/main.lua is missing"
  )
end

-- test_every_lua_file_compiles: a syntax error anywhere in the fixture makes the
-- golden unreadable. loadfile only compiles; it does not run, so the missing
-- `lua_modules` (the fixture ships without the plugin tree) is irrelevant.
function M.test_every_lua_file_compiles()
  local files = {}
  lua_files(ROOT .. "/Solar2D", files)
  lunatest.assert_true(#files > 40, "expected the reference Lua tree, found " .. #files)

  local bad = {}
  for _, f in ipairs(files) do
    local chunk, err = loadfile(f)
    if not chunk then
      bad[#bad + 1] = f .. ": " .. tostring(err)
    end
  end
  lunatest.assert_equal(0, #bad, table.concat(bad, "\n"))
end

-- test_every_page_scene_compiles: the scenes are what `kwik layer`/`asset` read;
-- a broken one silently drops a page from the reports.
function M.test_every_page_scene_compiles()
  for _, page in ipairs(PAGES) do
    local path = APP .. "/" .. page .. ".lua"
    local chunk, err = loadfile(path)
    lunatest.assert_true(chunk ~= nil, page .. " scene does not compile: " .. tostring(err))
  end
end

-- test_the_pages_are_readable: the CLI's own reader lists all nine pages, and
-- the scene parser reads the book's index.
function M.test_the_pages_are_readable()
  local scaffold = require("lib.scaffold")
  local pages = scaffold.list_pages(ROOT, "asset")
  local names = {}
  for _, p in ipairs(pages) do
    names[#names + 1] = p.name
  end
  table.sort(names)
  local expected = {}
  for _, p in ipairs(PAGES) do
    expected[#expected + 1] = p
  end
  table.sort(expected)
  lunatest.assert_equal(table.concat(expected, ","), table.concat(names, ","))
end

-- test_asset_check_is_green: the fixture is `kwik asset`'s golden; `check` is its
-- own consistency report and must exit 0.
function M.test_asset_check_is_green()
  local code = cli.main({ "asset", "check", "--book", "asset", "--project", ROOT })
  lunatest.assert_equal(0, code, "asset check failed on the reference fixture")
end

return M
