-- lib.editor — the book-development workflow behind `kwik run --editor`, and
-- the project-mode patch behind `kwik run --mode`.
--
-- Mirrors kwik5-sample-books/Scripts/startSolar2D.command so the CLI does not
-- invent a second way to run a book in the Kwik editor. SPEC.md §8.1 has the
-- clause-by-clause mapping and lists the deliberate deviations. `set_mode` is
-- the one piece of the template's Scripts/ that had no CLI verb —
-- toggle_mode.command / toogle_mode.bat (SPEC.md §8.2).

local shell = require("lib.shell")

local M = {}

M.DEFAULTS_DOMAIN = "com.coronalabs.Corona_Simulator"
M.DEFAULTS_KEY = "relaunchSimulatorOptionForResourceChangeNotification"

-- The mapping toggle_mode.command / toogle_mode.bat applied: `env.mode` in
-- Solar2D/main.lua and the content `scale` in Solar2D/config.lua, always as a
-- pair (SPEC.md §8.2). The two long names are accepted too, because they are
-- what `env.mode` actually contains and what a reader types.
local MODES = {
  debug = { mode = "debug", scale = "adaptive" },
  dev = { mode = "development", scale = "adaptive" },
  prod = { mode = "production", scale = "letterbox" },
}

local MODE_ALIASES = {
  development = "dev",
  production = "prod",
}

-- The script's `-scale 1x|2x` to skin mapping.
local SCALE_SKINS = {
  ["1"] = "KwikEditorLandscape",
  ["1x"] = "KwikEditorLandscape",
  ["2"] = "KwikEditorLandscape2x",
  ["2x"] = "KwikEditorLandscape2x",
}

-- skin_for_scale(scale) -> skin | nil, err
function M.skin_for_scale(scale)
  local skin = SCALE_SKINS[tostring(scale)]
  if not skin then
    return nil, string.format("invalid scale %q: use 1x or 2x", tostring(scale))
  end
  return skin
end

-- scale_number(scale) -> 1 | 2 | nil, err
function M.scale_number(scale)
  local skin = SCALE_SKINS[tostring(scale)]
  if not skin then
    return nil, string.format("invalid scale %q: use 1x or 2x", tostring(scale))
  end
  return tonumber(tostring(scale):sub(1, 1))
end

function M.main_lua(root)
  return root .. "/Solar2D/main.lua"
end

function M.config_lua(root)
  return root .. "/Solar2D/config.lua"
end

-- mode_plan(name) -> { mode = ..., scale = ... } | nil, err
function M.mode_plan(name)
  local key = MODE_ALIASES[tostring(name):lower()] or tostring(name):lower()
  local plan = MODES[key]
  if not plan then
    return nil, string.format("invalid mode %q: use debug, dev or prod", tostring(name))
  end
  return plan
end

