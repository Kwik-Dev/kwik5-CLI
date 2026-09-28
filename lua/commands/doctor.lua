-- commands/doctor — check the environment and the project.
--
-- Every check prints ok / warn / fail with the next step. Exit 0 when healthy,
-- 2 when any check failed (SPEC.md §9).

local args = require("lib.args")
local log = require("lib.log")
local project = require("lib.project")
local release = require("lib.release")
local shell = require("lib.shell")
local sim = require("lib.sim")

local M = {}

local SKINS = {
  "kwikEditorLandscape.lua",
  "kwikEditorLandscape2x.lua",
  "kwikEditorPortrait.lua",
  "kwikEditorPortrait2x.lua",
}

function M.run(ctx)
  local root = ctx.positional[1] or "."
  local failures = 0

  local function ok(fmt, ...) log.ok(fmt, ...) end
  local function warn(fmt, ...) log.warn(fmt, ...) end
  local function bad(fmt, ...)
    failures = failures + 1
    log.fail(fmt, ...)
  end

  log.step("environment")

  if shell.run("git --version") == 0 then
    ok("git is available")
  else
    bad("git is not available on PATH")
  end

  local simpath, source = sim.resolve({ flag = args.value(ctx, "solar2d") })
  if simpath and kwik.fs.is_file(simpath) then
    ok("Solar2D Simulator: %s (%s)", simpath, source)
  elseif simpath then
    bad("Simulator path from %s is not a file: %s", source, simpath)
  else
    bad("Solar2D Simulator not found")
    for _, c in ipairs(sim.candidates()) do
      log.note("looked for: %s", c)
    end
    log.note("set KWIK_SOLAR2D_PATH or pass --solar2d <path>")
  end

  log.step("project")
  local manifest = project.load(root)
  if not manifest then
    warn("%s is not a kwik project (no %s)", root, project.FILE)
    log.note("create one with: kwik new <name>")
  else
    if kwik.fs.is_file(root .. "/Solar2D/main.lua") then
      ok("Solar2D/main.lua is present")
    else
      bad("Solar2D/main.lua is missing from %s", root)
    end

    if kwik.fs.is_file(root .. "/Solar2D/lua_modules/kwiksher/kwik.lua") then
      ok("Kwik modules are installed")
    else
      bad("Kwik modules are not installed")
      log.note("run: kwik update %s", root)
    end

    local skins = kwik.skins_dir()
    local missing = {}
    for _, name in ipairs(SKINS) do
      if not kwik.fs.is_file(skins .. "/" .. name) then
        missing[#missing + 1] = name
      end
    end
    if #missing == 0 then
      ok("Simulator skins are installed")
    else
      warn("%d skin file(s) missing from %s", #missing, skins)
      log.note("run: kwik update %s", root)
    end

    if manifest.exporter and manifest.exporter.file then
      if kwik.fs.is_file(root .. "/" .. manifest.exporter.file) then
        ok("Photoshop exporter is in %s", manifest.exporter.file)
      else
        warn("exporter %s is missing", manifest.exporter.file)
        log.note("run: kwik update %s --exporter", root)
      end
    end
  end

  if args.bool(ctx, "offline") then
    log.step("release channel (skipped: --offline)")
  else
    log.step("release channel")
    local latest, err = release.latest()
    if not latest then
      warn("%s", tostring(err))
    elseif latest.has_plugin then
      ok("latest release %s publishes kwik5-plugin.tgz", tostring(latest.tag))
    else
      bad("latest release %s has no kwik5-plugin.tgz asset", tostring(latest.tag))
      log.note("module installation will fail until the release is fixed")
    end

    if latest and manifest and manifest.plugin then
      local installed = tostring(manifest.plugin.tag)
      if latest.tag and installed ~= tostring(latest.tag) then
        warn("modules are at %s, latest is %s", installed, tostring(latest.tag))
        log.note("run: kwik update %s", root)
      end
    end
  end

  print("")
  if failures > 0 then
    log.step("%d check(s) failed", failures)
    return 2
  end
  log.step("no problems found")
  return 0
end

return M
