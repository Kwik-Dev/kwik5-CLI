-- lib/assembly — the journal that lets a seal say *how* an artifact was made.
--
-- A provenance document is only as useful as its `derived_from` edges: without them a book is a
-- bag of hashes, and nobody can tell a page the pipeline rendered from one the author pasted in.
-- The edges are recorded here, by the commands that do the work, because only they know:
--
--   * what produced the file (`tool.name`), and the digest of the exact bytes of that tool —
--     `kwik` runs the toolchain scripts it ships (D19), so this is a real digest and not a claim;
--   * what it was produced from (`derived_from`: the sha256 of each source artifact).
--
-- The journal lives in the project (`book.assembly.json`) and is *input* to
-- `kwik provenance build`, never a substitute for it: `build` re-hashes the tree and only keeps an
-- edge whose subject still matches, so a page touched up after assembly loses its graph instead of
-- keeping a stale one.

local M = {}

M.PATH = "book.assembly.json"

local function path_of(root)
  return (root:gsub("/+$", "")) .. "/" .. M.PATH
end

-- load(root) -> { [role] = entry }
function M.load(root)
  local path = path_of(root)
  if not kwik.fs.exists(path) then return {} end
  local raw = kwik.fs.read(path)
  local decoded = raw and kwik.json_decode(raw)
  if type(decoded) ~= "table" or type(decoded.records) ~= "table" then return {} end
  local by_role = {}
  for _, entry in ipairs(decoded.records) do
    if type(entry) == "table" and type(entry.role) == "string" then by_role[entry.role] = entry end
  end
  return by_role
end

-- record(root, entry) -> true | nil, err
-- entry: { role, sha256, tool = {name, version, sha256}, derived_from = {digest, ...} }
function M.record(root, entry)
  if type(entry) ~= "table" or type(entry.role) ~= "string" then
    return nil, "an assembly record needs a role"
  end
  local by_role = M.load(root)
  by_role[entry.role] = {
    role = entry.role,
    sha256 = entry.sha256,
    tool = entry.tool,
    derived_from = entry.derived_from or {},
    recorded_at = os.date("!%Y-%m-%dT%H:%M:%SZ"),
  }

  local roles = {}
  for role in pairs(by_role) do roles[#roles + 1] = role end
  table.sort(roles)
  local records = {}
  for _, role in ipairs(roles) do records[#records + 1] = by_role[role] end

  local encoded = kwik.json_encode({ v = 1, records = records })
  if not encoded then return nil, "cannot encode the journal" end
  return kwik.fs.write(path_of(root), encoded .. "\n")
end

-- tool_digest(bundled_name) -> { name, version, sha256 } | nil
-- The digest of the bytes `kwik` actually runs, from its own bundle — the D19 promise that the
-- tool is versioned with the CLI, made checkable.
function M.tool_digest(bundled_name)
  local content = kwik.resource.read(bundled_name)
  if not content then return nil end
  return {
    name = bundled_name,
    version = kwik.host_version(),
    sha256 = kwik.crypto.sha256(content),
  }
end

return M