-- patch_string(data, field, value) -> patched, hits, changed
--
-- Replaces the string literal of the FIRST line that is exactly
-- `<field> = "<value>"` — leading whitespace allowed, a commented-out line
-- never matches, because it starts with `--` and so does not begin with the
-- field name. This is what toggle_mode.command's anchored `sed` did, and the
-- reason it is line-anchored is that main.lua mentions `env.mode` three times:
-- the live assignment and two commented-out alternatives.
--
-- `hits` counts the live assignments found, so the caller can refuse 0 (the
-- field is not there) and >1 (which one is in force is a guess).
local function patch_string(data, field, value)
  local literal = '"' .. value .. '"'
  local pattern = "^([ \t]*" .. field .. "[ \t]*=[ \t]*)(\"[^\"]*\")(.*)$"
  local hits, changed = 0, false
  local out, start = {}, 1

  while true do
    local nl = data:find("\n", start, true)
    local line
    if nl then
      line = data:sub(start, nl - 1)
    else
      line = data:sub(start)
    end

    local _, _, prefix, old, rest = line:find(pattern)
    if prefix then
      hits = hits + 1
      if hits == 1 and old ~= literal then
        line = prefix .. literal .. rest
        changed = true
      end
    end
    out[#out + 1] = line

    if not nl then
      break
    end
    start = nl + 1
  end

  return table.concat(out, "\n"), hits, changed
end

-- current_mode(root) -> "debug" | "development" | "production" | nil
function M.current_mode(root)
  local data = kwik.fs.read(M.main_lua(root))
  if not data then
    return nil
  end
  for line in data:gmatch("[^\n]*") do
    local _, _, value = line:find("^[ \t]*env%.mode[ \t]*=[ \t]*\"([^\"]*)\"")
    if value then
      return value
    end
  end
  return nil
end

-- set_mode(root, name) -> changed | nil, err
--
-- Both halves of the pair, in both files, or neither: the two are read and
-- validated before either is written, so a config.lua the CLI cannot patch
-- cannot leave main.lua in a mode whose scale does not match it. Returns false
-- without writing when both already agree, so re-running is a no-op.
function M.set_mode(root, name)
  local plan, perr = M.mode_plan(name)
  if not plan then
    return nil, perr
  end

  local main_path, config_path = M.main_lua(root), M.config_lua(root)

  local main_data = kwik.fs.read(main_path)
  if not main_data then
    return nil, "cannot read " .. main_path
  end
  local config_data = kwik.fs.read(config_path)
  if not config_data then
    return nil, "cannot read " .. config_path
  end

  local new_main, main_hits, main_changed = patch_string(main_data, "env%.mode", plan.mode)
  if main_hits ~= 1 then
    return nil, string.format(
      "%s has %d live 'env.mode = \"…\"' assignments, so --mode cannot be applied (expected 1)",
      main_path, main_hits)
  end

  local new_config, config_hits, config_changed = patch_string(config_data, "scale", plan.scale)
  if config_hits ~= 1 then
    return nil, string.format(
      "%s has %d live 'scale = \"…\"' assignments, so --mode cannot be applied (expected 1)",
      config_path, config_hits)
  end

  if not main_changed and not config_changed then
    return false
  end

  if main_changed then
    local _, err = kwik.fs.write(main_path, new_main)
    if err then
      return nil, tostring(err)
    end
  end
  if config_changed then
    local _, err = kwik.fs.write(config_path, new_config)
    if err then
      return nil, tostring(err)
    end
  end
  return true
end

-- current_scale(root) -> number | nil
--
-- string.find returns (start, end, captures...), so the value is the THIRD
-- return here, not the second.
function M.current_scale(root)
  local data = kwik.fs.read(M.main_lua(root))
  if not data then
    return nil
  end
  local _, _, digits = data:find("scale%s*=%s*(%d+)")
  return tonumber(digits)
end

-- set_scale(root, n) -> changed | nil, err
--
-- Patches the FIRST `scale = N` in Solar2D/main.lua, matching the script's
-- `sed '1,/scale\s*=\s*[0-9]+/s/...'` behaviour (the template has exactly one
-- occurrence, on line 23). Returns false without writing when the value already
-- matches, so re-running is a no-op. Returns nil plus a message when the file
-- has no such assignment, rather than launching at the wrong scale.
function M.set_scale(root, n)
  local path = M.main_lua(root)

  local data = kwik.fs.read(path)
  if not data then
    return nil, "cannot read " .. path
  end

  local s, e, prefix, digits = data:find("(scale%s*=%s*)(%d+)")
  if not s then
    return nil, string.format(
      "%s has no 'scale = N' assignment, so --scale cannot be applied", path)
  end
  if tonumber(digits) == n then
    return false
  end

  local patched = data:sub(1, s - 1) .. prefix .. tostring(n) .. data:sub(e + 1)
  local _, err = kwik.fs.write(path, patched)
  if err then
    return nil, tostring(err)
  end
  return true
end

-- set_http_server(root, on) -> changed | nil, err
--
-- Patches the FIRST `httpServer = <bool>` in Solar2D/main.lua, which is the
-- editor branch (the template ships the same assignment again under
-- `production`). Like set_scale it is idempotent and refuses a file without the
-- assignment rather than launching a Simulator whose endpoint is silently
-- unreachable (SPEC §8, Q30).
function M.set_http_server(root, on)
  local path = M.main_lua(root)

  local data = kwik.fs.read(path)
  if not data then
    return nil, "cannot read " .. path
  end

  local s, e, prefix, value = data:find("(httpServer%s*=%s*)([%a]+)")
  if not s then
    return nil, string.format(
      "%s has no 'httpServer = <bool>' assignment, so --http-server cannot be applied", path)
  end
  if tostring(on) == value:lower() then
    return false
  end

  local patched = data:sub(1, s - 1) .. prefix .. tostring(on) .. data:sub(e + 1)
  local _, err = kwik.fs.write(path, patched)
  if err then
    return nil, tostring(err)
  end
  return true
end

-- set_refresh(on) -> ok | nil, err
--
-- The script's `defaults write ... -int 1|2`. This is a MACHINE-GLOBAL macOS
-- user default, not a project setting (SPEC.md §8.1).
function M.set_refresh(on)
  if kwik.platform().os ~= "darwin" then
    return nil, "the relaunch-on-refresh setting is macOS-only"
  end

  local value = on and 1 or 2
  local cmd = string.format(
    "defaults write %s %s -int %d", M.DEFAULTS_DOMAIN, M.DEFAULTS_KEY, value)

  local code, _, stderr = shell.run(cmd)
  if code ~= 0 then
    return nil, (stderr ~= "" and stderr or ("defaults write exited " .. code))
  end
  return true
end

-- Windows tools, seen from WSL.
--
-- $PATH is not enough: WSL's `appendWindowsPath` is configurable and this distro
-- does not carry C:\Windows on it, so a bare `taskkill.exe` is "command not
-- found" while the tool sits right there in System32. The directory is derived
-- with `wslpath -u` rather than assumed to be /mnt/c, because the drive's mount
-- point is configurable too, and $PATH is the fallback rather than the default.
local system32_dir = nil
local function system32()
  if system32_dir then
    return system32_dir
  end
  local code, out = shell.run("wslpath -u " .. shell.quote("C:\\Windows\\System32"))
  if code == 0 then
    local dir = tostring(out or ""):gsub("%s+$", "")
    if dir ~= "" and kwik.fs.is_dir(dir) then
      system32_dir = dir
      return dir
    end
  end
  system32_dir = "/mnt/c/Windows/System32"
  return system32_dir
end

-- windows_exe(relpath) -> path | nil. `relpath` is relative to System32, e.g.
-- "taskkill.exe" or "WindowsPowerShell/v1.0/powershell.exe".
local function windows_exe(relpath)
  local path = system32() .. "/" .. relpath
  if kwik.fs.is_file(path) then
    return path
  end
  local name = relpath:match("([^/]+)$")
  return shell.which_path(name)
end

-- stop_windows_simulators(simpath) -> count
--
-- Under WSL the Simulator is a Windows process: `pgrep` cannot see it and `kill`
-- cannot reach it, so the Windows side is asked instead. Windows has no matching on
-- a full command line, so this matches the image name — the same set `--singleton`
-- means on macOS (every running instance of that Simulator), never the book's.
local function stop_windows_simulators(simpath)
  local image = tostring(simpath):match("([^/\\]+)$")
  if not image or image == "" then
    return 0
  end
  local tasklist = windows_exe("tasklist.exe")
  local taskkill = windows_exe("taskkill.exe")
  if not tasklist or not taskkill then
    return 0
  end

  -- Count first: the exit code of taskkill says whether it failed, not how many
  -- it stopped, and its message is localised.
  local _, out = shell.run(shell.quote(tasklist) .. " /FI "
    .. shell.quote("IMAGENAME eq " .. image) .. " /FO CSV /NH")
  local running = 0
  for line in tostring(out or ""):gmatch("[^\r\n]+") do
    if line:find(image, 1, true) then
      running = running + 1
    end
  end
  if running == 0 then
    return 0
  end

  shell.run(shell.quote(taskkill) .. " /F /IM " .. shell.quote(image))
  shell.run("sleep 1")
  return running
end

-- stop_simulators(simpath) -> count
--
-- The script's `--singleton`: find running Simulators by the binary path and
-- kill them, then let the machine settle. Only processes whose command line
-- contains that path match, so nothing else on the machine is touched.
function M.stop_simulators(simpath)
  if kwik.platform().os == "windows" then
    return 0
  end
  if kwik.platform().wsl then
    return stop_windows_simulators(simpath)
  end

  local code, out = shell.run("pgrep -f " .. shell.quote(simpath))
  if code ~= 0 or out == "" then
    return 0
  end

  local pids = {}
  for pid in out:gmatch("%d+") do
    pids[#pids + 1] = pid
  end
  if #pids == 0 then
    return 0
  end

  shell.run("kill " .. table.concat(pids, " "))
  shell.run("sleep 1")
  return #pids
end

-- activate() -> bool. Best effort: the script ignores failures here too.
function M.activate()
  if kwik.platform().wsl then
    -- No osascript under WSL: the Windows analogue is AppActivate through COM,
    -- driven by powershell.exe (interop). Best effort like the macOS path, and
    -- --no-activate skips it.
    local powershell = windows_exe("WindowsPowerShell/v1.0/powershell.exe")
    if not powershell then
      return false
    end
    local ps = shell.quote(powershell) .. " -NoProfile -Command "
      .. shell.quote(
        "$p = Get-Process -Name 'Corona Simulator','Solar2D Simulator' -ErrorAction SilentlyContinue "
          .. "| Select-Object -First 1; "
          .. "if ($p) { (New-Object -ComObject WScript.Shell).AppActivate($p.Id) }"
      )
    return shell.run(ps) == 0
  end

  if kwik.platform().os ~= "darwin" then
    return false
  end

  for _, app in ipairs({ "Corona Simulator", "Solar2D Simulator" }) do
    local script = string.format('tell application %q to activate', app)
    if shell.run("osascript -e " .. shell.quote(script)) == 0 then
      return true
    end
  end
  return false
end

-- open_log(path) -> ok | nil, err
function M.open_log(path)
  if not shell.available("code") then
    return nil, "Visual Studio Code ('code') is not on PATH"
  end
  local code = shell.run("code " .. shell.quote(path))
  if code ~= 0 then
    return nil, "code exited " .. code
  end
  return true
end

return M
