--- font_support.lua
-- INTERNAL: shared machinery for the `kwik font` specs (SPEC.md §27.3).
--
-- Builds two throwaway projects — one whose book resolves, one with two books
-- and no `env.book` so the book does not — and drives `cli.main` with `print`
-- captured. Every fetch here is `--dry-run`: these specs are offline, and the
-- download half (stub server, checksum, skip, `--force`) is covered by
-- `test/go/font_test.go`, which patches the catalog at the stub.

local cli = require("cli")

local M = {}

M.BOOK = "MyBook"

-- A single book plus `env.book`: the default target resolves (SPEC.md §27.3).
M.root = nil
-- Two books and no `env.book`: `resolve_book` refuses, so `fetch` falls back to
-- the script's `Solar2D/fonts`.
M.TWO = nil

local function project(root, books, env_book)
  kwik.fs.write(root .. "/.kwik/project.json", '{"manifestVersion":1,"project":"font"}\n')
  local main = "local env = require(\"env\")\n"
  if env_book then
    main = main .. 'env.book = "' .. env_book .. '"\n'
  end
  kwik.fs.write(root .. "/Solar2D/main.lua", main)
  for _, book in ipairs(books) do
    kwik.fs.write(root .. "/Solar2D/App/" .. book .. "/index.lua",
      "local scenes = {\n}\nreturn scenes\n")
  end
end

function M.prepare()
  local tmp = kwik.env("TMPDIR") or "/tmp"
  M.root = tmp .. "/kwik-lunatest-font"
  M.TWO = tmp .. "/kwik-lunatest-font-two"
  for _, dir in ipairs({ M.root, M.TWO }) do
    if kwik.fs.exists(dir) then
      kwik.fs.rm_rf(dir)
    end
  end
  project(M.root, { M.BOOK }, M.BOOK)
  project(M.TWO, { "a", "b" }, nil)
  _G.KWIK_TEST_CLEANUP = M.cleanup
end

function M.cleanup()
  if kwik.env("KWIK_E2E_KEEP") ~= "1" then
    for _, dir in ipairs({ M.root, M.TWO }) do
      if dir then
        kwik.fs.rm_rf(dir)
      end
    end
  end
  M.root, M.TWO = nil, nil
end

function M.suite(suite)
  suite.suite_setup = M.prepare
end

-- capture(argv) -> joined stdout, exit code. The JSON document goes through
-- `print`, which is a global lookup, so it can be swapped for a test.
function M.capture(argv)
  local out, real_print = {}, print
  print = function(line) out[#out + 1] = tostring(line) end
  local ok, code = pcall(cli.main, argv)
  print = real_print
  if not ok then
    error(code, 0)
  end
  return table.concat(out, "\n"), code
end

return M
