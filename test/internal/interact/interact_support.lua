--- interact_support.lua
-- INTERNAL: shared machinery for the `kwik interact` command tests.
--
-- Builds one throwaway project directly (no `kwik new`, no reference checkout),
-- with a book, two pages and a couple of layers, so `interact list` and
-- `interact send --dry-run` can be driven without a Simulator. The endpoint
-- itself is stubbed by the Go tests (`interact_test.go`); these specs cover the
-- CLI's project reading, request body and exit codes.

local cli = require("cli")

local M = {}

M.BOOK = "B"
M.PAGE = "page1"
M.root = nil

local function scene(layers)
  local entries = {}
  for _, l in ipairs(layers) do
    entries[#entries + 1] = l
  end
  return "local sceneName = ...\n"
    .. "local scene = { components = { layers = {\n  "
    .. table.concat(entries, ",\n  ")
    .. "\n} }, commands = { } }\n"
end

local function build()
  local root = M.root
  kwik.fs.write(root .. "/.kwik/project.json", '{"manifestVersion":1,"project":"interact"}\n')
  kwik.fs.write(root .. "/Solar2D/main.lua",
    'local env = require("env")\nenv.book = "' .. M.BOOK .. '"\nenv.page = "' .. M.PAGE .. '"\n')
  kwik.fs.write(root .. "/Solar2D/App/" .. M.BOOK .. "/index.lua",
    'local scenes = {\n  "page1",\n  "page2",\n}\nreturn scenes\n')
  kwik.fs.write(root .. "/Solar2D/App/" .. M.BOOK .. "/page1.lua",
    scene({ "{ bg = {} }", '{ kwkwitch = { class = { "button" } } }' }))
  kwik.fs.write(root .. "/Solar2D/App/" .. M.BOOK .. "/page2.lua",
    scene({ "{ mask = {} }" }))
end

function M.prepare()
  local tmp = kwik.env("TMPDIR") or "/tmp"
  M.root = tmp .. "/kwik-lunatest-interact"
  if kwik.fs.exists(M.root) then
    kwik.fs.rm_rf(M.root)
  end
  build()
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

function M.run(argv)
  return cli.main(argv)
end

-- capture(fn) -> joined stdout lines, exit code. The CLI's JSON output goes
-- through `print`, which is a global lookup, so it can be swapped for a test.
function M.capture(fn)
  local out = {}
  local real = print
  print = function(s) out[#out + 1] = s end
  local ok, code = pcall(fn)
  print = real
  if not ok then
    error(code, 0)
  end
  return table.concat(out, "\n"), code
end

function M.list(extra)
  local argv = { "interact", "list", "--book", M.BOOK, "--project", M.root, "--json" }
  for _, a in ipairs(extra or {}) do
    argv[#argv + 1] = a
  end
  return M.capture(function() return M.run(argv) end)
end

function M.send(extra)
  local argv = { "interact", "send", "--project", M.root }
  for _, a in ipairs(extra or {}) do
    argv[#argv + 1] = a
  end
  return M.capture(function() return M.run(argv) end)
end

-- send_warnings(extra) -> stdout, the log's own lines, exit code.
--
-- `lib.log` writes straight to io.stdout, so its five helpers are swapped for
-- collectors for the duration of the call, the way `rename_support` reads a
-- report; `log.failure` is left alone, so a refusal still raises.
function M.send_warnings(extra)
  local log = require("lib.log")
  local lines, saved = {}, {}
  for _, name in ipairs({ "step", "ok", "warn", "fail", "note" }) do
    saved[name] = log[name]
    log[name] = function(fmt, ...)
      lines[#lines + 1] = select("#", ...) > 0 and string.format(fmt, ...) or tostring(fmt)
    end
  end
  local ok, out, code = pcall(M.send, extra)
  for name, fn in pairs(saved) do
    log[name] = fn
  end
  if not ok then
    error(out, 0)
  end
  return out, table.concat(lines, "\n"), code
end

return M
