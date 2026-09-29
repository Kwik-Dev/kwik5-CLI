--- e2e_support.lua
-- INTERNAL: the machinery behind the Simulator e2e spec. The public part is
-- `pages_spec.lua`, which opens one page at a time and checks its log.
--
-- Unlike the lunatest specs, this drives the **real Simulator**: for each page it
-- patches `Solar2D/main.lua`'s `env.book`/`env.page`, launches the project,
-- waits for the page to load, stops the Simulator and reads
-- `<project>/.kwik/logs/simulator.log`.
--
-- It needs a real kwik project (`KWIK_TEST_PROJECT`, default `test/sample-books`)
-- and the Simulator; without either the spec skips.
--
-- Run it explicitly — the default `kwik test` scan does not include `test/e2e`,
-- because this launches the Simulator once per page:
--
--     KWIK_TEST_PROJECT=$PWD/test/sample-books ./kwik test test/e2e

local cli = require("cli")
local editor = require("lib.editor")
local project = require("lib.project")
local scaffold = require("lib.scaffold")
local shell = require("lib.shell")
local sim = require("lib.sim")

local M = {}

local env_project = kwik.env("KWIK_TEST_PROJECT")
if env_project == "" then
  env_project = nil
end
M.root = env_project or "test/sample-books"

M.reason = nil
M.simpath = nil

local original = nil

local function parse_index(text)
  local names = {}
  for name in (text or ""):gmatch("['\"]([^'\"]+)['\"]") do
    names[#names + 1] = name
  end
  return names
end

-- available() -> true | false (with M.reason set)
function M.available()
  if M.reason then
    return false
  end
  if not kwik.fs.is_file(M.root .. "/.kwik/project.json") then
    M.reason = "no kwik project at " .. M.root .. " (set KWIK_TEST_PROJECT)"
    return false
  end
  local path = sim.resolve({})
  if not path then
    M.reason = "Solar2D Simulator not found"
    return false
  end
  M.simpath = path
  return true
end

-- books() -> { "animation", "book", … } that have an index.lua
function M.books()
  local out = {}
  local app = M.root .. "/Solar2D/App"
  for _, name in ipairs(kwik.fs.list(app) or {}) do
    if kwik.fs.is_dir(app .. "/" .. name)
      and kwik.fs.is_file(app .. "/" .. name .. "/index.lua") then
      out[#out + 1] = name
    end
  end
  table.sort(out)
  return out
end

function M.pages(book)
  return parse_index(kwik.fs.read(M.root .. "/Solar2D/App/" .. book .. "/index.lua"))
end

-- remember()/restore(): keep the caller's main.lua so the spec leaves the
-- project exactly as it found it.
function M.remember()
  if original == nil then
    original = kwik.fs.read(M.root .. "/Solar2D/main.lua") or ""
  end
end

function M.restore()
  if original ~= nil then
    kwik.fs.write(M.root .. "/Solar2D/main.lua", original)
    original = nil
  end
end

-- stop() kills every running Simulator (matched by the binary's path) and waits
-- until none is left, so the next launch cannot race a dying instance. A
-- Simulator showing a runtime-error dialog can ignore SIGTERM, so escalate.
function M.stop()
  if not M.simpath then
    return
  end
  for _ = 1, 15 do
    if editor.stop_simulators(M.simpath) == 0 then
      return
    end
    shell.run("pkill -9 -f " .. shell.quote(M.simpath))
    shell.run("sleep 0.5")
  end
end

-- loaded(text) -> true when the log shows the page finished loading. The editor
-- scans the book's assets after the scene is built; a book page with an empty
-- `onInit` still prints that scan.
function M.loaded(text)
  return (text or ""):find("read assets.model", 1, true) ~= nil
    or (text or ""):find("scanAssetFolders", 1, true) ~= nil
    or (text or ""):find("onInit", 1, true) ~= nil
end

-- opened(text) -> the first error the Simulator logged, or nil
function M.error(text)
  return (text or ""):match("ERROR[^\n]*")
end

-- open(book, page, timeout) -> log | nil, reason
--
-- Patches main.lua, launches the Simulator, polls the log until the page has
-- loaded or an error appears, settles briefly (some failures only print after
-- the scene starts running), then stops the Simulator.
--
-- A launch occasionally produces no output at all (the instance we just killed
-- still owns the Simulator's single-instance slot for a moment). That is
-- infrastructure noise, not a page result, so it is retried; a page that
-- actually errors returns its log and is never retried.
function M.open(book, page, timeout)
  M.remember()
  scaffold.set_env(M.root, "book", book)
  scaffold.set_env(M.root, "page", page)

  local last = nil
  for attempt = 1, 3 do
    M.stop()
    local code = cli.main({ "run", M.root })
    if code ~= 0 then
      M.stop()
      return nil, "kwik run exited " .. tostring(code)
    end

    local log_path = project.log_path(M.root)
    local deadline = os.time() + (timeout or 25)
    local text = ""
    while os.time() < deadline do
      text = kwik.fs.read(log_path) or ""
      if M.error(text) or M.loaded(text) then
        break
      end
      shell.run("sleep 1")
    end

    shell.run("sleep 2")
    text = kwik.fs.read(log_path) or text
    M.stop()

    if text:find("Loading project from", 1, true) then
      return text
    end
    last = text
    shell.run("sleep 3")
  end
  return nil, "the Simulator produced no output after 3 launches (got " .. #(last or "") .. " bytes)"
end

return M
