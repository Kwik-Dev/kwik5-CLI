-- lib.project — the .kwik/project.json manifest.
--
-- The manifest is mandatory (SPEC.md D-I): it is what makes a directory a kwik
-- project, and what update/doctor/run rely on being deterministic.

local log = require("lib.log")

local M = {}

M.FILE = ".kwik/project.json"
M.MANIFEST_VERSION = 1

-- Logs live inside the project so an agent can find them without being told,
-- at a fixed path rather than a timestamped one. `kwik run` truncates it.
M.LOG_DIR = ".kwik/logs"
M.LOG_FILE = ".kwik/logs/simulator.log"

-- The Photoshop exporter bundle is ~25 MiB: gitignored so `kwik new`'s initial
-- commit does not carry it and a later `kwik update --exporter` cannot dirty the
-- tree (ISSUES #16). The manifest stays tracked; only the binary bundle is out.
M.EXPORTER_IGNORE = "UXP/*.ccx"
M.LOG_IGNORE = M.LOG_DIR .. "/"
-- The exporter mailbox: written by the CLI and the panel, never source.
M.MAILBOX_IGNORE = ".kwik/exporter/"

function M.manifest_path(root)
  return root .. "/" .. M.FILE
end

-- load(root) -> manifest | nil, err
function M.load(root)
  local data, err = kwik.fs.read(M.manifest_path(root))
  if not data then
    return nil, tostring(err)
  end
  local obj, derr = kwik.json_decode(data)
  if not obj then
    return nil, tostring(derr)
  end
  return obj
end

function M.save(root, manifest)
  local encoded, err = kwik.json_encode(manifest)
  if not encoded then
    log.failure(10, "cannot encode manifest: " .. tostring(err))
  end
  local _, werr = kwik.fs.write(M.manifest_path(root), encoded .. "\n")
  if werr then
    log.failure(10, "cannot write manifest: " .. tostring(werr))
  end
end

-- require_project(root) -> manifest, or exit 9 (SPEC.md §11, D-I).
function M.require_project(root, hint)
  local manifest, err = M.load(root)
  if not manifest then
    -- `kwik new .` is not a usable command, so the current directory gets the
    -- generic hint rather than interpolating the resolved root (ISSUES #11).
    local default
    if root == "." or root == "./" or root == "" then
      default = "create one with: kwik new <name>"
    else
      default = "create one with: kwik new " .. root
    end
    log.failure(9, string.format("%s is not a kwik project", root), hint or default)
  end
  return manifest
end

function M.stamp()
  return os.date("!%Y-%m-%dT%H:%M:%SZ")
end

-- log_path(root) -> the fixed path `kwik run` writes the Simulator's output to.
function M.log_path(root)
  return root .. "/" .. M.LOG_FILE
end

-- ensure_gitignored(root, entry) adds entry to the project's .gitignore if it is
-- not already listed, so `kwik run` leaving a log behind does not dirty the tree
-- (SPEC.md §18.2). Returns true when the file was changed.
function M.ensure_gitignored(root, entry)
  local path = root .. "/.gitignore"
  local data = kwik.fs.read(path)

  if data == nil then
    kwik.fs.write(path, entry .. "\n")
    return true
  end

  for line in data:gmatch("[^\n]+") do
    if line == entry then
      return false
    end
  end

  if data ~= "" and data:sub(-1) ~= "\n" then
    data = data .. "\n"
  end
  kwik.fs.write(path, data .. entry .. "\n")
  return true
end

return M
