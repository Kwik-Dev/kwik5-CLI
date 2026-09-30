--- dispatch_stub.lua
-- A stub interaction endpoint for dispatch_spec.lua.
--
-- The real endpoint (SPEC_interaction_endpoint.md) is under construction, so the
-- suite posts to this small Python server instead. It records every request
-- (method, path, Content-Type, body) to a JSON-lines file and answers the way
-- the real endpoint does for the reference `button` page's two buttons, which is
-- what makes the T1-T11 assertions meaningful without a Simulator.
--
-- The project it dispatches at is the one interaction_support.lua builds, so
-- the layer names are the ones the page recipe just created from scratch.

local S = require("interaction_support")
local cli = require("cli")

local M = {}

M.reason = nil
M.port = nil
M.pid = nil

-- `kwkwitch` is a tap listener whose `btaps = 1` filters a double tap;
-- `readMe/en` is a widget button wired to obj.on and ignores a tap dispatch.
local STUB = [[
import json, sys
from http.server import BaseHTTPRequestHandler, HTTPServer

port_file, req_file = sys.argv[1], sys.argv[2]

class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        length = int(self.headers.get('Content-Length') or 0)
        raw = self.rfile.read(length).decode('utf-8', 'replace') if length else ''
        with open(req_file, 'a') as fh:
            fh.write(json.dumps({
                'method': self.command,
                'path': self.path,
                'contentType': self.headers.get('Content-Type'),
                'body': raw,
            }) + "\n")
        try:
            payload = json.loads(raw) if raw else {}
        except Exception:
            payload = {}
        layer = payload.get('layer')
        channel = payload.get('channel')
        num_taps = payload.get('numTaps')

        events, route = [], 'scene:dispatchEvent:' + str(channel)
        if channel == 'tap' and layer == 'kwkwitch':
            route = 'scene:dispatchEvent:tap'
            if num_taps in (None, 1):
                events = ['actWitch']
        elif channel == 'release' and layer == 'readMe/en':
            route, events = 'scene:obj.on', ['actEn']

        body = json.dumps({
            'success': True, 'channel': channel, 'route': route,
            'sceneEvents': events, 'warnings': [],
        }).encode()
        self.send_response(200)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass

server = HTTPServer(('127.0.0.1', 0), Handler)
with open(port_file, 'w') as fh:
    fh.write(str(server.server_address[1]))
server.serve_forever()
]]

-- ---------------------------------------------------------------------------

function M.start()
  if M.port or M.reason then
    return
  end
  local root = S.root_dir()
  if not root then
    -- the page suite will skip (no reference); nothing to point at
    return
  end

  local probe = kwik.exec("command -v python3")
  if not probe or probe.code ~= 0 then
    M.reason = "python3 not found; the dispatch stub cannot start"
    return
  end

  local dir = (kwik.env("TMPDIR") or "/tmp") .. "/kwik-lunatest-dispatch"
  if kwik.fs.exists(dir) then
    kwik.fs.rm_rf(dir)
  end
  kwik.fs.mkdir(dir)
  M.dir = dir
  local port_file = dir .. "/port"
  local requests = dir .. "/requests.jsonl"
  kwik.fs.write(dir .. "/stub.py", STUB)

  local pid, err = kwik.spawn(
    "python3 " .. dir .. "/stub.py " .. port_file .. " " .. requests,
    { log = dir .. "/stub.log" })
  if not pid then
    M.reason = "cannot start the stub: " .. tostring(err)
    return
  end
  M.pid, M.port_file, M.requests_file = pid, port_file, requests

  -- the stub writes its port after binding; poll for it
  for _ = 1, 100 do
    local text = kwik.fs.read(port_file)
    local port = text and text:match("^%s*(%d+)")
    if port then
      M.port = tonumber(port)
      return
    end
    kwik.exec("sleep 0.05")
  end

  M.stop()
  M.reason = "the stub did not come up: " .. tostring(kwik.fs.read(dir .. "/stub.log"))
end

function M.stop()
  if M.pid then
    kwik.exec("kill -9 " .. tostring(M.pid))
    M.pid = nil
  end
  M.port = nil
  if M.dir and kwik.env("KWIK_E2E_KEEP") ~= "1" then
    kwik.fs.rm_rf(M.dir)
    M.dir = nil
  end
end

-- need_project skips when the page build is unavailable (no reference).
function M.need_project()
  if not S.root_dir() then
    lunatest.skip(S.reason or "the interaction reference is not available")
  end
end

function M.need()
  M.need_project()
  if not M.port then
    lunatest.skip(M.reason or "the dispatch stub is not running")
  end
end

function M.url()
  return "http://127.0.0.1:" .. tostring(M.port)
end

-- ---------------------------------------------------------------------------

-- capture(fn) -> joined `print` output, exit code
local function capture(fn)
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
M.capture = capture

-- run(block) -> last `print` output, exit code.
--
-- Runs the raw `kwik interact …` lines in block, exactly as a recipe block does,
-- expanding `$PROJECT`/`$KWIK_SAMPLE_BOOKS` (interaction_support) and `$URL`
-- (the stub). `#` comments and blank lines are dropped, so a test reads like the
-- command list in the README. Stops at the first non-zero exit.
function M.run(block)
  local out, code = nil, 0
  for _, line in ipairs(S.split_commands(block)) do
    local tokens = S.tokenize(line)
    if tokens[1] == "kwik" then
      local argv = {}
      for i = 2, #tokens do
        local token = S.expand(tokens[i], S.root_dir())
        token = token:gsub("%$URL", function() return M.url() end)
        argv[#argv + 1] = token
      end
      out, code = capture(function() return cli.main(argv) end)
      if code ~= 0 then
        return out, code
      end
    end
  end
  return out, code
end

-- ---------------------------------------------------------------------------

function M.requests()
  local text = kwik.fs.read(M.requests_file)
  local out = {}
  for line in (text or ""):gmatch("[^\n]+") do
    out[#out + 1] = kwik.json_decode(line)
  end
  return out
end

function M.request_count()
  return #M.requests()
end

function M.last_request()
  local all = M.requests()
  return all[#all]
end

-- layer_named(listing, name) -> the layer entry and its page, or nil
function M.layer_named(listing, name)
  local payload = kwik.json_decode(listing)
  for _, page in ipairs(payload.pages or {}) do
    for _, l in ipairs(page.layers or {}) do
      if l.name == name then
        return l, page
      end
    end
  end
  return nil
end

return M
