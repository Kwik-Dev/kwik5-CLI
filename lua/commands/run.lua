-- commands/run — launch Solar2D/main.lua in the Solar2D Simulator.
--
-- The pre-flight checks matter: they replace the native alert that
-- Solar2D/env.lua shows when lua_modules/kwiksher/kwik/ is missing, so a broken
-- project fails here with an actionable message instead of a dialog.

local args = require("lib.args")
local log = require("lib.log")
local project = require("lib.project")
local shell = require("lib.shell")
local sim = require("lib.sim")

local M = {}

function M.run(ctx)
  local root = ctx.positional[1] or "."
  local manifest = project.require_project(root)

  local main_lua = root .. "/Solar2D/main.lua"
  if not kwik.fs.is_file(main_lua) then
    log.failure(3, "not a Solar2D project: " .. main_lua .. " is missing")
  end

  if not kwik.fs.is_file(root .. "/Solar2D/lua_modules/kwiksher/kwik.lua") then
    log.failure(
      8,
      "the Kwik modules are not installed in " .. root,
      "run: kwik update " .. root
    )
  end

  local simpath, source = sim.resolve({
    flag = args.value(ctx, "solar2d"),
    manifest = manifest.solar2d and manifest.solar2d.path,
  })
  if not simpath then
    log.failure(
      7,
      "Solar2D Simulator not found",
      "set KWIK_SOLAR2D_PATH=<path> or pass --solar2d <path>"
    )
  end

  local cmd = shell.quote(simpath)
  if not args.bool(ctx, "console") then
    cmd = cmd .. " -no-console YES"
  end
  cmd = cmd .. " " .. shell.quote(main_lua)

  log.step("launching %s", simpath)
  log.note("simulator from: %s", source)

  local pid, err = shell.spawn(cmd)
  if not pid then
    log.failure(7, "cannot launch the Simulator: " .. tostring(err))
  end
  log.ok("simulator started (pid %s)", tostring(pid))

  -- Remember where the Simulator was found, so later runs skip discovery.
  if manifest.solar2d == nil then
    manifest.solar2d = {}
  end
  if manifest.solar2d.path ~= simpath then
    manifest.solar2d.path = simpath
    project.save(root, manifest)
  end

  return 0
end

return M
