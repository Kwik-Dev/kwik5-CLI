--- book_support.lua
-- INTERNAL: a throwaway project for the `kwik book` specs.
--
-- `book set` refuses to write outside a project (the same guard every book
-- subcommand has), so the specs need a manifest, a main.lua and one book with two
-- pages. Nothing here is downloaded: `list_pages` reads index.lua and the
-- components/ directory, and this writes both halves.

local cli = require("cli")

local M = {}

M.root = nil

function M.prepare()
  local tmp = kwik.env("TMPDIR") or "/tmp"
  M.root = tmp .. "/kwik-lunatest-book"
  kwik.exec("rm -rf '" .. M.root .. "'")
  kwik.fs.mkdir(M.root .. "/.kwik")
  kwik.fs.mkdir(M.root .. "/Solar2D/App/MyBook")
  kwik.fs.write(M.root .. "/.kwik/project.json", '{"manifestVersion":1,"project":"MyBook"}\n')
  kwik.fs.write(M.root .. "/Solar2D/main.lua",
    'local env = require("env")\nenv.book = "MyBook"\nenv.page = "p1"\n')
  kwik.fs.write(M.root .. "/Solar2D/App/MyBook/index.lua",
    'local scenes = {\n  "p1",\n  "p2",\n}\nreturn scenes\n')
end

function M.suite(suite)
  suite.suite_setup = M.prepare
end

function M.capture(argv)
  local out, real_print = {}, print
  print = function(line) out[#out + 1] = tostring(line) end
  local ok, code = pcall(cli.main, argv)
  print = real_print
  if not ok then error(code, 0) end
  return table.concat(out, "\n"), code
end

-- run(argv) with the project root appended as `--project`.
function M.run(argv)
  local full = {}
  for _, a in ipairs(argv) do full[#full + 1] = a end
  full[#full + 1] = "--project"
  full[#full + 1] = M.root
  return M.capture(full)
end

function M.exists(relative)
  return kwik.fs.exists(M.root .. "/" .. relative)
end

function M.read(relative)
  return kwik.fs.read(M.root .. "/" .. relative)
end

return M
