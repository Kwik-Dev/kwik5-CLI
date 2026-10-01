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

M.root = nil
M.ready = false

-- Two pages, so a rename has a second page to be wrong in.
local SCENE_ONE = [[local sceneName = ...
--
local scene = require('controller.scene').new(sceneName, {
    components = {
      layers = { { bg={} }, { hat = { class= { "linear" } } }, { logo={} }, { Layer_1={} } },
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
      layers = { { Layer_1={} }, { hat={} } },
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

-- A layer nothing else names: `layer rename` on it needs no `--force`.
local LOGO = [[-- $weight=1
local M = {}
M.properties = {
  name = "logo",
}
M.imagePath   = "page1/logo.png"
--
return M
]]

local LOGO_PROPS = [[local parent,root, M = newModule(...)
M.properties = {
  name = "logo",
}
--
return M
]]

-- The `path` class's curve, whose file name carries the layer name: `layer add
-- --class path` writes it and fills the class template's `path.filename` with it.
local HAT_PATH = [[local parent,root, M = newModule(...)
M.class = "path"
M.properties = {
  target = "hat",
}
M.path = {
  filename = "hat_Path_open.json",
}
--
return M
]]

-- page1's own Layer_1; page2 overrides its own Layer_1 with `page1/Layer_1`.
local CROSS = [[-- $weight=2
local M = {}
M.properties = {
  name = "Layer_1",
}
M.imagePath   = "page1/Layer_1.png"
--
return M
]]

local CROSS_PROPS = [[local parent,root, M = newModule(...)
M.properties = {
  name = "Layer_1",
}
--
return M
]]

-- A command action targeting the layer's animation key `<layer>_<class>`
-- (the plugin registers it as `target .. "_" .. class`): the one place where a
-- longer name containing the layer's name really does follow the layer.
local COMMAND = [[local AC = require("commands.kwik.actionCommand")
--
function AC:new()
  local command = {}
  function command:execute(params)
    local obj = params.UI.animations["hat_linear"]
  end
  return command
end
--
return AC
]]

-- page2's own `hat`: a different layer with the same name, which renaming
-- page1's `hat` must leave byte-identical.
local PAGE2_HAT = [[-- $weight=3
local M = {}
M.properties = {
  name = "hat",
}
M.imagePath   = "page2/hat.png"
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
  local dir = M.book_dir() .. "/components/" .. page .. "/layers"
  kwik.fs.write(dir .. "/hat.lua", HAT)
  kwik.fs.write(dir .. "/hat_linear.lua", HAT_CLASS)
  kwik.fs.write(dir .. "/hat_properties.lua", HAT_PROPS)
  kwik.fs.write(dir .. "/hat_path.lua", HAT_PATH)
  kwik.fs.write(dir .. "/logo.lua", LOGO)
  kwik.fs.write(dir .. "/logo_properties.lua", LOGO_PROPS)
  kwik.fs.write(dir .. "/Layer_1.lua", CROSS)
  kwik.fs.write(dir .. "/Layer_1_properties.lua", CROSS_PROPS)
  kwik.fs.write(M.book_dir() .. "/components/" .. page .. "/groups/gp_hat.lua", GROUP)
  kwik.fs.write(M.book_dir() .. "/components/" .. page .. "/joints/hat_pivot.lua", JOINT)
  kwik.fs.write(M.book_dir() .. "/commands/" .. page .. "/actHat.lua", COMMAND)
  kwik.fs.write(M.book_dir() .. "/models/" .. page .. "/commands/actHat.json", "{}\n")

  -- the assets whose names carry a layer name, and two it must not move:
  -- `hat2.png` (a longer name) and `other.png` (a different layer entirely)
  local images = M.images_dir(page)
  for _, file in ipairs({ "hat.png", "hat@2x.png", "hat2.png", "other.png", "logo.png", "logo@2x.png" }) do
    kwik.fs.write(images .. "/" .. file, "png\n")
  end
  kwik.fs.write(images .. "/hat_Path_open.json", "[]\n")
  kwik.fs.write(images .. "/Layer_1.png", "png\n")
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

  -- page2: its own layers, one of which shares page1's asset by name
  kwik.fs.write(M.layers_dir(M.PAGE2) .. "/Layer_1.lua", "local M = {}\nreturn M\n")
  kwik.fs.write(M.layers_dir(M.PAGE2) .. "/Layer_1_properties.lua", SHARED)
  kwik.fs.write(M.layers_dir(M.PAGE2) .. "/hat.lua", PAGE2_HAT)
  kwik.fs.write(M.images_dir(M.PAGE2) .. "/hat.png", "png\n")
  kwik.fs.write(M.images_dir(M.PAGE2) .. "/Layer_1.png", "png\n")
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
