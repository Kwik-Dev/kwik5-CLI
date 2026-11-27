-- lib.project — the .kwik/project.json manifest.
--
-- The manifest is mandatory (SPEC.md D-I): it is what makes a directory a kwik
-- project, and what update/doctor/run rely on being deterministic.

local log = require("lib.log")

local M = {}

M.FILE = ".kwik/project.json"

--: The shape this CLI writes (docs/ci-and-deploy.md §9.6.3 in kwik5-siteground):
--: one pin per release channel instead of one `plugin` record and an unpinned
--: exporter URL. A v1 file is migrated on **read**, because `.kwik/project.json`
--: is committed inside each project's own repository and there is no upgrade step
--: a user runs — every project on disk is v1 today.
M.MANIFEST_VERSION = 2

--: The oldest shape this CLI can upgrade. Kept as a constant so `doctor` can say
--: what it is looking at without duplicating the number.
M.MIGRATABLE = 1

--: `__`-prefixed keys are bookkeeping that must never reach the file.
local INTERNAL_PREFIX = "__"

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

-- migrate(manifest) -> manifest, migrated
--
-- v1 -> v2, in memory, on every read. What it does, and what it deliberately does
-- not do:
--
--   cli      "0.1.0"            becomes { version = "0.1.0" }
--   plugin   { source, tag }    becomes { repo, tag, digest } — `source` was the
--                               template repository, because the template
--                               published the tarball before the split
--   template { repo, ref, commit } is left alone: v1 never recorded a tag, so the
--                               commit **is** the pin (§9.6.3)
--   exporter absent             is synthesised as { repo = <template>, tag =
--                               <plugin tag>, legacy = true } with no digest. The
--                               `.ccx` really was an asset of that same template
--                               release, but nothing verified it, so it says so
--                               until the next `kwik update` replaces it.
--
-- `exporter.file` and every other key survive untouched: `kwik update` needs the
-- file it already installed, and dropping a key during an upgrade is how a pin
-- gets lost.
function M.migrate(manifest)
  local from = tonumber(manifest.manifestVersion) or 0

  if from > M.MANIFEST_VERSION then
    -- A newer CLI wrote this. Guessing at fields it does not understand is how a
    -- project silently loses a pin, so this is a refusal with a remedy.
    log.failure(9, string.format(
      "this project's manifest is version %d and this kwik understands %d",
      from, M.MANIFEST_VERSION), "upgrade the CLI: kwik update")
  end
  if from >= M.MANIFEST_VERSION then
    return manifest, false
  end

  local out = {}
  for key, value in pairs(manifest) do
    out[key] = value
  end

  if type(out.cli) == "string" then
    out.cli = { version = out.cli }
  end

  if type(out.plugin) == "table" then
    if out.plugin.repo == nil and out.plugin.source ~= nil then
      out.plugin.repo = out.plugin.source
    end
    out.plugin.source = nil
  end

  if type(out.exporter) ~= "table" or out.exporter.repo == nil then
    local tag = type(out.plugin) == "table" and out.plugin.tag or nil
    local repo = type(out.template) == "table" and out.template.repo or nil
    local exporter = type(out.exporter) == "table" and out.exporter or {}
    exporter.repo = exporter.repo or repo
    exporter.tag = exporter.tag or tag
    exporter.legacy = true
    out.exporter = exporter
  end

  out.manifestVersion = M.MANIFEST_VERSION
  out[INTERNAL_PREFIX .. "migrated"] = from
  return out, true
end

-- load(root) -> manifest | nil, err
--
-- Migrated on read, never written here: `kwik run`, `kwik doctor` and `kwik
-- version` must not dirty a tracked file just by looking at it. The v2 shape is
-- persisted by the next command that legitimately writes the manifest.
function M.load(root)
  local data, err = kwik.fs.read(M.manifest_path(root))
  if not data then
    return nil, tostring(err)
  end
  local obj, derr = kwik.json_decode(data)
  if not obj then
    return nil, tostring(derr)
  end
  -- `migrate` returns (manifest, migrated); a caller only ever wants the first,
  -- and the second value of `load` is the error.
  local migrated = M.migrate(obj)
  return migrated
end

-- was_migrated(manifest) -> the version it came from, or nil when it was current.
function M.was_migrated(manifest)
  return manifest and manifest[INTERNAL_PREFIX .. "migrated"] or nil
end

function M.save(root, manifest)
  -- Strip bookkeeping and stamp the shape and the time in one place, so no
  -- caller can write a file that a later CLI has to guess about.
  local out = {}
  for key, value in pairs(manifest) do
    if type(key) ~= "string" or key:sub(1, #INTERNAL_PREFIX) ~= INTERNAL_PREFIX then
      out[key] = value
    end
  end
  out.manifestVersion = M.MANIFEST_VERSION
  out.updatedAt = M.stamp()

  local encoded, err = kwik.json_encode(out)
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
