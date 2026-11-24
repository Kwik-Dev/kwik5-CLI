--- skill_support.lua
-- INTERNAL: machinery for the `kwik skill` specs. No network, no real HOME.

local cli = require("cli")
local cloud = require("lib.cloud")
local skill = require("commands.skill")

local M = {}

M.home = nil
M.remote = nil

function M.prepare()
  local tmp = kwik.env("TMPDIR") or "/tmp"
  M.home = tmp .. "/kwik-lunatest-skill-home"
  kwik.exec("rm -rf '" .. M.home .. "'")
  kwik.fs.mkdir(M.home)
  skill.home = function() return M.home end
  M.reset()
end

function M.reset()
  M.remote = nil
  skill.request = nil
  cloud._transport = nil
end

function M.teardown()
  skill.home = nil
  skill.request = nil
end

function M.suite(suite)
  suite.suite_setup = M.prepare
  suite.suite_teardown = M.teardown
end

-- serve(text) makes `skill update` see this as GET /v1/skill.
function M.serve(text)
  M.remote = text
  skill.request = function(path)
    if path ~= "/v1/skill" then return { status = 404, ok = false, text = "" } end
    return { status = 200, ok = true, text = M.remote }
  end
end

function M.offline()
  skill.request = function() return { status = 0, ok = false, offline = true } end
end

-- `skill print` writes the document with io.write (byte-exact), so both channels
-- have to be captured or the text tests fail for the wrong reason.
function M.capture(argv)
  local out, real_print, real_write = {}, print, io.write
  print = function(line) out[#out + 1] = tostring(line) end
  io.write = function(chunk) out[#out + 1] = tostring(chunk) return io.stdout end
  local ok, code = pcall(cli.main, argv)
  -- Separate statements: see tui_support's note on gopher-lua's mixed
  -- global/field multi-assignment.
  print = real_print
  io.write = real_write
  if not ok then error(code, 0) end
  return table.concat(out, ""), code
end

function M.installed(relative)
  return M.home .. "/" .. (relative or ".claude/skills/kwik5/SKILL.md")
end

return M
