-- commands/request — send one HTTP request and print the response.
--
-- A thin, scriptable front for `kwik.http.request` (SPEC_interaction_endpoint
-- §8.2). It exists so the interaction endpoint can be driven, and stubbed,
-- without a browser or curl: `kwik request POST <url> --json '{"…":…}'`.
--
-- The exit code reflects the exchange, not the HTTP status: 0 for any completed
-- request (like curl), 4 when it could not be reached. Use `--fail` to also
-- fail on a non-2xx status.

local args = require("lib.args")
local http = require("lib.http")
local log = require("lib.log")

local M = {}

local USAGE = "usage: kwik request <method> <url> [--json-body <body>] [--body <text>] [--file <path>] [--header <name:value>] [--timeout <seconds>] [--fail] [--json]"

-- read_body(ctx, method) -> body | nil, isJSON
local function read_body(ctx)
  local file = args.value(ctx, "file")
  if file then
    local data = kwik.fs.read(file)
    if not data then
      log.failure(1, "cannot read " .. file, "pass --file <path>")
    end
    return data, file:match("%.json$") ~= nil
  end

  local json = args.value(ctx, "json-body")
  if json then
    return json, true
  end

  local text = args.value(ctx, "body")
  if text then
    return text, false
  end

  return nil, false
end

local function collect_headers(ctx)
  local out = {}
  for _, pair in ipairs(args.list(ctx, "header")) do
    local name, value = pair:match("^([^:]+):%s*(.*)$")
    if not name then
      log.failure(1, "--header needs name:value, got " .. tostring(pair))
    end
    out[name] = value
  end
  return out
end

function M.run(ctx)
  local method = ctx.positional[1]
  local url = ctx.positional[2]
  if method == nil or url == nil then
    log.failure(1, "kwik request needs a method and a URL", USAGE)
  end

  local body, isJSON = read_body(ctx)
  local headers = collect_headers(ctx)
  if body ~= nil and isJSON and headers["Content-Type"] == nil then
    headers["Content-Type"] = "application/json"
  end

  local opts = { headers = headers }
  if body ~= nil then
    -- A JSON body is parsed and re-encoded so the wire form is stable and
    -- invalid JSON is caught here rather than by the server.
    if isJSON then
      local decoded, err = kwik.json_decode(body)
      if decoded == nil then
        log.failure(1, "body is not valid JSON: " .. tostring(err))
      end
      opts.body = decoded
    else
      opts.body = body
    end
  end
  local timeout = args.value(ctx, "timeout")
  if timeout then
    local secs = tonumber(timeout)
    if not secs then
      log.failure(1, "--timeout needs a number of seconds, got " .. tostring(timeout))
    end
    opts.timeout = secs
  end

  local response, err = http.request(method, url, opts)
  if not response then
    log.failure(4, "cannot reach " .. url .. ": " .. tostring(err))
  end

  if ctx.flags.json == true then
    print(kwik.json_encode({
      status = response.status,
      ok = response.ok,
      headers = response.headers,
      body = response.body,
    }))
  else
    log.step("HTTP %d %s", response.status, url)
    io.stdout:write(response.body or "")
    if response.body and response.body:sub(-1) ~= "\n" then
      io.stdout:write("\n")
    end
  end

  if args.bool(ctx, "fail") and not response.ok then
    log.failure(3, string.format("HTTP %d", response.status))
  end
  return 0
end

return M
