--- exporter_support.lua
-- INTERNAL: the fixture for the `kwik exporter` specs (SPEC.md §28).
--
-- Every test runs offline: a throwaway project tree, a mailbox written by hand,
-- and no Photoshop. A "panel" is played by writing the two files the real one
-- writes (a heartbeat and a result), which is exactly what PROTOCOL.md §2.5
-- specifies, so these tests pin the CLI's side of the contract rather than a
-- particular plugin build.

local cli = require("cli")

local M = {}

local seq = 0

-- project() -> a fresh temp project root (a dir with .kwik/project.json)
function M.project()
  seq = seq + 1
  local root = (os.tmpname()) .. "-exporter-" .. seq
  kwik.fs.mkdir(root .. "/.kwik")
  kwik.fs.write(root .. "/.kwik/project.json", '{"version":1,"name":"Book"}\n')
  return root
end

-- book_project() -> a project that can answer "which folders?" without Photoshop
--
-- Shaped like a real one: two books under Solar2D/App (so "the only book" cannot
-- decide it), `env.book` in main.lua naming the live one, and a Photoshop folder
-- per book — which is exactly the layout that made kwik.json necessary.
function M.book_project()
  local root = M.project()
  kwik.fs.mkdir(root .. "/Solar2D/App/biscuit")
  kwik.fs.mkdir(root .. "/Solar2D/App/book")
  kwik.fs.mkdir(root .. "/Photoshop/biscuit")
  kwik.fs.mkdir(root .. "/Photoshop/book")
  kwik.fs.write(root .. "/Solar2D/main.lua", 'local env = {}\nenv.book = "biscuit"\nreturn env\n')
  return root
end

--- storage() -> a throwaway UXP PluginsStorage tree, with the panel's folders in it
--
-- Two channels on purpose: a machine can carry a developer (UDT) install and a
-- marketplace one, and the file has to reach whichever Photoshop the user opens.
-- Tests pass this through `--storage`, which *replaces* the search, so nothing
-- here ever looks at the real ~/Library/Application Support/Adobe.
function M.storage()
  seq = seq + 1
  local base = (os.tmpname()) .. "-uxp-" .. seq
  M.data_dir(base, "27", "Developer")
  M.data_dir(base, "27", "External")
  return base
end

-- data_dir(base, version, channel) -> the PluginData path, created
function M.data_dir(base, version, channel)
  local path = M.data_dir_path(base, version, channel)
  kwik.fs.mkdir(path)
  return path
end

-- data_dir_path(base, version, channel) -> the path only, without creating it
function M.data_dir_path(base, version, channel)
  return base .. "/PHSP/" .. version .. "/" .. channel
    .. "/com.kwiksher.kwik5.exporter/PluginData"
end

-- paths(root) -> the mailbox layout the CLI uses
function M.paths(root)
  return kwik.exporter.paths(root)
end

-- heartbeat(root, age_s, protocol) — write the panel's heartbeat file
--
-- age_s backdates `at`, so "connected" and "stale" are the same one-line setup.
function M.heartbeat(root, age_s, protocol)
  local p = M.paths(root)
  kwik.fs.mkdir(p.dir)
  local at = os.date("!%Y-%m-%dT%H:%M:%SZ", os.time() - (age_s or 0))
  kwik.fs.write(p.heartbeat, kwik.json_encode({
    protocol = protocol or 1,
    plugin = "0.1.0-test",
    photoshop = "25.9.0",
    activeDocument = "page01.psd",
    ["at"] = at,
  }))
end

-- answer(root, id, result) — play the panel for one command
function M.answer(root, id, result)
  local p = M.paths(root)
  local body = result or { ok = true, status = "done", log = { "pong" }, data = { pong = true } }
  body.protocol = body.protocol or 1
  body.id = id
  kwik.fs.mkdir(p.inbox)
  kwik.fs.write(p.inbox .. "/" .. id .. ".result.json", kwik.json_encode(body))
  kwik.fs.rm_rf(p.outbox .. "/" .. id .. ".json")
end

