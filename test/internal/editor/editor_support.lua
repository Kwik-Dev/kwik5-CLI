--- editor_support.lua
-- INTERNAL: shared machinery for the editor controller specs (docs/EDITOR.md §4,
-- docs/EDITOR-TESTING.md §2.1/§2.2).
--
-- Builds throwaway projects directly — no reference checkout and no plugin
-- templates — so the controller specs are offline and fixture-free. The verbs
-- that render from a plugin template (`layer add`, `command add|set`, `asset
-- link` on a missing class file) are therefore exercised at their validation
-- seams only; the full per-command matrix against the reference checkout is the
-- L0 job described in docs/EDITOR-TESTING.md §3.
--
-- The fixture is not a runnable book: it is a book whose scenes, layer files,
-- command files and `assets/model.lua` are exactly what the CLI's offline
-- readers (`lib.scene`, `lib.layer_ops`, `lib.command_ops`, `lib.asset`) parse.
-- The asset files themselves are placeholders — nothing here decodes them.

local cli = require("cli")
local Editor = require("lib.editor_controller")

local M = {}

M.BOOK = "B"
M.PAGE = "page1"

local roots = {}
M.root = nil

-- ---------------------------------------------------------------------------
-- the project
-- ---------------------------------------------------------------------------

local INDEX = [[local scenes = {
  "page1",
  "page2",
}
return scenes
]]

local PAGE1 = [[local sceneName = ...
--
local scene = require('controller.scene').new(sceneName, {
    components = {
      layers = {
        { bg={} },
        { readMe = {
          { en = { class= { "button" } } }
        } },
        { hero = { class= { "video" } } }
      },
      audios = { },
      groups = { },
      timers = { },
      variables = { },
      page = { }
    },
    commands = { "onTap" },
    onInit = function(scene) end
})
--
return scene
]]

local PAGE2 = [[local sceneName = ...
--
local scene = require('controller.scene').new(sceneName, {
    components = {
      layers = {
        { bg={} }
      },
      page = { }
    },
    commands = { },
    onInit = function(scene) end
})
--
return scene
]]

local LAYER = [[local M = {
  x = 320,
  y = 240,
  width = 200,
  height = 120,
}
--
return M
]]

local VIDEO_CLASS = [[local parent,root, M = newModule(...)
local layerMod = require(M.layerMod)
--
M.properties = {
  filename = "",
  folder = "videos",
}
--
M.actions = {
  onTap = "onTap",
}
--
return M
]]

local NESTED_INDEX = [[local parent,root, M = newModule(...)
local layerMod = require(M.layerMod)
--
return M
]]

local MODEL = [[local M = {
  images = {
    {
      name = "bg.png",
      path = "images/page1",
    },
  },
  videos = {
    {
      name = "intro.mp4",
      path = "videos",
      links = {
        { page = "page1", layers = { "hero" } },
      },
    },
  },
}
return M
]]

local function write(root, path, content)
  kwik.fs.write(root .. "/" .. path, content)
end

-- build_tree(root, book) writes every file of the fixture.
local function build_tree(root, book)
  write(root, ".kwik/project.json", '{"manifestVersion":1,"project":"editor"}\n')
  write(root, "Solar2D/main.lua",
    'local env = require("env")\nenv.book = "' .. book .. '"\nenv.page = "' .. M.PAGE .. '"\n')

  local app = "Solar2D/App/" .. book
  write(root, app .. "/index.lua", INDEX)
  write(root, app .. "/page1.lua", PAGE1)
  write(root, app .. "/page2.lua", PAGE2)

  local layers = app .. "/components/page1/layers"
  write(root, layers .. "/bg.lua", LAYER)
  write(root, layers .. "/hero.lua", LAYER)
  write(root, layers .. "/hero_video.lua", VIDEO_CLASS)
  write(root, layers .. "/readMe/index.lua", NESTED_INDEX)
  write(root, layers .. "/readMe/en.lua", LAYER)
  write(root, app .. "/components/page2/layers/bg.lua", LAYER)

  write(root, app .. "/commands/page1/onTap.lua", "local M = {}\nreturn M\n")
  write(root, app .. "/models/page1/commands/onTap.json", '{"name":"onTap","actions":[]}\n')

  write(root, app .. "/assets/model.lua", MODEL)
  write(root, app .. "/assets/images/page1/bg.png", "png\n")
  write(root, app .. "/assets/videos/intro.mp4", "mp4\n")
end

-- path(name) -> the scratch root's path (not created)
function M.path(name)
  return (kwik.env("TMPDIR") or "/tmp") .. "/kwik-lunatest-editor-" .. name
end

