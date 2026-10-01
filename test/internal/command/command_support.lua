--- command_support.lua
-- INTERNAL: shared machinery for the `kwik command` tests (SPEC.md §19.10).
--
-- A minimal project — a manifest, a book with one page and an `onTap` command
-- name — is enough: `command diff` only reads the module and model files, so no
-- plugin templates are needed.

local cli = require("cli")

local M = {}

M.BOOK = "anim"
M.PAGE = "page1"
M.COMMAND = "onTap"

M.ready = false
M.root = nil

-- ---------------------------------------------------------------------------
-- paths and io
-- ---------------------------------------------------------------------------

function M.app()
  return M.root .. "/Solar2D/App/" .. M.BOOK
end

function M.scene_path()
  return M.app() .. "/" .. M.PAGE .. ".lua"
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
      layers = { },
      audios = { }, groups = { }, timers = { }, variables = { }, page = { }
    },
    commands = { "onTap" },
    onInit = function(scene) print("onInit") end
})
--
return scene
]]

function M.prepare()
  if M.ready then
    return
  end
  local tmp = kwik.env("TMPDIR") or "/tmp"
  M.root = tmp .. "/kwik-lunatest-command"
  kwik.fs.rm_rf(M.root)

  M.write(M.root .. "/.kwik/project.json", '{"manifestVersion":1,"project":"command"}\n')
  M.write(M.root .. "/Solar2D/main.lua",
    'local env = require("env")\nenv.book = "' .. M.BOOK .. '"\nenv.page = "' .. M.PAGE .. '"\n')
  M.write(M.root .. "/Solar2D/build.settings", 'orientation = {\n  default = "landscapeRight",\n}\n')
  M.write(M.app() .. "/index.lua", 'local scenes = {\n  "' .. M.PAGE .. '",\n}\nreturn scenes\n')
  M.write(M.scene_path(), SCENE)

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

-- reset() -> the scene back to its built state, and the command files gone,
-- so a test starts clean
function M.reset()
  M.prepare()
  kwik.fs.rm_rf(M.app() .. "/commands")
  kwik.fs.rm_rf(M.app() .. "/models")
  M.write(M.scene_path(), SCENE)
end

return M
