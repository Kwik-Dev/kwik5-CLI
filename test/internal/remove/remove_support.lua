--- remove_support.lua
-- INTERNAL: shared machinery for the page/book remove tests (SPEC.md §20.3).
--
-- Builds one throwaway project — a manifest, a `main.lua` selecting bookA/page1,
-- two books (bookA with two pages and their page-owned files, bookB with one
-- page) and each book's `index.lua` — so `kwik page remove` and `kwik book
-- remove` have somewhere to work. It needs no plugin tree and no reference
-- checkout, so unlike the layer suites these never skip.

local cli = require("cli")

local M = {}

M.BOOK = "bookA"
M.OTHER = "bookB"
M.PAGE = "page1"
M.PAGE2 = "page2"
M.OTHER_PAGE = "pageB"

M.root = nil
M.ready = false

local SCENE = [[local sceneName = ...
--
local scene = require('controller.scene').new(sceneName, {
    components = {
      layers = { { bg={} } },
      audios = { },
      groups = { },
      timers = { },
      variables = { },
      page = { }
    },
    commands = { },
    onInit = function(scene) print("onInit") end
})
--
return scene
]]

-- ---------------------------------------------------------------------------
-- paths and io
-- ---------------------------------------------------------------------------

function M.app()
  return M.root .. "/Solar2D/App"
end

function M.book_dir(book)
  return M.app() .. "/" .. (book or M.BOOK)
end

function M.scene_path(book, page)
  return M.book_dir(book) .. "/" .. page .. ".lua"
end

function M.index_path(book)
  return M.book_dir(book) .. "/index.lua"
end

function M.main_path()
  return M.root .. "/Solar2D/main.lua"
end

-- scene_text() -> a scene the CLI can read (its `layers = { … }` list exists).
function M.scene_text()
  return SCENE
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
-- the project
-- ---------------------------------------------------------------------------

local function index_text(pages)
  local lines = { "local scenes = {" }
  for _, p in ipairs(pages) do
    lines[#lines + 1] = '  "' .. p .. '",'
  end
  lines[#lines + 1] = "}"
  lines[#lines + 1] = "return scenes"
  return table.concat(lines, "\n") .. "\n"
end

local function page_files(book, page)
  local dir = M.book_dir(book)
  kwik.fs.write(dir .. "/components/" .. page .. "/layers/bg.lua", "local M = {}\nreturn M\n")
  kwik.fs.write(dir .. "/commands/" .. page .. "/actWitch.lua", "local M = {}\nreturn M\n")
  kwik.fs.write(dir .. "/models/" .. page .. "/commands/actWitch.json", "{}\n")
  kwik.fs.write(dir .. "/assets/images/" .. page .. "/bg.png", "png\n")
end

function M.build()
  if M.root then
    kwik.fs.rm_rf(M.root)
  else
    local tmp = kwik.env("TMPDIR") or "/tmp"
    M.root = tmp .. "/kwik-lunatest-remove"
  end
  local root = M.root

  kwik.fs.write(root .. "/.kwik/project.json", '{"manifestVersion":1,"project":"remove"}\n')
  kwik.fs.write(root .. "/Solar2D/main.lua",
    'local env = require("env")\nenv.book = "' .. M.BOOK .. '"\nenv.page = "' .. M.PAGE .. '"\n')

  kwik.fs.write(M.index_path(M.BOOK), index_text({ M.PAGE, M.PAGE2 }))
  kwik.fs.write(M.scene_path(M.BOOK, M.PAGE), SCENE)
  kwik.fs.write(M.scene_path(M.BOOK, M.PAGE2), SCENE)
  page_files(M.BOOK, M.PAGE)
  page_files(M.BOOK, M.PAGE2)

  kwik.fs.write(M.index_path(M.OTHER), index_text({ M.OTHER_PAGE }))
  kwik.fs.write(M.scene_path(M.OTHER, M.OTHER_PAGE), SCENE)
end

function M.prepare()
  if M.ready then
    return
  end
  M.build()
  M.ready = true
  _G.KWIK_TEST_CLEANUP = M.cleanup
end

function M.cleanup()
  if M.root and kwik.env("KWIK_E2E_KEEP") ~= "1" then
    kwik.fs.rm_rf(M.root)
  end
  M.root = nil
end

function M.suite(suite)
  suite.suite_setup = M.prepare
end

-- reset() -> a fresh project, so tests do not leak into each other.
function M.reset()
  M.build()
end

return M
