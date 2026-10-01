--- rename_support.lua
-- INTERNAL: the fixture behind the `book`/`page`/`layer rename` specs
-- (SPEC.md §21).
--
-- One throwaway project, rebuilt per test: a manifest, a `main.lua` selecting
-- bookA/page1, one book with two pages and everything a page owns (its scene,
-- `components/`, `commands/`, `models/`, `assets/images/`), and — the point of
-- the suite — the references a rename has to follow:
--
--   * `<page>/<layer>` in another page's `_properties.lua`, the shared-asset
--     path the plugin derives `imagePath` from (gap 21.2.2);
--   * `<layer>` in a layer's own class file (`target`) and in a group's
--     `members` list (the Q26 cross-reference);
--   * `M.psdPage = "<page>"`, a bare word-boundary hit the command did not
--     expect, which has to be reported and needs `--force`.
--
-- It needs no plugin tree and no reference checkout, so unlike the layer suites
-- these never skip.

local cli = require("cli")

local M = {}

M.BOOK = "bookA"
M.PAGE = "page1"
M.PAGE2 = "page2"
M.LAYER = "hat"
M.CLASS = "linear"
M.GROUP = "gp_hat"

M.root = nil
M.ready = false

-- Two pages, so a rename has a second page to be wrong in.
local SCENE_ONE = [[local sceneName = ...
--
local scene = require('controller.scene').new(sceneName, {
    components = {
      layers = { { bg={} }, { hat = { class= { "linear" } } } },
      audios = { },
      groups = { { gp_hat = { class= { "linear" } } } },
      timers = { },
      variables = { },
      page = { }
    },
    commands = { },
    onInit = function(scene) print("onInit") end
})
--
return scene
]]

local SCENE_TWO = [[local sceneName = ...
--
local scene = require('controller.scene').new(sceneName, {
    components = {
      layers = { { Layer_1={} } },
      audios = { },
      groups = { },
      timers = { },
      variables = { },
      page = { }
    },
    commands = { },
    onInit = function(scene) print("onInit") end
})
--
return scene
]]

local HAT = [[-- $weight=4
local M = {}
M.properties = {
  name = "hat",
}
M.imagePath   = "page1/hat.png"
--
return M
]]

local HAT_CLASS = [[local parent,root, M = newModule(...)
M.class = "linear"
M.properties = {
  target = "hat",
}
--
return M
]]

-- The layer's own override, the file gap 21.2.3 is about.
local HAT_PROPS = [[local parent,root, M = newModule(...)
local layerMod = require(M.layerMod)
--
M.properties = {
  name = "hat",
}
--
return M
]]

local GROUP = [[local props = {
  name = "gp_hat",
  members = {
    "hat",
  },
}
return require("components.kwik.page_group").set(props)
]]

-- The *other* page's override pointing at this page's layer: `name` is
-- `<page>/<layer>`, and the plugin derives `imagePath` = `name .. ".png"`.
local SHARED = [[local parent,root, M = newModule(...)
local layerMod = require(M.layerMod)
--
M.properties = {
  name = "page1/Layer_1",
}
--
return M
]]

-- A joint: the Q26 kind that does reference a layer by name (bodyA/bodyB, and
-- the `UI.sceneGroup["<layer>"]` locals).
local JOINT = [[local M = {}
function M:create(UI)
  local hat = UI.sceneGroup["hat"]
  self.name = "hat_pivot"
  self.class = "joint"
  self.properties = {
    bodyA = "hat",
    type = "pivot",
  }
end
return require("components.kwik.page_joint").set(M)
]]

-- ---------------------------------------------------------------------------
-- paths and io
-- ---------------------------------------------------------------------------

function M.app()
  return M.root .. "/Solar2D/App"
end

function M.book_dir(book)
  return M.app() .. "/" .. (book or M.BOOK)
end

function M.scene_path(page, book)
  return M.book_dir(book) .. "/" .. page .. ".lua"
end

function M.index_path(book)
  return M.book_dir(book) .. "/index.lua"
end

function M.layers_dir(page, book)
  return M.book_dir(book) .. "/components/" .. page .. "/layers"
end

function M.images_dir(page, book)
  return M.book_dir(book) .. "/assets/images/" .. page
end

function M.main_path()
  return M.root .. "/Solar2D/main.lua"
end

function M.read(path)
  return kwik.fs.read(path)
end

function M.write(path, data)
  kwik.fs.write(path, data)
end

function M.exists(path)
  return kwik.fs.exists(path)
end

function M.is_file(path)
  return kwik.fs.is_file(path)
end

function M.rm(path)
  kwik.fs.rm_rf(path)
end

function M.run(argv)
  return cli.main(argv)
end

