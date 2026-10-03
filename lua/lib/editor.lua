-- lib.editor — the book-development workflow behind `kwik run --editor`.
--
-- Mirrors kwik5-sample-books/Scripts/startSolar2D.command so the CLI does not
-- invent a second way to run a book in the Kwik editor. SPEC.md §8.1 has the
-- clause-by-clause mapping and lists the deliberate deviations.

local shell = require("lib.shell")

local M = {}

M.DEFAULTS_DOMAIN = "com.coronalabs.Corona_Simulator"
M.DEFAULTS_KEY = "relaunchSimulatorOptionForResourceChangeNotification"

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

-- stop_simulators(simpath) -> count
--
-- The script's `--singleton`: find running Simulators by the binary path and
-- kill them, then let the machine settle. Only processes whose command line
-- contains that path match, so nothing else on the machine is touched.
function M.stop_simulators(simpath)
  if kwik.platform().os == "windows" then
    return 0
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