-- pending(root) -> the ids waiting in the outbox
function M.pending(root)
  local p = M.paths(root)
  local out = {}
  for _, name in ipairs(kwik.fs.list(p.outbox) or {}) do
    local id = tostring(name):match("^([%w%-]+)%.json$")
    if id then
      out[#out + 1] = id
    end
  end
  table.sort(out)
  return out
end

-- command(root, id) -> the decoded command file the CLI wrote
function M.command(root, id)
  local data = kwik.fs.read(M.paths(root).outbox .. "/" .. id .. ".json")
  return data and kwik.json_decode(data) or nil
end

-- capture(argv) -> joined stdout, exit code, joined stderr
--
-- `print` is a global lookup, so it can be swapped for the duration of a run;
-- that is how `--json` documents are read back. `io.stderr` is swapped too, so a
-- failure message can be asserted on rather than only its exit code.
function M.capture(argv)
  local out, err, real_print, real_err = {}, {}, print, io.stderr
  print = function(line) out[#out + 1] = tostring(line) end
  io.stderr = { write = function(_, s) err[#err + 1] = tostring(s) end }
  local ok, code = pcall(cli.main, argv)
  print = real_print
  io.stderr = real_err
  if not ok then
    error(code, 0)
  end
  return table.concat(out, "\n"), code, table.concat(err)
end

-- run(argv, root) -> exit code, decoded --json document
--
-- `kwik exporter <argv...> --json --project <root>` in one call.
function M.run(argv, root)
  local full = { "exporter" }
  for _, a in ipairs(argv) do
    full[#full + 1] = a
  end
  full[#full + 1] = "--json"
  full[#full + 1] = "--project"
  full[#full + 1] = root
  local out, code = M.capture(full)
  local doc = kwik.json_decode(out)
  return code, doc, out
end

-- run_plain(argv, root) -> stdout, exit code, stderr
--
-- Without --json, so the human path (log.fail / log.note) can be asserted on.
function M.run_plain(argv, root)
  local full = { "exporter" }
  for _, a in ipairs(argv) do
    full[#full + 1] = a
  end
  full[#full + 1] = "--project"
  full[#full + 1] = root
  return M.capture(full)
end

-- run_err(argv, root) -> exit code, joined stderr
--
-- For the diagnosed failures, whose message goes to stderr rather than stdout.
function M.run_err(argv, root)
  local full = { "exporter" }
  for _, a in ipairs(argv) do
    full[#full + 1] = a
  end
  full[#full + 1] = "--project"
  full[#full + 1] = root
  local _, code, err = M.capture(full)
  return code, err
end

--- spawn_panel(root, mode) -> true when the panel was started
--
-- A real panel is a separate process, so the blocking path cannot be tested from
-- inside one Lua state. This plays it with a shell loop: pick up the oldest
-- command, answer it, delete it — the §2.5 order. `mode` is "ok" or "error".
--
-- POSIX only; Windows specs return early (SPEC §12).
function M.spawn_panel(root, mode)
  local script = (os.tmpname()) .. ".sh"
  kwik.fs.write(script, [[#!/bin/sh
root="$1"; mode="$2"
out="$root/.kwik/exporter/outbox"
in="$root/.kwik/exporter/inbox"
mkdir -p "$in"
i=0
while [ "$i" -lt 400 ]; do
  f=$(ls "$out"/*.json 2>/dev/null | head -1)
  if [ -n "$f" ]; then
    id=$(basename "$f" .json)
    if [ "$mode" = "error" ]; then
      printf '%s
' '{"protocol":1,"ok":false,"status":"error","log":["boom"],"data":{},"error":{"code":"plugin_error","message":"boom"}}' > "$in/$id.result.json"
    else
      printf '%s
' '{"protocol":1,"ok":true,"status":"done","log":["pong"],"data":{"pong":true}}' > "$in/$id.result.json"
    fi
    rm -f "$f"
    exit 0
  fi
  i=$((i+1))
  sleep 0.05
done
]])
  local pid = kwik.spawn("sh " .. script .. " " .. root .. " " .. (mode or "ok"))
  return pid ~= nil
end

-- posix() -> false on Windows, where the specs skip the blocking cases
function M.posix()
  return kwik.platform().os ~= "windows"
end

-- suite(suite) — these specs build their own trees, so there is nothing global
-- to prepare; the hook exists to match the other suites' shape.
function M.suite(_)
end

return M
