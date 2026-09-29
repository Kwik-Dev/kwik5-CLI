--- crud_support.lua
-- INTERNAL: shared machinery for the layer CRUD tests (SPEC.md §19.9, §20).
--
-- Builds one throwaway project — a manifest, a landscape build.settings, a book
-- with one page, and the plugin's `shape/` templates — so `kwik layer` has
-- somewhere to work. The templates come from the reference checkout, the same
-- dependency the animation specs have; without it every suite skips.

local cli = require("cli")

local HOME = kwik.env("HOME") or ""
local M = {}

-- an empty KWIK_SAMPLE_BOOKS means "unset", not "the project at /"
local env_ref = kwik.env("KWIK_SAMPLE_BOOKS")
if env_ref == "" then
  env_ref = nil
end
M.REF = env_ref or (HOME .. "/GitHub/kwik5-sample-books")
M.SHAPE_SRC = M.REF .. "/Solar2D/lua_modules/kwiksher/resources/template/components/pageX/shape"

M.BOOK = "anim"
M.PAGE = "page1"

M.reason = nil
M.ready = false
M.root = nil

-- ---------------------------------------------------------------------------
-- paths and io
-- ---------------------------------------------------------------------------

function M.app()
  return M.root .. "/Solar2D/App/" .. M.BOOK
end

function M.layers_dir(page)
  return M.app() .. "/components/" .. (page or M.PAGE) .. "/layers"
end

function M.images_dir(page)
  return M.app() .. "/assets/images/" .. (page or M.PAGE)
end

function M.scene_path(page)
  return M.app() .. "/" .. (page or M.PAGE) .. ".lua"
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

function M.run(argv)
  return cli.main(argv)
end

-- ---------------------------------------------------------------------------
-- the project
-- ---------------------------------------------------------------------------

local SCENE = [[local sceneName = ...
--
local scene = require('controller.scene').new(sceneName, {
    components = {
      layers = { { bg={} } },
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

local function build()
  local root = M.root
  kwik.fs.write(root .. "/.kwik/project.json", '{"manifestVersion":1,"project":"layer"}\n')
  kwik.fs.write(root .. "/Solar2D/main.lua",
    'local env = require("env")\nenv.book = "' .. M.BOOK .. '"\nenv.page = "' .. M.PAGE .. '"\n')
  kwik.fs.write(root .. "/Solar2D/build.settings", 'orientation = {\n  default = "landscapeRight",\n}\n')
  kwik.fs.write(M.app() .. "/index.lua", 'local scenes = {\n  "' .. M.PAGE .. '",\n}\nreturn scenes\n')
  kwik.fs.write(M.scene_path(), SCENE)

  kwik.fs.copy_tree(M.SHAPE_SRC, root
    .. "/Solar2D/lua_modules/kwiksher/resources/template/components/pageX/shape")
end

function M.prepare()
  if M.ready or M.reason then
    return
  end
  if not kwik.fs.is_dir(M.SHAPE_SRC) then
    M.reason = "reference not found: " .. M.SHAPE_SRC .. " (set KWIK_SAMPLE_BOOKS)"
    return
  end

  local tmp = kwik.env("TMPDIR") or "/tmp"
  M.root = tmp .. "/kwik-lunatest-layer"
  if kwik.fs.exists(M.root) then
    kwik.fs.rm_rf(M.root)
  end

  local ok, err = pcall(build)
  if not ok then
    kwik.fs.rm_rf(M.root)
    M.root = nil
    error("could not build the layer test project: " .. tostring(err), 0)
  end

  M.ready = true
  _G.KWIK_TEST_CLEANUP = M.cleanup
end

function M.cleanup()
  if M.root and kwik.env("KWIK_E2E_KEEP") ~= "1" then
    kwik.fs.rm_rf(M.root)
  end
  M.root = nil
end

function M.need()
  if not M.ready then
    lunatest.skip(M.reason or "the layer test project is not available")
  end
end

-- suite_setup for every layer suite
function M.suite(suite)
  if kwik.fs.is_dir(M.SHAPE_SRC) then
    suite.suite_setup = M.prepare
  else
    suite.test_reference_project_is_available = function()
      lunatest.skip("reference not found: " .. M.SHAPE_SRC .. " (set KWIK_SAMPLE_BOOKS)")
    end
  end
end

-- ---------------------------------------------------------------------------
-- helpers
-- ---------------------------------------------------------------------------

-- reset the whole project state, so tests do not leak into each other: the
-- scene, the layers and images dirs, main.lua, index.lua, and any extra pages or
-- books a previous test created
function M.reset()
  M.need()

  kwik.fs.rm_rf(M.layers_dir())
  kwik.fs.rm_rf(M.images_dir())

  local app = M.app()
  for _, f in ipairs(kwik.fs.list(app) or {}) do
    if f:match("^page%d+%.lua$") and f ~= M.PAGE .. ".lua" then
      kwik.fs.rm_rf(app .. "/" .. f)
    end
  end
  for _, d in ipairs(kwik.fs.list(M.root .. "/Solar2D/App") or {}) do
    if d ~= M.BOOK then
      kwik.fs.rm_rf(M.root .. "/Solar2D/App/" .. d)
    end
  end

  kwik.fs.write(M.root .. "/Solar2D/main.lua",
    'local env = require("env")\nenv.book = "' .. M.BOOK .. '"\nenv.page = "' .. M.PAGE .. '"\n')
  kwik.fs.write(app .. "/index.lua", 'local scenes = {\n  "' .. M.PAGE .. '",\n}\nreturn scenes\n')
  kwik.fs.write(M.scene_path(), SCENE)
end

-- add(name, flags…) -> exit code, running the real command
function M.add(name, ...)
  local argv = { "layer", "add", name, "--book", M.BOOK, "--project", M.root }
  for _, a in ipairs({ ... }) do
    argv[#argv + 1] = a
  end
  return M.run(argv)
end

function M.list()
  return M.run({ "layer", "--book", M.BOOK, "--project", M.root, "--json" })
end

-- layers(page) -> { { name, classes } } parsed from the scene
function M.scene_layers(page)
  local scene = require("lib.scene")
  local entries = scene.parse(M.read(M.scene_path(page)) or "")
  local out = {}
  for _, e in ipairs(entries or {}) do
    out[#out + 1] = { name = e.name, classes = e.classes }
  end
  return out
end

function M.scene_names(page)
  local names = {}
  for _, e in ipairs(M.scene_layers(page)) do
    names[#names + 1] = e.name
  end
  return table.concat(names, ",")
end

-- count the occurrences of `needle` in a file (plain text)
function M.count(path, needle)
  local data = M.read(path) or ""
  local n, pos = 0, 1
  while true do
    local s = data:find(needle, pos, true)
    if not s then
      break
    end
    n = n + 1
    pos = s + 1
  end
  return n
end

-- png_size(path) -> width, height
--
-- Reads the IHDR header directly; enough to prove a dummy was written at the
-- size the preset asked for, without a PNG decoder in Lua.
function M.png_size(path)
  local data = M.read(path)
  if not data or #data < 24 then
    return nil
  end
  local function be32(chunk)
    local a, b, c, d = chunk:byte(1, 4)
    return a * 16777216 + b * 65536 + c * 256 + d
  end
  return be32(data:sub(17, 20)), be32(data:sub(21, 24))
end

function M.image_files(page, name)
  local out = {}
  for _, f in ipairs(kwik.fs.list(M.images_dir(page)) or {}) do
    if f:match("^" .. name .. "[@%w]*%.") then
      out[#out + 1] = f
    end
  end
  table.sort(out)
  return out
end

return M
