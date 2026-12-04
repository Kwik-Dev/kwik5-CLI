-- commands/run — launch Solar2D/main.lua in the Solar2D Simulator.
--
-- The default is deliberately bare: launch the Simulator on the project's
-- main.lua and change nothing else. `--editor` reproduces the book-development
-- workflow of kwik5-sample-books/Scripts/startSolar2D.command (SPEC.md §8.1).
-- `--http-server` and `--mode` are the project edits a run can make: the first
-- sets `env.props.httpServer = true` so `kwik interact` / `screenshot` / `editor`
-- can reach the Simulator without a hand edit (SPEC.md Q30); the second replaces
-- toggle_mode.command / toogle_mode.bat, which wrote `env.mode` in main.lua and
-- the content scale in config.lua as a pair (SPEC.md §8.2).
--
-- Three output modes, because different callers need different things:
--
--   default    detached, the Simulator's output goes to
--              <project>/.kwik/logs/simulator.log. Returns immediately, so a
--              coding agent can read the log at a fixed path.
--   --follow   attached: output is streamed to the terminal *and* teed into the
--              same log, blocking until the Simulator exits.
--   --console  the Simulator's own GUI console window instead (then the log may
--              stay nearly empty, since output goes to that window).
--
-- The pre-flight checks matter: they replace the native alert that
-- Solar2D/env.lua shows when lua_modules/kwiksher/kwik/ is missing, so a broken
-- project fails here with an actionable message instead of a dialog.

local args = require("lib.args")
local editor = require("lib.editor")
local log = require("lib.log")
local project = require("lib.project")
local shell = require("lib.shell")
local sim = require("lib.sim")

local M = {}

