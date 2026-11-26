--- provenance_support.lua
-- INTERNAL: shared machinery for the `kwik provenance` / `kwik verify` specs.
--
-- The fixture is built in a temp directory per process, not committed: a seal is
-- a hash of *whatever is on disk*, so a checked-in tree would need a checked-in
-- digest and would break on a CRLF checkout. What is pinned instead is the
-- *behaviour* — determinism, tamper detection, and the signature.

local cli = require("cli")

local M = {}

M.root = nil

local function temp_root()
  local base = kwik.env("TMPDIR") or "/tmp"
  return base .. "/kwik-lunatest-provenance-" .. tostring(os.time()) .. "-"
    .. tostring(math.floor((os.clock() or 0) * 1000))
end

-- reset() -> a fresh directory with a tiny book-shaped tree, and returns its path.
-- Rebuilt per test because `build` writes into it and `verify` reads it back.
function M.reset()
  M.root = temp_root()
  kwik.fs.rm_rf(M.root)

  local files = {
    ["Solar2D/main.lua"] = "print('hello')\n",
    ["Solar2D/config.lua"] = "application = { content = { width = 320 } }\n",
    ["images/bg.png"] = "not really a png\n",
    ["images/page2.png"] = "second page\n",
    [".git/HEAD"] = "ref: refs/heads/main\n",
    ["debug.log"] = "ignored on purpose\n",
  }
  for rel, body in pairs(files) do
    kwik.fs.write(M.root .. "/" .. rel, body)
  end
  return M.root
end

function M.path(rel)
  return M.root .. "/" .. rel
end

function M.run(argv)
  return cli.main(argv)
end

-- A stubbed cloud: one queued response for the next request, and the calls that were made.
-- The seam is `lib/cloud._transport` — the same one the cloud specs use — so the attestation path
-- is exercised through the real command, not through a private helper.
function M.cloud_stub()
  local cloud = require("lib.cloud")
  cloud._home = M.root .. "/.kwik-support"
  M.calls = {}
  M.queue = {}
  cloud._transport = function(method, url, opts)
    M.calls[#M.calls + 1] = { method = method, url = url, headers = opts and opts.headers, body = opts and opts.body }
    local next_response = table.remove(M.queue, 1)
    if not next_response then return nil, "no stub response queued" end
    local body = next_response.body
    if type(body) ~= "string" then body = kwik.json_encode(body or {}) end
    return { status = next_response.status or 200, ok = (next_response.status or 200) < 400, body = body, headers = {} }
  end
  return cloud
end

function M.cloud_respond(status, body)
  table.insert(M.queue, { status = status, body = body })
end

function M.cloud_calls() return M.calls end

-- json(argv) -> exit code, decoded payload. `--json` goes through the global
-- `print`, so it can be swapped for the duration of one call.
function M.json(argv)
  local passed = {}
  local has_json = false
  for _, a in ipairs(argv) do
    if a == "--json" then has_json = true end
    passed[#passed + 1] = a
  end
  if not has_json then passed[#passed + 1] = "--json" end

  local out = {}
  local real = print
  print = function(s) out[#out + 1] = s end
  local ok, code = pcall(function() return M.run(passed) end)
  print = real
  if not ok then error(code, 0) end
  return code, kwik.json_decode(table.concat(out, "\n"))
end

-- text(argv) -> exit code, everything the command printed as one string. Used for
-- the messages a user reads, where the wording is the contract.
--
-- Both `print` and `io.write` are swapped: lib/log prints through io, so a
-- harness that only replaced `print` captured an empty string and every message
-- assertion silently became "was there any output at all".
function M.text(argv)
  local out = {}
  local real_print = print
  local real_write = io.write
  print = function(s) out[#out + 1] = tostring(s) end
  io.write = function(s) if s ~= nil then out[#out + 1] = tostring(s) end return true end
  local ok, code = pcall(function() return M.run(argv) end)
  print = real_print
  io.write = real_write
  if not ok then
    -- log.failure raises a table; cli turns it into stderr + exit code. A spec
    -- asserts on that contract rather than on the muted stdout of `kwik test`.
    if type(code) == "table" and code.message then
      return code.code or 1, tostring(code.message) .. " " .. tostring(code.hint or "")
    end
    error(code, 0)
  end
  return code, table.concat(out, "\n")
end

-- roles(document) -> the artifact roles, in document order.
function M.roles(doc)
  local out = {}
  for _, a in ipairs(doc.artifacts or {}) do out[#out + 1] = a.role end
  return out
end

return M
