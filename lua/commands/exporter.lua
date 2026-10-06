-- commands/exporter — driving the Kwik Exporter Photoshop panel (SPEC.md §28).
--
-- The panel cannot be called: it is a UXP plugin with no server and no socket.
-- So the CLI leaves a command file in the project's mailbox and the panel
-- answers with a result file. Every verb here is therefore "write, wait, report"
-- plus the two things that make that usable — `status`, which says which of the
-- three prerequisites is missing, and `launch`, which supplies the first one.
--
-- Exit codes follow SPEC.md §13: 0 done, 3 the panel rejected the command,
-- 12 the panel is not there (or did not answer), 11 Photoshop is not installed,
-- 9 not a kwik project.

local args = require("lib.args")
local exporter = require("lib.exporter")
local log = require("lib.log")
local photoshop = require("lib.photoshop")
local project = require("lib.project")

local M = {}

local VERBS = {
  status = "status",
  verbs = "verbs",
  ping = "ping",
  run = "run",
  export = "export",
  publish = "publish",
  code = "code",
  images = "images",
  launch = "launch",
  serve = "serve",
}

local USAGE = table.concat({
  "usage: kwik exporter status [--json]",
  "       kwik exporter verbs [--json]",
  "       kwik exporter ping [--wait <s>]",
  "       kwik exporter run <verb> [--arg k=v ...] [--wait <s>] [--dry-run] [--json]",
  "       kwik exporter export <page>... [--images] [--code] [--thumbnails] [--all] [--wait <s>]",
  "       kwik exporter publish [--images] [--code] [--thumbnails] [--wait <s>]",
  "       kwik exporter code [--skip-scenes] [--wait <s>]",
  "       kwik exporter images [--selection-only] [--wait <s>]",
  "       kwik exporter launch [--path <Photoshop.app>]",
  "       kwik exporter serve [--port <n>] [--json]",
}, "\n       ")

-- ---------------------------------------------------------------------------
-- shared
-- ---------------------------------------------------------------------------

-- root_of(ctx) -> the project root, or exit 9
local function root_of(ctx)
  local root = args.value(ctx, "project", ".")
  project.require_project(root, "the exporter commands drive a kwik project")
  return root
end

-- wait_of(ctx) -> seconds to wait for the panel's answer
local function wait_of(ctx)
  return tonumber(args.value(ctx, "wait", nil)) or exporter.DEFAULT_WAIT
end

-- report(ctx, result) -> exit code, printing either the JSON envelope or a
-- human summary. A plugin-side failure (ok=false) prints the panel's own message
-- and maps to exit 3: the CLI worked, the panel refused.
local function report(ctx, result, label)
  if args.bool(ctx, "json") then
    print(kwik.json_encode(result))
    return exporter.code_for(result)
  end

  for _, line in ipairs(result.log or {}) do
    log.note("%s", tostring(line))
  end

  local code = exporter.code_for(result)
  if code == 0 then
    log.ok("%s", label or "done")
  else
    log.fail("%s", exporter.message(result))
    if code == 12 then
      log.note("open Photoshop and the Kwik Exporter panel (Window ▸ Extensions ▸ Kwik Exporter)")
    end
  end
  return code
end

-- send(ctx, root, verb, verb_args, label) — the one code path every command uses
local function send(ctx, root, verb, verb_args, label)
  if args.bool(ctx, "dry-run") then
    local preview = {
      protocol = exporter.PROTOCOL,
      verb = verb,
      args = verb_args or {},
      wait = wait_of(ctx),
    }
    if args.bool(ctx, "json") then
      print(kwik.json_encode(preview))
    else
      log.step("would send %s", verb)
      print(kwik.json_encode(preview.args))
    end
    return 0
  end

  exporter.require_panel(root)
  local result, err = exporter.send(root, verb, verb_args, wait_of(ctx))
  if not result then
    log.failure(12, "cannot use the exporter mailbox: " .. tostring(err))
  end
  return report(ctx, result, label)
end

