-- lib.photoshop — finding, detecting and launching Adobe Photoshop (SPEC.md §28).
--
-- The same shape as lib/sim.lua for the Solar2D Simulator: an explicit path wins,
-- then the remembered one, then the platform candidates from the host. The host
-- owns the candidate list (host/photoshop.go) because it is platform knowledge;
-- everything user-facing lives here.

local M = {}

M.ENV = "KWIK_PHOTOSHOP_PATH"

-- What the process check looks for. Photoshop's executable path carries the
-- version, but the process name does not, so this is deliberately loose.
M.PROCESS = "Adobe Photoshop"

-- ---------------------------------------------------------------------------
-- discovery
-- ---------------------------------------------------------------------------

-- candidates() -> ordered platform defaults (newest first)
function M.candidates()
  return kwik.photoshop_candidates()
end

-- resolve(explicit, remembered) -> path | nil
--
-- explicit (a flag) beats the env var beats the path remembered in the project
-- manifest beats the platform candidates.
function M.resolve(explicit, remembered)
  if explicit and explicit ~= "" then
    return explicit
  end
  local from_env = kwik.env(M.ENV)
  if from_env and from_env ~= "" then
    return from_env
  end
  if remembered and remembered ~= "" then
    return remembered
  end
  local list = M.candidates()
  for _, path in ipairs(list or {}) do
    if kwik.fs.exists(path) then
      return path
    end
  end
  return nil
end

-- hint() -> the "set one of these" line printed when nothing is found.
function M.hint()
  local lines = {
    "set " .. M.ENV .. ", pass --path <Photoshop.app>, or install Photoshop in:",
  }
  for _, path in ipairs(M.candidates() or {}) do
    lines[#lines + 1] = "    " .. path
  end
  return table.concat(lines, "\n")
end

-- name(path) -> a short label for messages ("Adobe Photoshop 2025")
function M.name(path)
  if not path or path == "" then
    return "Photoshop"
  end
  local base = path:gsub("/+$", "")
  base = base:match("([^/\\]+)$") or base
  return (base:gsub("%.app$", ""))
end

-- ---------------------------------------------------------------------------
-- process and launch
-- ---------------------------------------------------------------------------

-- running() -> bool. Whether the process is up is the CLI's business only when
-- a command needs it; `kwik exporter status` reports it, nothing requires it.
function M.running()
  return kwik.app_running(M.PROCESS)
end

-- launch(path) -> ok, err
--
-- macOS opens the .app bundle; Windows starts the executable. Detached, so the
-- CLI does not wait for Photoshop to quit (SPEC §8 `--follow` is the Simulator's
-- business, not Photoshop's).
function M.launch(path)
  local shell = require("lib.shell")
  local platform = kwik.platform()
  if platform.os == "darwin" then
    local code, _, stderr = shell.run("open -a " .. shell.quote(path))
    if code ~= 0 then
      return nil, stderr
    end
    return true
  end
  if platform.os == "windows" then
    return shell.spawn(shell.quote(path))
  end
  return nil, "Photoshop is not supported on " .. tostring(platform.os) .. " (SPEC.md §12)"
end

return M
