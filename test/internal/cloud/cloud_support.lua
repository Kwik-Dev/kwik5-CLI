--- cloud_support.lua
-- INTERNAL: machinery for the `kwik cloud` specs (docs/TUI-PLAN.md T0).
--
-- Everything here is offline: the transport is a queue of canned responses, and
-- the support directory is a temp dir. A spec that needs the network belongs in
-- `httpYac/` (kwik5-cloud), not here.

local cli = require("cli")
local cloud = require("lib.cloud")

local M = {}

M.dir = nil
M.calls = {}
M.queue = {}

function M.suite(suite)
  suite.suite_setup = M.prepare
  suite.suite_teardown = M.cleanup
end

function M.prepare()
  M.dir = (kwik.env("TMPDIR") or "/tmp") .. "/kwik-lunatest-cloud"
  kwik.fs.mkdir(M.dir)
  cloud._home = M.dir
  M.reset()
end

function M.cleanup()
  cloud._transport = nil
  cloud._home = nil
end

-- Every test starts signed out: suite_setup runs once for the suite, so state
-- written by one test would otherwise be visible to the next.
function M.forget()
  kwik.fs.mkdir(M.dir)
  kwik.exec("rm -f '" .. cloud.config_path() .. "' '" .. cloud.jobs_path() .. "'")
end

function M.reset()
  M.forget()
  M.calls = {}
  M.queue = {}
  cloud._transport = function(method, url, opts)
    M.calls[#M.calls + 1] = {
      method = method,
      url = url,
      headers = (opts and opts.headers) or {},
      body = opts and opts.body or nil,
    }
    local next_response = table.remove(M.queue, 1)
    if not next_response then return nil, "no stub response queued" end
    if next_response.offline then return nil, next_response.offline end
    local body = next_response.body
    if type(body) ~= "string" then body = kwik.json_encode(body or {}) end
    return {
      status = next_response.status or 200,
      ok = (next_response.status or 200) < 400,
      body = body,
      headers = {},
    }
  end
end

-- respond(status, body) — queue one response for the next call.
function M.respond(status, body)
  table.insert(M.queue, { status = status, body = body })
end

function M.offline(reason)
  table.insert(M.queue, { offline = reason or "connection refused" })
end

-- capture(argv) -> joined stdout, exit code (the pattern the font specs use:
-- `print` is a global lookup, so it can be swapped for a test).
function M.capture(argv)
  local out, real_print = {}, print
  print = function(line) out[#out + 1] = tostring(line) end
  local ok, code = pcall(cli.main, argv)
  print = real_print
  if not ok then error(code, 0) end
  return table.concat(out, "\n"), code
end

function M.file_mode(path)
  local r = kwik.exec("stat -f '%Lp' '" .. path .. "' 2>/dev/null || stat -c '%a' '" .. path .. "'")
  return r and (r.stdout or ""):gsub("%s+$", "") or ""
end

return M
