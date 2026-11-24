--- tui_support.lua
-- INTERNAL: machinery for the `kwik tui` specs.
--
-- Each spec directory carries its own support module (the loader resolves a bare
-- `require` in the spec's directory first), so this one is self-contained: it
-- captures stdout, stubs the environment probe, and clears any stored key.

local cli = require("cli")
local cloud = require("lib.cloud")
local tui = require("lib.tui")

local M = {}

function M.setup()
  local dir = (kwik.env("TMPDIR") or "/tmp") .. "/kwik-lunatest-tui"
  kwik.fs.mkdir(dir)
  cloud._home = dir
  kwik.exec("rm -f '" .. cloud.config_path() .. "'")
  tui.pages = function() return { "p1", "p2", "p3" } end
  tui.probe = function()
    return {
      { name = "Solar2D Simulator", ok = true },
      { name = "git", ok = true },
      { name = "curl", ok = true },
    }
  end
end

function M.teardown()
  cloud._home = nil
  tui.probe = nil
  tui.run_cmd = nil
  tui.project = nil
  tui.scenes = nil
  tui.balance = nil
  tui.pages = nil
end

function M.suite(suite)
  suite.suite_setup = M.setup
  suite.suite_teardown = M.teardown
end

-- Line mode reads io.read and writes io.write; both are globals a spec can swap.
function M.capture_with_input(argv, lines)
  local out, real_print, real_write, real_read = {}, print, io.write, io.read
  local queue = {}
  for _, line in ipairs(lines) do queue[#queue + 1] = line end
  print = function(line) out[#out + 1] = tostring(line) .. "\n" end
  io.write = function(chunk) out[#out + 1] = tostring(chunk) return io.stdout end
  io.read = function()
    local line = table.remove(queue, 1)
    return line
  end
  local ok, code = pcall(cli.main, argv)
  -- One statement per target on purpose: gopher-lua mis-assigns a multi-target
  -- assignment that mixes a global with a table field, which left `print`
  -- holding the `io` table and broke every later suite that calls print().
  print = real_print
  io.write = real_write
  io.read = real_read
  if not ok then error(code, 0) end
  return table.concat(out, ""), code
end

function M.capture(argv)
  local out, real_print = {}, print
  print = function(line) out[#out + 1] = tostring(line) end
  local ok, code = pcall(cli.main, argv)
  print = real_print
  if not ok then error(code, 0) end
  return table.concat(out, "\n"), code
end

function M.payload(argv)
  local out, code = M.capture(argv)
  lunatest.assert_equal(0, code)
  return kwik.json_decode(out)
end

return M
