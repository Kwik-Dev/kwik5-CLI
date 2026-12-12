--- rag_support.lua
-- INTERNAL: machinery for the `kwik rag` specs (commands/rag.lua).
--
-- Everything here is offline: the transport is replaced by a queue of canned
-- responses, so the specs never need Guaardvark running. The suite still asserts
-- the WIRE the command produces — method, path, body — because that is the half
-- that silently rots when the backend moves.

local cli = require("cli")
local rag = require("commands.rag")

local M = {}

M.calls = {}
M.queue = {}

function M.suite(suite)
  suite.suite_setup = M.prepare
  suite.suite_teardown = M.cleanup
end

function M.prepare()
  rag._transport = function(method, url, opts)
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
  M.reset()
end

function M.cleanup()
  rag._transport = nil
end

function M.reset()
  M.calls = {}
  M.queue = {}
end

-- respond queues one canned answer for the next call.
function M.respond(status, body)
  M.queue[#M.queue + 1] = { status = status, body = body }
end

-- offline queues a transport failure (no server listening).
function M.offline(reason)
  M.queue[#M.queue + 1] = { offline = reason or "connection refused" }
end

-- capture(argv) -> joined stdout, exit code (the pattern the cloud and font
-- specs use: `print` is a global lookup, so it can be swapped for a test).
function M.capture(argv)
  local out, real_print = {}, print
  print = function(line) out[#out + 1] = tostring(line) end
  local ok, code = pcall(cli.main, argv)
  print = real_print
  if not ok then error(code, 0) end
  return table.concat(out, "\n"), code
end

-- run is capture with the argv already prefixed by `rag`.
function M.run(argv)
  local full = { "rag" }
  for _, a in ipairs(argv) do full[#full + 1] = a end
  return M.capture(full)
end

return M
