--- asset_support.lua
-- INTERNAL: shared machinery for the `kwik asset` read-only tests (SPEC.md §23,
-- ROADMAP 2.1–2.2).
--
-- The fixture is the checked-in reference book `test/reference-books` (SPEC.md
-- §23.11) — a book (`asset`) whose `assets/model.lua`, page scenes and class
-- files are the desired final shape. Every test runs against a **temp copy**, so
-- the reference stays byte-identical even though `check`/`show`/`list` must
-- never write. The book lives in this repo, so unlike the layer/animation suites
-- these tests need no `kwik5-sample-books` checkout.

local cli = require("cli")

local M = {}

local env_ref = kwik.env("KWIK_REFERENCE_BOOKS")
if env_ref == "" then
  env_ref = nil
end
M.REF = env_ref or ((kwik.env("PWD") or ".") .. "/test/reference-books")

M.BOOK = "asset"
M.reason = nil
M.ready = false
M.root = nil

-- ---------------------------------------------------------------------------
-- paths and io
-- ---------------------------------------------------------------------------

function M.app(book)
  return M.root .. "/Solar2D/App/" .. (book or M.BOOK)
end

function M.assets(book)
  return M.app(book) .. "/assets"
end

function M.model_path(book)
  return M.assets(book) .. "/model.lua"
end

function M.scene_path(page, book)
  return M.app(book) .. "/" .. page .. ".lua"
end

function M.read(path)
  return kwik.fs.read(path)
end

function M.write(path, data)
  kwik.fs.write(path, data)
end

function M.exists(path)
  return kwik.fs.exists(path)
end

function M.rm(path)
  kwik.fs.rm_rf(path)
end

function M.run(argv)
  return cli.main(argv)
end

-- json(argv) -> exit code, decoded payload. The CLI's `--json` goes through
-- `print`, a global lookup, so it can be swapped for a test; `--json` is added
-- when the caller did not pass it.
function M.json(argv)
  local passed = {}
  local has_json = false
  for _, a in ipairs(argv) do
    if a == "--json" then
      has_json = true
    end
    passed[#passed + 1] = a
  end
  if not has_json then
    passed[#passed + 1] = "--json"
  end

  local out = {}
  local real = print
  print = function(s)
    out[#out + 1] = s
  end
  local ok, code = pcall(function()
    return M.run(passed)
  end)
  print = real
  if not ok then
    error(code, 0)
  end
  return code, kwik.json_decode(table.concat(out, "\n"))
end

-- ---------------------------------------------------------------------------
-- the fixture
-- ---------------------------------------------------------------------------

local function copy_reference()
  local tmp = kwik.env("TMPDIR") or "/tmp"
  M.root = tmp .. "/kwik-lunatest-asset"
  kwik.fs.rm_rf(M.root)
  kwik.fs.mkdir(M.root)
  kwik.fs.copy_tree(M.REF, M.root)
end

function M.prepare()
  if M.ready or M.reason then
    return
  end
  if not kwik.fs.is_dir(M.REF) then
    M.reason = "reference book not found: " .. M.REF .. " (set KWIK_REFERENCE_BOOKS)"
    return
  end
  copy_reference()
  M.ready = true
  _G.KWIK_TEST_CLEANUP = M.cleanup
end

function M.cleanup()
  if M.root and kwik.env("KWIK_E2E_KEEP") ~= "1" then
    kwik.fs.rm_rf(M.root)
  end
  M.root = nil
end

function M.need()
  if not M.ready then
    lunatest.skip(M.reason or "the reference book is not available")
  end
end

function M.suite(suite)
  if kwik.fs.is_dir(M.REF) then
    suite.suite_setup = M.prepare
  else
    suite.test_reference_book_is_available = function()
      lunatest.skip("reference book not found: " .. M.REF .. " (set KWIK_REFERENCE_BOOKS)")
    end
  end
end

-- reset() -> a fresh copy of the reference book, so a test that edits it does
-- not leak into the next one.
function M.reset()
  M.need()
  copy_reference()
end

-- ---------------------------------------------------------------------------
-- helpers
-- ---------------------------------------------------------------------------

-- show/list/check(argv…) -> exit code, running the real command on the copy.
function M.cmd(...)
  local argv = { "asset" }
  for _, a in ipairs({ ... }) do
    argv[#argv + 1] = a
  end
  argv[#argv + 1] = "--project"
  argv[#argv + 1] = M.root
  return M.run(argv)
end

-- keys(obj, section) -> the keys of one model section, from `show --json`
function M.keys(obj, section)
  for _, s in ipairs(obj.sections) do
    if s.name == section then
      local out = {}
      for _, entry in ipairs(s.entries) do
        out[#out + 1] = entry.key
      end
      return out
    end
  end
  return {}
end

-- files(obj) -> every file in a `list --json` payload, as `{ key = item }`
function M.files(obj)
  local out = {}
  for _, group in ipairs(obj.folders) do
    for _, file in ipairs(group.files) do
      out[file.key] = file
    end
  end
  return out
end

function M.sorted(t)
  local out = {}
  for _, v in ipairs(t) do
    out[#out + 1] = v
  end
  table.sort(out)
  return out
end

return M