-- build(name[, book]) -> root — a scratch project, rebuilt from scratch
function M.build(name, book)
  local root = M.path(name)
  if kwik.fs.exists(root) then
    kwik.fs.rm_rf(root)
  end
  build_tree(root, book or M.BOOK)
  roots[#roots + 1] = root
  return root
end

function M.prepare()
  M.root = M.build("default")
  _G.KWIK_TEST_CLEANUP = M.cleanup
end

function M.cleanup()
  if kwik.env("KWIK_E2E_KEEP") == "1" then
    return
  end
  for _, root in ipairs(roots) do
    kwik.fs.rm_rf(root)
  end
  roots = {}
  M.root = nil
end

-- suite(suite) — the suite_setup every editor suite uses
function M.suite(suite)
  suite.suite_setup = M.prepare
end

-- reset() — the default project back to its built state
function M.reset()
  if not M.root then
    return M.build("default")
  end
  kwik.fs.rm_rf(M.root)
  build_tree(M.root, M.BOOK)
  return M.root
end

function M.app(book)
  return (M.root or "") .. "/Solar2D/App/" .. (book or M.BOOK)
end

function M.scene_path(page)
  return M.app() .. "/" .. (page or M.PAGE) .. ".lua"
end

function M.layer_path(name, page)
  return M.app() .. "/components/" .. (page or M.PAGE) .. "/layers/" .. name .. ".lua"
end

function M.model_path()
  return M.app() .. "/assets/model.lua"
end

-- ---------------------------------------------------------------------------
-- driving the controller and the CLI
-- ---------------------------------------------------------------------------

function M.controller(root)
  return Editor.attach{ project = root or M.root }
end

function M.dispatch(cmd, root)
  return M.controller(root):dispatch(cmd)
end

-- expect(code, fn) -> the raised error table; asserts its code (SPEC.md §13)
function M.expect(code, fn)
  local ok, err = pcall(fn)
  if ok then
    error("expected a failure with code " .. tostring(code) .. ", but the call returned", 0)
  end
  if type(err) ~= "table" or not err.kwikError then
    error("expected a structured failure (log.failure), got: " .. tostring(err), 0)
  end
  lunatest.assert_equal(code, err.code, "failure code")
  lunatest.assert_equal("string", type(err.message), "failure message")
  return err
end

-- serialize(root) -> { [path relative to root] = content }: the whole tree, so
-- a write assertion fails on an unexpected extra file too.
function M.serialize(root)
  root = root or M.root
  local out = {}
  local function walk(dir)
    for _, name in ipairs(kwik.fs.list(dir) or {}) do
      local path = dir .. "/" .. name
      if kwik.fs.is_dir(path) then
        walk(path)
      else
        out[path:sub(#root + 2)] = kwik.fs.read(path)
      end
    end
  end
  walk(root)
  return out
end

-- same_tree(a, b) -> bool, description
function M.same_tree(a, b)
  for path, content in pairs(a) do
    if b[path] ~= content then
      return false, path .. " differs"
    end
  end
  for path in pairs(b) do
    if a[path] == nil then
      return false, path .. " was created"
    end
  end
  return true, "identical"
end

-- rebase(text, from_root, to_root) -> the same text with one project root
-- spelled as another, so two copies of the fixture can be compared
function M.rebase(text, from_root, to_root)
  local from = from_root:gsub("([^%w])", "%%%1")
  return (text:gsub(from, (to_root:gsub("%%", "%%%%"))))
end

-- refused_url() -> "http://127.0.0.1:<port>", a base the suite knows nothing answers on
--
-- The live rows are asserted by their *transport* answer ("cannot reach", exit 4), so the
-- suite must not be reachable. The default base is 127.0.0.1:9090 — the Simulator's HTTP
-- server — and a developer with `kwik run` in another window makes every one of those
-- assertions answer something else: the expected 4 becomes the endpoint's rejection (3)
-- and the spec fails for a reason that has nothing to do with the code. So the suite picks
-- a port itself and proves nothing is listening before it hands it to the CLI.
local refused
function M.refused_url()
  if refused then
    return refused
  end
  local http = require("lib.http")
  math.randomseed(os.time() + math.floor(os.clock() * 1e6))
  for _ = 1, 64 do
    local port = math.random(49152, 65535)
    local url = "http://127.0.0.1:" .. port
    -- a live listener answers (any status); a closed port refuses, which is what we want
    local response = http.request("GET", url .. "/", { timeout = 1 })
    if response == nil then
      refused = url
      return refused
    end
  end
  error("could not find a closed port for the editor suite's endpoint", 0)
end

-- cli(argv) -> exit code, stdout (the CLI's `print` output, captured)
function M.cli(argv)
  local editor = argv[1] == "editor"
  local has_url = false
  for _, a in ipairs(argv) do
    if a == "--url" or a:match("^%-%-url=") then has_url = true end
  end
  if editor and not has_url and M.refused_url() then
    local copy = {}
    for i = 1, #argv do copy[i] = argv[i] end
    argv = copy
    argv[#argv + 1] = "--url"
    argv[#argv + 1] = M.refused_url()
  end

  local out = {}
  local real_print = print
  print = function(s) out[#out + 1] = s end
  local ok, code = pcall(cli.main, argv)
  print = real_print
  if not ok then
    error(code, 0)
  end
  return code, table.concat(out, "\n")
end

-- cli_json(argv[, code]) -> the document `kwik <argv> --json` prints. `code`
-- defaults to 0 (`asset check`/`sync` exit 3 when they find something, which is
-- the verb's verdict, not the document's shape).
function M.cli_json(argv, code)
  local got, output = M.cli(argv)
  if got ~= (code or 0) then
    error("`kwik " .. table.concat(argv, " ") .. "` exited " .. tostring(got)
      .. ": " .. output, 0)
  end
  return output
end

return M