-- pages(list) -> the `selections` argument, normalising page01 -> page01.psd
local function selections(pages)
  local out = {}
  for _, page in ipairs(pages or {}) do
    local name = tostring(page)
    if not name:match("%.psd$") then
      name = name .. ".psd"
    end
    out[#out + 1] = { name = name, alias = (name:gsub("%.psd$", "")), selected = true }
  end
  return out
end

-- export_flags(ctx) -> what to publish, or a usage failure
--
-- At least one output must be named. Defaulting silently would be the CLI
-- guessing what a Publish click meant, and the panel's own popup does not
-- default either.
local function export_flags(ctx)
  local images = args.bool(ctx, "images")
  local code = args.bool(ctx, "code")
  local thumbnails = args.bool(ctx, "thumbnails")
  if not (images or code or thumbnails) then
    log.failure(1, "name at least one output: --images, --code or --thumbnails", USAGE)
  end
  return { images = images, code = code, thumbnails = thumbnails }
end

-- ---------------------------------------------------------------------------
-- status / verbs
-- ---------------------------------------------------------------------------

-- status — report the three prerequisites separately, because "it did not work"
-- is unhelpful when the answer is "Photoshop is up but the panel is closed".
local function status(ctx)
  local root = root_of(ctx)
  local manifest = project.load(root) or {}
  local ps_path = photoshop.resolve(args.value(ctx, "path", nil),
    manifest.photoshop and manifest.photoshop.path)

  local doc = exporter.status(root, ps_path)

  if args.bool(ctx, "json") then
    print(kwik.json_encode(doc))
    return 0
  end

  local p = doc.project
  log.step("project %s", tostring(p.root))

  if doc.photoshop.running then
    log.ok("Photoshop is running%s", ps_path and (" (" .. photoshop.name(ps_path) .. ")") or "")
  else
    log.warn("Photoshop is not running%s", ps_path and (" — " .. ps_path) or "")
    log.note("start it with: kwik exporter launch")
  end

  local plugin = doc.plugin
  if plugin.connected then
    log.ok("exporter panel connected (plugin %s, Photoshop %s, heartbeat %ss ago)",
      tostring(plugin.plugin), tostring(plugin.photoshop), tostring(plugin.heartbeat_age_s))
    if plugin.active_document then
      log.note("active document %s", tostring(plugin.active_document))
    end
  else
    log.warn("exporter panel is not connected%s",
      plugin.error and (" (" .. tostring(plugin.error) .. ")") or "")
    log.note("open Photoshop and the Kwik Exporter panel (Window ▸ Extensions ▸ Kwik Exporter)")
  end

  local q = doc.queue
  log.note("mailbox: %d waiting, %d unread result(s), %d stale",
    q.outbox, q.inbox, q.stale)
  return 0
end

-- verbs — the catalog, so `kwik exporter run` needs no guessing
local function verbs(ctx)
  if args.bool(ctx, "json") then
    print(kwik.json_encode(exporter.catalog()))
    return 0
  end
  log.step("exporter verbs (%d)", #exporter.names())
  for _, name in ipairs(exporter.names()) do
    local spec = exporter.spec(name)
    local required = spec.required or {}
    local advisory = spec.advisory or {}
    local suffix = ""
    if #required > 0 then
      suffix = suffix .. "  required: " .. table.concat(required, ", ")
    end
    if #advisory > 0 then
      suffix = suffix .. "  advisory: " .. table.concat(advisory, ", ")
    end
    log.note("%-22s %s", name, spec.summary)
    if suffix ~= "" then
      log.note("%-22s%s", "", suffix)
    end
  end
  return 0
end

-- ---------------------------------------------------------------------------
-- running a verb
-- ---------------------------------------------------------------------------

-- arg_pairs(list) -> a table of --arg k=v values
--
-- Values stay strings: the panel's contract is JSON, and a page number that
-- happens to look numeric should not silently become a number.
local function arg_pairs(list)
  local out = {}
  for _, pair in ipairs(list or {}) do
    local key, value = tostring(pair):match("^([^=]+)=(.*)$")
    if not key then
      log.failure(1, string.format("--arg %s is not k=v", tostring(pair)), USAGE)
    end
    out[key] = value
  end
  return out
end

local function run(ctx)
  local root = root_of(ctx)
  local verb = table.remove(ctx.positional, 1)
  if not verb then
    log.failure(1, "run needs a verb", USAGE)
  end
  if not exporter.spec(verb) then
    log.failure(1, string.format("%s is not an exporter verb", verb),
      "run `kwik exporter verbs` for the list")
  end
  return send(ctx, root, verb, arg_pairs(args.list(ctx, "arg")), verb)
end

local function ping(ctx)
  local root = root_of(ctx)
  return send(ctx, root, "ping", {}, "the panel answered")
end

-- ---------------------------------------------------------------------------
-- the export shortcuts
-- ---------------------------------------------------------------------------

-- export — publish the named pages. `--all` drops the page list and lets the
-- panel publish every selection it holds, which is the only way to reach psd
-- files the CLI was never told about.
local function export(ctx)
  local root = root_of(ctx)
  local flags = export_flags(ctx)
  local pages = ctx.positional
  local all = args.bool(ctx, "all")

  if not all and #pages == 0 then
    log.failure(1, "export needs page names, or --all", USAGE)
  end

  return send(ctx, root, "export.selections", {
    selections = selections(pages),
    all = all,
    images = flags.images,
    code = flags.code,
    thumbnails = flags.thumbnails,
  }, "published")
end

-- publish — the same verb, for every selection the panel holds
local function publish(ctx)
  local root = root_of(ctx)
  local flags = export_flags(ctx)
  return send(ctx, root, "export.selections", {
    selections = {},
    all = true,
    images = flags.images,
    code = flags.code,
    thumbnails = flags.thumbnails,
  }, "published")
end

local function code(ctx)
  local root = root_of(ctx)
  return send(ctx, root, "export.code", {
    skipScenes = args.bool(ctx, "skip-scenes"),
  }, "code exported")
end

local function images(ctx)
  local root = root_of(ctx)
  return send(ctx, root, "export.images", {
    selectionOnly = args.bool(ctx, "selection-only"),
  }, "images exported")
end

-- ---------------------------------------------------------------------------
-- launch / serve
-- ---------------------------------------------------------------------------

-- launch — start Photoshop, and remember the path so the next invocation does
-- not have to resolve it again (the same idea as the Simulator's manifest path).
local function launch(ctx)
  local root = args.value(ctx, "project", ".")
  local manifest = project.load(root)
  local path = photoshop.resolve(args.value(ctx, "path", nil),
    manifest and manifest.photoshop and manifest.photoshop.path)

  if not path then
    log.failure(11, "cannot find Adobe Photoshop", photoshop.hint())
  end

  if photoshop.running() then
    log.ok("Photoshop is already running (%s)", photoshop.name(path))
  else
    log.step("launching %s", photoshop.name(path))
    local ok, err = photoshop.launch(path)
    if not ok then
      log.failure(11, "cannot launch " .. path .. ": " .. tostring(err),
        "open it by hand, then re-run this command")
    end
    log.ok("launched %s", path)
  end

  -- Remember the path only in a project; `kwik exporter launch` outside one is
  -- allowed (it is how you get a project open in the first place).
  if manifest then
    manifest.photoshop = { path = path }
    project.save(root, manifest)
  end

  log.note("now open the Kwik Exporter panel, then: kwik exporter status")
  return 0
end

-- serve — the loopback HTTP API, for tools and agents (PROTOCOL.md §3).
--
-- The Go host owns the server; this loop only prints its events, because Lua
-- owns the CLI's output. Events arrive until Ctrl-C, which the host turns into
-- a `stopped` event so the loop ends cleanly.
local function serve(ctx)
  local root = root_of(ctx)
  local port = tonumber(args.value(ctx, "port", nil)) or 8790
  local json = args.bool(ctx, "json")

  local handle, err = kwik.exporter.serve_start({
    port = port,
    root = root,
    project = root,
    verbs = exporter.catalog(),
  })
  if not handle then
    log.failure(10, "cannot start the exporter API: " .. tostring(err))
  end

  local listening = port
  while true do
    local event = kwik.exporter.serve_wait(handle, 500)
    if event then
      if json then
        print(kwik.json_encode(event))
      elseif event.kind == "listen" then
        listening = event.port
        log.step("exporter API on http://127.0.0.1:%d (Ctrl-C to stop)", event.port)
        log.note("GET /exporter/status, GET /exporter/verbs, POST /exporter/enqueue")
      elseif event.kind == "request" then
        log.note("%s %s → %d (%dms)", event.method, event.path, event.status, event.ms)
      elseif event.kind == "enqueue" then
        log.step("%s → %s", tostring(event.verb), tostring(event.id))
      elseif event.kind == "answered" then
        log.ok("%s answered (%s)", tostring(event.verb), event.ok and "ok" or "failed")
      elseif event.kind == "stopped" then
        if not json then
          log.note("stopped")
        end
        break
      end
    end
  end

  kwik.exporter.serve_stop(handle)
  if not json then
    log.ok("exporter API stopped (was on port %d)", listening)
  end
  return 0
end

-- ---------------------------------------------------------------------------
-- dispatch
-- ---------------------------------------------------------------------------

function M.run(ctx)
  local verb = table.remove(ctx.positional, 1)

  if args.bool(ctx, "help") then
    print(USAGE)
    return 0
  end
  if verb == nil then
    log.failure(1, "exporter needs a subcommand", USAGE)
  end

  local handler = VERBS[verb]
  if not handler then
    log.failure(1, string.format("unknown exporter command %q", verb), USAGE)
  end
  return M[handler](ctx)
end

-- The named handlers are exported for the specs, which drive them directly when
-- a case needs a prepared mailbox rather than a full CLI invocation.
M.status = status
M.verbs = verbs
M.run_verb = run
M.ping = ping
M.export = export
M.publish = publish
M.code = code
M.images = images
M.launch = launch
M.serve = serve

return M