-- json(argv) -> exit code, decoded payload. `print` is swapped for the call, so
-- `--json` (added when the caller did not pass it) can be read back.
function M.json(argv)
  local passed = {}
  local has_json = false
  for _, a in ipairs(argv) do
    if a == "--json" then
      has_json = true
    end
    passed[#passed + 1] = a
  end
  if not has_json then
    passed[#passed + 1] = "--json"
  end

  local out, real = {}, print
  print = function(s)
    out[#out + 1] = s
  end
  local ok, code = pcall(function()
    return M.run(passed)
  end)
  print = real
  if not ok then
    error(code, 0)
  end
  return code, kwik.json_decode(table.concat(out, "\n"))
end

-- capture(argv) -> exit code, the text the report wrote.
--
-- The rename report goes through lib.log, which writes straight to io.stdout, so
-- the five output helpers are swapped for collectors for the duration of the
-- call — `lib.rename` holds the module table, not the functions, so replacing
-- the fields is enough. `log.failure` is left alone: a refusal still raises.
function M.capture(argv)
  local log = require("lib.log")
  local lines, saved = {}, {}
  for _, name in ipairs({ "step", "ok", "warn", "fail", "note" }) do
    saved[name] = log[name]
    log[name] = function(fmt, ...)
      lines[#lines + 1] = select("#", ...) > 0 and string.format(fmt, ...) or tostring(fmt)
    end
  end

  local ok, code = pcall(function()
    return M.run(argv)
  end)
  for name, fn in pairs(saved) do
    log[name] = fn
  end
  if not ok then
    error(code, 0)
  end
  return code, table.concat(lines, "\n")
end

-- ---------------------------------------------------------------------------
-- the project
-- ---------------------------------------------------------------------------

local function index_text(pages)
  local lines = { "local scenes = {" }
  for _, p in ipairs(pages) do
    lines[#lines + 1] = '  "' .. p .. '",'
  end
  lines[#lines + 1] = "}"
  lines[#lines + 1] = "return scenes"
  return table.concat(lines, "\n") .. "\n"
end

-- page_one_files(page) writes what page1 owns, under whatever name is asked for,
-- so a test can build the "already exists" case too.
local function page_one_files(page)
  local dir = M.book_dir() .. "/components/" .. page
  kwik.fs.write(dir .. "/layers/hat.lua", HAT)
  kwik.fs.write(dir .. "/layers/hat_linear.lua", HAT_CLASS)
  kwik.fs.write(dir .. "/layers/hat_properties.lua", HAT_PROPS)
  kwik.fs.write(dir .. "/groups/gp_hat.lua", GROUP)
  kwik.fs.write(dir .. "/joints/hat_pivot.lua", JOINT)
  kwik.fs.write(M.book_dir() .. "/commands/" .. page .. "/actHat.lua", "local M = {}\nreturn M\n")
  kwik.fs.write(M.book_dir() .. "/models/" .. page .. "/commands/actHat.json", "{}\n")
  kwik.fs.write(M.images_dir(page) .. "/hat.png", "png\n")
  kwik.fs.write(M.images_dir(page) .. "/hat@2x.png", "png\n")
  kwik.fs.write(M.images_dir(page) .. "/other.png", "png\n")
end

function M.build()
  if M.root then
    kwik.fs.rm_rf(M.root)
  else
    local tmp = kwik.env("TMPDIR") or "/tmp"
    M.root = tmp .. "/kwik-lunatest-rename"
  end
  local root = M.root

  kwik.fs.write(root .. "/.kwik/project.json", '{"manifestVersion":1,"project":"rename"}\n')
  kwik.fs.write(M.main_path(),
    'local env = require("env")\nenv.book = "' .. M.BOOK .. '"\nenv.page = "' .. M.PAGE .. '"\n')

  kwik.fs.write(M.index_path(), index_text({ M.PAGE, M.PAGE2 }))
  kwik.fs.write(M.scene_path(M.PAGE), SCENE_ONE)
  kwik.fs.write(M.scene_path(M.PAGE2), SCENE_TWO)
  page_one_files(M.PAGE)

  -- page2: its own layer, whose override points at page1's asset
  kwik.fs.write(M.layers_dir(M.PAGE2) .. "/Layer_1.lua", "local M = {}\nreturn M\n")
  kwik.fs.write(M.layers_dir(M.PAGE2) .. "/Layer_1_properties.lua", SHARED)
end

function M.prepare()
  if M.ready then
    return
  end
  M.build()
  M.ready = true
  _G.KWIK_TEST_CLEANUP = M.cleanup
end

function M.cleanup()
  if M.root and kwik.env("KWIK_E2E_KEEP") ~= "1" then
    kwik.fs.rm_rf(M.root)
  end
  M.root = nil
end

function M.suite(suite)
  suite.suite_setup = M.prepare
end

-- reset() -> a fresh project, so tests do not leak into each other.
function M.reset()
  M.build()
end

-- ---------------------------------------------------------------------------
-- assertions
-- ---------------------------------------------------------------------------

-- bak_files() -> every `.bak` file under the project. The editor's templates
-- leave `main.lua.bak` / `index.lua.bak`; the CLI must leave none (gap 21.2.6).
function M.bak_files()
  local out = {}
  local function walk(dir)
    for _, entry in ipairs(kwik.fs.list(dir) or {}) do
      local path = dir .. "/" .. entry
      if kwik.fs.is_dir(path) then
        if entry ~= ".git" then
          walk(path)
        end
      elseif entry:match("%.bak$") then
        out[#out + 1] = path
      end
    end
  end
  walk(M.root)
  return out
end

-- count(path, needle) -> occurrences of a plain substring
function M.count(path, needle)
  local data = M.read(path) or ""
  local n, pos = 0, 1
  while true do
    local s = data:find(needle, pos, true)
    if not s then
      return n
    end
    n = n + 1
    pos = s + 1
  end
end

-- entry(obj, path) -> the reported edit/ambiguous entry for one path
function M.entry(obj, path)
  for _, entry in ipairs(obj or {}) do
    if entry.path == path then
      return entry
    end
  end
  return nil
end

return M
