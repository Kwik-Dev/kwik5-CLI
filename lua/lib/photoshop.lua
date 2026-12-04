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

-- Under WSL the question goes to Windows' tasklist, which filters on the image
-- name instead of a command line, so the needle has to be the .exe.
M.PROCESS_WSL = "Photoshop.exe"

-- ---------------------------------------------------------------------------
-- discovery
-- ---------------------------------------------------------------------------

-- candidates() -> ordered platform defaults (newest first)
function M.candidates()
  return kwik.photoshop_candidates()
end

-- resolve(explicit, remembered) -> path | nil, source
--
-- explicit (a flag) beats the env var beats the path remembered in the project
-- manifest beats the platform candidates. `source` is the same vocabulary
-- lib/sim uses, and it decides what is written back: `--path` and
-- KWIK_PHOTOSHOP_PATH are per-invocation choices, so they must not become the
-- project's default (the rule `--solar2d` follows, SPEC §8).
--
-- Only a remembered path is checked for existence: it may have been uninstalled
-- since, and falling through to the candidates is better than failing a launch.
function M.resolve(explicit, remembered)
  if explicit and explicit ~= "" then
    return explicit, "--path"
  end
  local from_env = kwik.env(M.ENV)
  if from_env and from_env ~= "" then
    return from_env, M.ENV
  end
  if remembered and remembered ~= "" and kwik.fs.exists(remembered) then
    return remembered, "manifest"
  end
  local list = M.candidates()
  for _, path in ipairs(list or {}) do
    if kwik.fs.exists(path) then
      return path, "default"
    end
  end
  return nil, "not found"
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

-- rememberable(source) -> bool. Only a path that discovery found is written back
-- to the project manifest: `--path` and KWIK_PHOTOSHOP_PATH are per-invocation
-- choices, and turning one of them into the project's default is how a project
-- ends up launching the wrong program forever. The same rule `--solar2d` follows
-- (SPEC §8).
function M.rememberable(source)
  return source == "default" or source == "manifest"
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
  if kwik.platform().wsl then
    return kwik.app_running(M.PROCESS_WSL)
  end
  return kwik.app_running(M.PROCESS)
end

-- launch(path) -> ok, err
--
-- macOS opens the .app bundle; Windows starts the executable, and so does WSL —
-- the .exe is on /mnt/c and interop runs it, so there is nothing to translate and
-- it is the *Windows* Photoshop that starts, which is the only one that can load
-- the panel. Detached, so the CLI does not wait for Photoshop to quit (SPEC §8
-- `--follow` is the Simulator's business, not Photoshop's).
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
  if platform.wsl then
    -- A Windows program launched from inside the distro inherits a UNC working
    -- directory it cannot use ("UNC paths are not supported"), so start it on
    -- its own drive.
    local drive = path:match("^(/mnt/[a-z])/")
    return shell.spawn(shell.quote(path), drive and { cwd = drive } or nil)
  end
  return nil, "Photoshop is not supported on " .. tostring(platform.os) .. " (SPEC.md §12)"
end

return M
