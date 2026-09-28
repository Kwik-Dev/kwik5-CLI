-- lib.project — the .kwik/project.json manifest.
--
-- The manifest is mandatory (SPEC.md D-I): it is what makes a directory a kwik
-- project, and what update/doctor/run rely on being deterministic.

local log = require("lib.log")

local M = {}

M.FILE = ".kwik/project.json"
M.MANIFEST_VERSION = 1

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
    log.failure(
      9,
      string.format("%s is not a kwik project", root),
      hint or ("create one with: kwik new " .. root)
    )
  end
  return manifest
end

function M.stamp()
  return os.date("!%Y-%m-%dT%H:%M:%SZ")
end

return M
