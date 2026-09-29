-- commands/run — launch Solar2D/main.lua in the Solar2D Simulator.
--
-- Three modes, because different callers need different things:
--
--   default    detached, the Simulator's output goes to
--              <project>/.kwik/logs/simulator.log. Returns immediately, so a
--              coding agent can read the log at a fixed path.
--   --follow   attached: output is streamed to the terminal *and* teed into the
--              same log, blocking until the Simulator exits. For a human who
--              wants to watch.
--   --console  the Simulator's own GUI console window instead (then the log may
--              stay nearly empty, since output goes to that window).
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

  local use_console = args.bool(ctx, "console")
  local follow = args.bool(ctx, "follow")

  local cmd = shell.quote(simpath)
  if not use_console then
    -- Send print() to stdout rather than a GUI window, so it can be captured.
    cmd = cmd .. " -no-console YES"
  end
  cmd = cmd .. " " .. shell.quote(main_lua)

  local log_path = project.log_path(root)
  project.ensure_gitignored(root, project.LOG_DIR .. "/")

  log.step("launching %s", simpath)
  log.note("simulator from: %s", source)

  local code = 0
  if follow then
    log.note("following output (Ctrl-C to detach; the Simulator keeps running)")
    code = shell.stream(cmd, { log = log_path })
  else
    local pid, err = shell.spawn(cmd, { log = log_path })
    if not pid then
      log.failure(7, "cannot launch the Simulator: " .. tostring(err))
    end
    log.ok("simulator started (pid %s)", tostring(pid))
  end

  if use_console then
    log.note("output goes to the Simulator's console window, not the log")
  end
  log.ok("log: %s", log_path)
  if not follow then
    log.note("watch it with: tail -f %s", log_path)
    log.note("or re-run attached: kwik run %s --follow", root)
  end

  -- Remember where the Simulator was found and where its log lives. Only a
  -- discovered path is remembered: --solar2d and KWIK_SOLAR2D_PATH are explicit
  -- per-invocation choices and must not become the project's default.
  if manifest.solar2d == nil then
    manifest.solar2d = {}
  end
  local changed = false
  if source == "default" and manifest.solar2d.path ~= simpath then
    manifest.solar2d.path = simpath
    changed = true
  end
  if manifest.solar2d.log ~= project.LOG_FILE then
    manifest.solar2d.log = project.LOG_FILE
    changed = true
  end
  if changed then
    project.save(root, manifest)
  end

  return code
end

return M