function M.run(ctx)
  local root = ctx.positional[1] or "."
  local manifest = project.require_project(root)

  -- Pre-flight ------------------------------------------------------------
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

  -- The endpoint (interact/screenshot/editor live ops) needs httpServer = true.
  -- It is a project edit, so it happens only when the flag asks (SPEC §8, Q30).
  if args.bool(ctx, "http-server") then
    local changed, herr = editor.set_http_server(root, true)
    if changed == nil then
      log.failure(3, tostring(herr),
        "add 'httpServer = true' to Solar2D/main.lua by hand, or run without --http-server")
    elseif changed then
      log.ok("HTTP server enabled in Solar2D/main.lua (httpServer = true)")
    else
      log.note("HTTP server already enabled in Solar2D/main.lua")
    end
  end

  -- Mode ----------------------------------------------------------------
  -- The pair toggle_mode.command wrote, and the reason it had to be both: a
  -- production book at the adaptive content scale (or the reverse) is a
  -- different picture, so the two files are validated before either is written.
  -- The name is checked here, before anything is mutated, so a typo is exit 1
  -- rather than a half-applied patch.
  local mode = args.value(ctx, "mode")
  local mode_plan = nil
  if mode then
    local perr
    mode_plan, perr = editor.mode_plan(mode)
    if not mode_plan then
      log.failure(1, tostring(perr), "usage: kwik run --mode debug|dev|prod")
    end
  end

  -- Editor mode -----------------------------------------------------------
  -- --scale is a shortcut for it, since it implies both a skin and a main.lua edit.
  local scale_arg = args.value(ctx, "scale")
  local want_editor = args.bool(ctx, "editor") or scale_arg ~= nil
  local skin = args.value(ctx, "skin")

  if want_editor then
    scale_arg = scale_arg or "1x"

    local mapped, err = editor.skin_for_scale(scale_arg)
    if not mapped then
      log.failure(1, tostring(err), "usage: kwik run --editor [--scale 1x|2x]")
    end
    if skin then
      log.warn("--skin %s overrides the skin implied by --scale %s", skin, scale_arg)
    else
      skin = mapped
    end

    -- 1. machine-global relaunch-on-refresh setting
    local refresh = args.value(ctx, "refresh", "on")
    if refresh ~= "on" and refresh ~= "off" then
      log.failure(1, "--refresh expects on or off, got " .. tostring(refresh))
    end
    local refreshed, rerr = editor.set_refresh(refresh == "on")
    if refreshed then
      log.ok("relaunch-on-refresh set to %s (machine-wide)", refresh)
    else
      log.warn("could not set relaunch-on-refresh: %s", tostring(rerr))
    end

    -- 2. patch Solar2D/main.lua, only when the scale differs
    local number = editor.scale_number(scale_arg)
    local changed, serr = editor.set_scale(root, number)
    if changed == nil then
      log.failure(3, tostring(serr), "edit Solar2D/main.lua by hand, or run without --scale")
    elseif changed then
      log.ok("scale set to %s in Solar2D/main.lua", scale_arg)
    else
      log.note("scale already %s in Solar2D/main.lua", scale_arg)
    end

    -- 3. --singleton: stop running Simulators first
    if args.bool(ctx, "singleton") then
      local stopped = editor.stop_simulators(simpath)
      if stopped > 0 then
        log.ok("stopped %d running Simulator process(es)", stopped)
      else
        log.note("no running Simulator to stop")
      end
    end
  end

  -- Mode is applied last, after --scale, so the run below launches at the mode
  -- the user just asked for. Order is otherwise free: set_mode re-reads
  -- main.lua, so it cannot overwrite the scale patched above.
  if mode_plan then
    local changed, merr = editor.set_mode(root, mode)
    if changed == nil then
      log.failure(3, tostring(merr),
        "edit Solar2D/main.lua and Solar2D/config.lua by hand, or run without --mode")
    elseif changed then
      log.ok("mode set to %s: env.mode = %s, config.lua scale = %s",
        mode, mode_plan.mode, mode_plan.scale)
    else
      log.note("mode already %s: env.mode = %s, config.lua scale = %s",
        mode, mode_plan.mode, mode_plan.scale)
    end
  end

  -- Command ---------------------------------------------------------------
  local use_console = args.bool(ctx, "console")
  local follow = args.bool(ctx, "follow")

  -- The Simulator is the platform's own program, which is not always the platform
  -- the CLI was built for: under WSL the CLI is a Linux binary and the Simulator is
  -- a Windows .exe (SPEC §12), so its argv follows Windows, not Linux.
  local plat = kwik.platform()
  local simulator_is_windows = plat.os == "windows" or plat.wsl == true

  local cmd = shell.quote(simpath)
  if not use_console then
    -- Send print() to stdout rather than a GUI window, so it can be captured.
    -- macOS reads this as an NSUserDefaults key/value pair
    -- (platform/mac/AppDelegate.mm); the Windows Simulator only tests whether the
    -- flag is present (platform/windows/Corona.Simulator/Simulator.cpp:260), and a
    -- value there is a stray positional argument it resolves as a project path.
    if simulator_is_windows then
      cmd = cmd .. " -no-console"
    else
      cmd = cmd .. " -no-console YES"
    end
  end
  if skin then
    cmd = cmd .. " -skin " .. shell.quote(skin)
  end

  -- The project path the Simulator receives is a path in *its* world: a Windows
  -- program under WSL has no /mnt/c, so the path is translated before it is handed
  -- over. Failing loudly is the point -- a Simulator launched on a path it cannot
  -- read looks like a broken project, not a broken path.
  local launch_path = main_lua
  if plat.wsl then
    local translated, terr = kwik.windows_path(main_lua)
    if not translated then
      log.failure(7, tostring(terr),
        "the Windows Simulator needs a Windows path; run kwik from a /mnt/c project, "
          .. "or check that wslpath is installed (it ships with WSL)")
    end
    launch_path = translated
    log.note("path handed to the Simulator: %s", launch_path)
  end
  cmd = cmd .. " " .. shell.quote(launch_path)

  -- Log -------------------------------------------------------------------
  local custom_log = args.value(ctx, "log-file")
  local log_path = custom_log or project.log_path(root)
  if not custom_log then
    -- Only the project's own log needs ignoring; a custom path is the caller's
    -- business.
    project.ensure_gitignored(root, project.LOG_IGNORE)
  end

  log.step("launching %s", simpath)
  log.note("simulator from: %s", source)
  if skin then
    log.note("skin: %s", skin)
  end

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

  -- Editor mode: bring the Simulator forward, optionally open the log
  if want_editor then
    if not args.bool(ctx, "no-activate") then
      if not editor.activate() then
        log.note("could not activate the Simulator window (harmless)")
      end
    end
    if args.bool(ctx, "open-log") then
      local opened, oerr = editor.open_log(log_path)
      if opened then
        log.ok("opened %s in VS Code", log_path)
      else
        log.warn("could not open the log: %s", tostring(oerr))
      end
    end
  end

  -- Manifest --------------------------------------------------------------
  -- Remember where the Simulator was found and where its log lives. Only a
  -- discovered path and the default log path are remembered: --solar2d,
  -- KWIK_SOLAR2D_PATH and --log-file are per-invocation choices and must not
  -- become the project's defaults.
  if manifest.solar2d == nil then
    manifest.solar2d = {}
  end
  local changed = false
  if source == "default" and manifest.solar2d.path ~= simpath then
    manifest.solar2d.path = simpath
    changed = true
  end
  if not custom_log and manifest.solar2d.log ~= project.LOG_FILE then
    manifest.solar2d.log = project.LOG_FILE
    changed = true
  end
  if changed then
    project.save(root, manifest)
  end

  return code
end

return M
