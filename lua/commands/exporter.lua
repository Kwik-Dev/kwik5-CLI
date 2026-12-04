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
local panelconfig = require("lib.panelconfig")
local log = require("lib.log")
local photoshop = require("lib.photoshop")
local project = require("lib.project")

local M = {}

local VERBS = {
  status = "status",
  verbs = "verbs",
  ping = "ping",
  run = "run_verb",
  export = "export",
  publish = "publish",
  code = "code",
  images = "images",
  result = "result",
  open = "open_folder",
  history = "history",
  project = "project_group",
  book = "book_group",
  launch = "launch",
  serve = "serve",
  config = "config",
}

local USAGE = table.concat({
  "usage: kwik exporter status [--path <Photoshop.app>] [--json]",
  "       kwik exporter verbs [--json]",
  "       kwik exporter ping [--wait <s>] [--dry-run] [--json]",
  "       kwik exporter run <verb> [--arg k=v | --arg k:=<json>] ... [--wait <s>] [--dry-run] [--json]",
  "       kwik exporter export <page>... [--images] [--code] [--thumbnails] [--all] [--wait <s>] [--dry-run]",
  "       kwik exporter publish [--images] [--code] [--thumbnails] [--wait <s>] [--dry-run]",
  "       kwik exporter code [--skip-scenes] [--wait <s>] [--dry-run]",
  "       kwik exporter images [--selection-only] [--wait <s>] [--dry-run]",
  "       kwik exporter result <id> [--json]",
  "",
  "       kwik exporter open <folder>        (Photoshop Files ▸ Open; a History entry is one)",
  "       kwik exporter history              (the History tab)",
  "       kwik exporter project open <root>  (Settings ▸ Select Folder)",
  "       kwik exporter project show [root|book]",
  "       kwik exporter project new <dest> [--orientation <o>] [--book <b>] [--with-sample]",
  "       kwik exporter book select <path>   (Solar2D Project ▸ Select Book)",
  "       kwik exporter book new <name>      (Settings ▸ New Book)",
  "",
  "       kwik exporter launch [--path <Photoshop.app>]",
  "       kwik exporter serve [--port <n>] [--json]",
  "",
  "       kwik exporter config                 the folders the panel will open",
  "       kwik exporter config write [--book <b>] [--psd <path>] [--root <path>]",
  "       kwik exporter config clear           forget them",
  "                        [--data-dir <path> | --storage <path>] [--json]",
  "",
  "  --arg k=v    a string; --arg k:=<json> a real value (false, 3, [a,b]), which",
  "               is the only way to send the booleans and arrays the verbs take.",
  "  --wait <s>   seconds to wait for the panel (default " .. tostring(120) .. ").",
  "               --wait 0 queues the command and returns at once, so the panel",
  "               does not have to be open yet; read it later with `exporter result`.",
}, "\n       ")

-- ---------------------------------------------------------------------------
-- shared
-- ---------------------------------------------------------------------------

-- manifest_book(root) -> the project's book name, or "", for the HTTP status doc
local function manifest_book(root)
  local manifest = project.load(root)
  return (manifest and manifest.book) or ""
end

-- root_of(ctx) -> the project root, or exit 9
local function root_of(ctx)
  local root = args.value(ctx, "project", ".")
  project.require_project(root, "the exporter commands drive a kwik project")
  return root
end

-- wait_flag(ctx) -> the --wait value, nil when the flag was absent, or a usage
-- failure. A supplied-but-invalid value must not silently become the default:
-- `--wait abc` would otherwise look like a 120-second hang.
local function wait_flag(ctx)
  local raw = args.value(ctx, "wait", nil)
  if raw == nil then
    return nil
  end
  local seconds = tonumber(raw)
  if seconds == nil or seconds < 0 then
    log.failure(1, string.format("--wait must be a non-negative number, got %q", tostring(raw)), USAGE)
  end
  return seconds
end

-- wait_of(ctx) -> seconds to wait for the panel's answer
local function wait_of(ctx)
  local seconds = wait_flag(ctx)
  if seconds == nil then
    return exporter.DEFAULT_WAIT
  end
  return seconds
end

-- report(ctx, result) -> exit code, printing either the JSON envelope or a
-- human summary. A plugin-side failure (ok=false) prints the panel's own message
-- and maps to exit 3: the CLI worked, the panel refused.
local function report(ctx, result, label)
  if args.bool(ctx, "json") then
    -- The panel's own JSON when we have it: Lua cannot tell an empty array from
    -- an empty table, so a re-encode would turn "psds": [] into "psds": {}.
    print(result._json or kwik.json_encode(result))
    return exporter.code_for(result)
  end

  for _, line in ipairs(result.log or {}) do
    log.note("%s", tostring(line))
  end

  local code = exporter.code_for(result)
  if code == 0 then
    if result.status == "queued" then
      log.ok("queued %s as %s", tostring(result.verb), tostring(result.id))
      log.note("read it with: kwik exporter result %s", tostring(result.id))
    else
      log.ok("%s", label or "done")
    end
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

  -- One sweep per command keeps the mailbox from accumulating stale entries
  -- without a read-only `status` ever deleting anything (PROTOCOL.md §2.6).
  exporter.sweep(root)

  local wait = wait_of(ctx)
  if wait > 0 then
    exporter.require_panel(root)
  end

  -- The mailbox is ours, so keep it out of the project's git status - but only
  -- once a command is actually going out. Placed here rather than earlier so a
  -- refused one (a stale panel, a bad --wait) cannot rewrite a tracked file.
  project.ensure_gitignored(root, project.MAILBOX_IGNORE)

  local result, err = exporter.send(root, verb, verb_args, wait)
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
    -- The panel reports the Photoshop version only when it can read it; printing
    -- an empty one reads as a broken value rather than an absent one.
    local about = { "plugin " .. tostring(plugin.plugin) }
    if plugin.photoshop and plugin.photoshop ~= "" then
      about[#about + 1] = "Photoshop " .. tostring(plugin.photoshop)
    end
    about[#about + 1] = string.format("heartbeat %ss ago", tostring(plugin.heartbeat_age_s))
    log.ok("exporter panel connected (%s)", table.concat(about, ", "))

    if plugin.active_document and plugin.active_document ~= "" then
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

-- arg_pairs(list, spec) -> a table of --arg values
--
-- `--arg k=v` sends a string, which is the safe default: a page number that
-- happens to look numeric must not silently become a number. `--arg k:=<json>`
-- sends the parsed value, and is the only way to express a boolean, a number or
-- an array — without it `--arg selectionOnly=false` transmits the string
-- "false", which is truthy in the panel's JS, and an array argument cannot be
-- sent at all. The catalog already knows each argument's type, so using `=` for
-- something that is not a string gets a warning rather than silence.
local function arg_pairs(list, spec)
  local out = {}
  for _, pair in ipairs(list or {}) do
    local key, op, value = tostring(pair):match("^([^:=]+)(:?=)(.*)$")
    if not key then
      log.failure(1, string.format("--arg %s is not k=v", tostring(pair)), USAGE)
    end

    if op == ":=" then
      local decoded, derr = kwik.json_decode(value)
      if derr then
        log.failure(1, string.format("--arg %s:=%s is not valid JSON: %s", key, value, tostring(derr)), USAGE)
      end
      out[key] = decoded
    else
      out[key] = value
      local want = exporter.arg_type(spec, key)
      if want and want ~= "string" then
        log.warn("--arg %s is a %s; use --arg %s:=<json> to send a real one", key, want, key)
      end
    end
  end
  return out
end

local function run(ctx)
  local root = root_of(ctx)
  local verb = table.remove(ctx.positional, 1)
  if not verb then
    log.failure(1, "run needs a verb", USAGE)
  end
  local spec = exporter.spec(verb)
  if not spec then
    log.failure(1, string.format("%s is not an exporter verb", verb),
      "run `kwik exporter verbs` for the list")
  end

  -- The HTTP layer returns 400 for this; the CLI says so before writing a
  -- command, rather than letting the panel reject it (or waiting for one).
  local verb_args = arg_pairs(args.list(ctx, "arg"), spec)
  local missing = exporter.missing_args(spec, verb_args)
  if #missing > 0 then
    log.failure(1, string.format("%s requires --arg %s", verb,
      table.concat(missing, " --arg ")), USAGE)
  end

  return send(ctx, root, verb, verb_args, verb)
end

local function ping(ctx)
  local root = root_of(ctx)
  return send(ctx, root, "ping", {}, "the panel answered")
end

-- ---------------------------------------------------------------------------
-- the panel's own menus, by name
--
-- These are the settings and menu actions, spelled the way the panel groups
-- them. Each is a thin alias onto a verb, because someone who knows the panel
-- should not have to learn verb names before the CLI is usable — and someone who
-- knows the verbs should not care that these exist.
-- ---------------------------------------------------------------------------

-- open — Photoshop Files ▸ Open, and the History tab's entries: a History entry
-- *is* a psd folder path, so one command covers both.
local function open_folder(ctx)
  local root = root_of(ctx)
  local folder = table.remove(ctx.positional, 1)
  if not folder then
    log.failure(1, "open needs a folder (a History entry is one)", USAGE)
  end
  return send(ctx, root, "psd.scan", { folder = folder }, "folder opened")
end

local function history(ctx)
  local root = root_of(ctx)
  return send(ctx, root, "history.list", {}, "history listed")
end

-- project — Settings ▸ Select Folder / Show Folder / New Project.
local function project_group(ctx)
  local root = root_of(ctx)
  local action = table.remove(ctx.positional, 1)

  if action == "open" then
    local dest = table.remove(ctx.positional, 1)
    if not dest then
      log.failure(1, "project open needs a project root path", USAGE)
    end
    return send(ctx, root, "project.open", { root = dest }, "project opened")
  end

  if action == "show" then
    local what = table.remove(ctx.positional, 1) or "root"
    return send(ctx, root, "project.show", { what = what }, "revealed")
  end

  if action == "new" then
    local dest = table.remove(ctx.positional, 1)
    if not dest then
      log.failure(1, "project new needs a destination path", USAGE)
    end
    return send(ctx, root, "project.new", {
      dest = dest,
      orientation = args.value(ctx, "orientation", nil),
      book = args.value(ctx, "book", nil),
      withSample = args.bool(ctx, "with-sample"),
    }, "project created")
  end

  log.failure(1, string.format("unknown project action %q", tostring(action)),
    "project open, project show, project new")
end

-- book — Solar2D Project ▸ Select Book and Settings ▸ New Book.
local function book_group(ctx)
  local root = root_of(ctx)
  local action = table.remove(ctx.positional, 1)

  if action == "select" then
    local path = table.remove(ctx.positional, 1)
    if not path then
      log.failure(1, "book select needs a book folder path", USAGE)
    end
    return send(ctx, root, "book.select", { path = path }, "book selected")
  end

  if action == "new" then
    local name = table.remove(ctx.positional, 1)
    if not name then
      log.failure(1, "book new needs a name", USAGE)
    end
    return send(ctx, root, "book.new", { name = name }, "book created")
  end

  log.failure(1, string.format("unknown book action %q", tostring(action)),
    "book select, book new")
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

  -- `--all` means "every selection the panel holds", so the page list is
  -- dropped rather than sent alongside a flag that overrides it.
  return send(ctx, root, "export.selections", {
    selections = all and {} or selections(pages),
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

-- result — read a queued command's answer (§3.5).
--
-- A fire-and-forget command is answered at the panel's next poll, which may be
-- minutes later, so this is a read rather than a wait: no result yet is exit 12
-- with the status hint, not a failure of the command itself.
local function result(ctx)
  local root = root_of(ctx)
  local id = table.remove(ctx.positional, 1)
  if not id then
    log.failure(1, "result needs an id", USAGE)
  end

  local stored = exporter.take(root, id)
  if not stored then
    if args.bool(ctx, "json") then
      print(kwik.json_encode({ protocol = exporter.PROTOCOL, id = id, status = "pending" }))
      return 12
    end
    log.failure(12, string.format("no result for %s yet", id),
      "the panel may not have run it — check with: kwik exporter status")
  end

  return report(ctx, stored, stored.verb or "done")
end

-- ---------------------------------------------------------------------------
-- launch / serve
-- ---------------------------------------------------------------------------

-- launch — start Photoshop, and remember the path so the next invocation does
-- not have to resolve it again (the same idea as the Simulator's manifest path).
local function launch(ctx)
  local root = args.value(ctx, "project", ".")
  local manifest = project.load(root)
  local path, source = photoshop.resolve(args.value(ctx, "path", nil),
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

  -- Remember the path only in a project, and only when discovery found it:
  -- `kwik exporter launch` outside one is allowed (it is how you get a project
  -- open in the first place), but a `--path` typed once — or a
  -- KWIK_PHOTOSHOP_PATH exported for one run — must not become the project's
  -- default. `lib/sim` follows the same rule for `--solar2d` (SPEC §8).
  if manifest and photoshop.rememberable(source) then
    if not manifest.photoshop or manifest.photoshop.path ~= path then
      manifest.photoshop = { path = path }
      project.save(root, manifest)
    end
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
  local json = args.bool(ctx, "json")

  local port = 8790
  local raw_port = args.value(ctx, "port", nil)
  if raw_port ~= nil then
    port = tonumber(raw_port)
    if port == nil or port < 0 or port > 65535 then
      log.failure(1, string.format("--port must be a number 0-65535, got %q", tostring(raw_port)), USAGE)
    end
  end

  -- Serving is the one command that lives long enough to keep the mailbox tidy.
  local swept = exporter.sweep(root)
  if not json and (swept.commands > 0 or swept.results > 0) then
    log.note("swept %d stale command(s) and %d old result(s)", swept.commands, swept.results)
  end

  local handle, err = kwik.exporter.serve_start({
    port = port,
    root = root,
    project = root,
    version = kwik.host_version(),
    book = manifest_book(root),
    photoshop_process = photoshop.PROCESS,
    verbs = exporter.catalog(),
  })
  if not handle then
    -- A taken port is an environment conflict, not a CLI bug (exit 10).
    log.failure(3, "cannot start the exporter API: " .. tostring(err),
      "another process may hold the port; try --port 0 for a free one")
  end

  local last_sweep = os.time()
  while true do
    local event, werr = kwik.exporter.serve_wait(handle, 500)
    if not event and werr then
      break
    end
    if event then
      if json then
        print(kwik.json_encode(event))
      elseif event.kind == "listen" then
        log.step("exporter API on http://127.0.0.1:%d (Ctrl-C to stop)", event.port)
        log.note("GET /exporter/status, GET /exporter/verbs, POST /exporter/enqueue")
      elseif event.kind == "request" then
        log.note("%s %s", event.method, event.path)
      elseif event.kind == "response" then
        log.note("  → %d (%dms)", event.status, event.ms)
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

    if os.time() - last_sweep >= 10 then
      exporter.sweep(root)
      last_sweep = os.time()
    end
  end

  kwik.exporter.serve_stop(handle)
  if not json then
    log.ok("exporter API stopped")
  end
  return 0
end

-- ---------------------------------------------------------------------------
-- config — kwik.json, the folders the panel opens with
--
-- Everything else in this subcommand speaks through the mailbox, which needs the
-- panel to be loaded and polling. That is a chicken-and-egg problem on a fresh
-- Photoshop: the panel starts on whatever folder its own picker last held, and a
-- script (or an agent, or the user's own shell) cannot click one. kwik.json is
-- the way out — the panel reads it at startup, so it can be written before
-- Photoshop is even open:
--
--   kwik exporter config write          # this project, into every panel folder
--   # start Photoshop, open Window ▸ Extensions ▸ Kwik Exporter
--
-- The flag pair exists because the folder cannot always be derived: UXP stores
-- it per Photoshop version and per install channel, and a machine can carry
-- several. `--storage` overrides the UXP PluginsStorage root, `--data-dir` names
-- the PluginData folder outright (which is what the specs use, so they never
-- touch the real one).
-- ---------------------------------------------------------------------------

-- config_dirs(ctx) -> { data_dir = …, storage = … } for the discovery override
local function config_dirs(ctx)
  return {
    data_dir = args.value(ctx, "data-dir", nil),
    storage = args.value(ctx, "storage", nil),
  }
end

local function config_show(ctx)
  local dirs = config_dirs(ctx)
  local candidates = panelconfig.candidates(dirs)
  local current, err = panelconfig.read(dirs)

  if args.bool(ctx, "json") then
    local doc = {
      protocol = exporter.PROTOCOL,
      plugin = panelconfig.PLUGIN_ID,
      file = panelconfig.FILE,
      -- the folders the panel would look in, in search order
      folders = {},
      config = current and current.config or nil,
      path = current and current.path or nil,
    }
    for _, candidate in ipairs(candidates) do
      doc.folders[#doc.folders + 1] = {
        path = candidate.path,
        host = candidate.host,
        version = candidate.version,
        channel = candidate.channel,
        exists = candidate.exists,
      }
    end
    if #candidates == 0 then
      -- an empty Lua table encodes as {} — omit it rather than lie about the shape
      doc.folders = nil
      doc.found = 0
    end
    print(kwik.json_encode(doc))
    return 0
  end

  if err then
    log.fail("%s", err)
    return 1
  end

  if #candidates == 0 then
    log.warn("no UXP plugin storage found for %s", panelconfig.PLUGIN_ID)
    log.note("open Photoshop and the Kwik Exporter panel once, then re-run this")
    log.note("or point at it with --storage <UXP PluginsStorage> / --data-dir <PluginData>")
    return 0
  end

  if current then
    log.step("%s", current.path)
    local c = current.config
    log.note("root        %s", tostring(c.root or ""))
    log.note("psdFolder   %s", tostring(c.psdFolder or "(derived by the panel)"))
    log.note("book        %s", tostring(c.book or ""))
    log.note("bookFolder  %s", tostring(c.bookFolder or "(derived by the panel)"))
    if c.updatedAt then
      log.note("updatedAt   %s", tostring(c.updatedAt))
    end
  else
    log.note("no %s in any panel folder yet", panelconfig.FILE)
    log.note("write one with: kwik exporter config write")
  end

  log.note("") -- keep the folder list visually separate from the config above
  for _, candidate in ipairs(candidates) do
    -- The full path, not host/version/channel: two storage roots (a --storage
    -- override and the real one) can hold the same tuple, and then the list
    -- would look like a duplicate bug.
    log.note("%s %s", candidate.exists and "•" or "·", candidate.path)
  end
  return 0
end

local function config_write(ctx)
  local dirs = config_dirs(ctx)
  local root = args.value(ctx, "root", nil) or args.value(ctx, "project", ".")
  local manifest = project.load(root)
  if not manifest then
    log.failure(9, string.format("%s is not a kwik project", root),
      "config write records a project's folders; run it inside one, or pass --root")
  end

  local config, notes = panelconfig.from_project(root, manifest, {
    book = args.value(ctx, "book", nil),
    psd = args.value(ctx, "psd", nil),
  })

  -- The file may already be there, and may already be right: for this same root,
  -- inherit the fields this command could not derive (the panel records a psd
  -- folder the project layout does not predict), and carry through any key an
  -- outside writer added — the panel preserves those, and so must this.
  local extra = nil
  local previous = panelconfig.read(dirs)
  if previous and previous.config and previous.config.root == config.root then
    for _, key in ipairs({ "psdFolder", "book", "bookFolder" }) do
      if config[key] == "" and previous.config[key] then
        config[key] = previous.config[key]
      end
    end
    extra = previous.config
  end

  local written, how = panelconfig.write(config, dirs, extra)
  if not written then
    if args.bool(ctx, "json") then
      print(kwik.json_encode({ protocol = exporter.PROTOCOL, ok = false, reason = how }))
      return 12
    end
    log.failure(12, "cannot find the panel's data folder: " .. tostring(how),
      "open Photoshop and the Kwik Exporter panel once, or pass --data-dir <PluginData>")
  end

  if args.bool(ctx, "json") then
    local paths = {}
    for _, item in ipairs(written) do
      paths[#paths + 1] = item.path
    end
    print(kwik.json_encode({ protocol = exporter.PROTOCOL, ok = true, config = config, paths = paths }))
    return 0
  end

  for _, line in ipairs(notes) do
    log.warn("%s", line)
  end
  for _, item in ipairs(written) do
    log.ok("%s %s", item.created and "created" or "wrote", item.path)
  end
  log.note("root      %s", tostring(config.root))
  if config.psdFolder ~= "" then
    log.note("photoshop %s", config.psdFolder)
  end
  if config.bookFolder ~= "" then
    log.note("book      %s", config.bookFolder)
  end
  log.note("")
  log.note("start Photoshop, open Window ▸ Extensions ▸ Kwik Exporter — the panel opens")
  log.note("on these folders; the file is read at startup and watched every 2s.")
  log.note("(%s)", how)
  return 0
end

local function config_clear(ctx)
  local dirs = config_dirs(ctx)
  local result = panelconfig.clear(dirs)

  if args.bool(ctx, "json") then
    print(kwik.json_encode({
      protocol = exporter.PROTOCOL,
      ok = true,
      removed = result.removed,
      missing = result.missing,
    }))
    return 0
  end

  if #result.removed == 0 then
    log.note("nothing to clear (%d folder(s) had no %s)", #result.missing, panelconfig.FILE)
    return 0
  end
  for _, path in ipairs(result.removed) do
    log.ok("removed %s", path)
  end
  return 0
end

local function config(ctx)
  local action = table.remove(ctx.positional, 1)

  if action == nil or action == "show" then
    return config_show(ctx)
  end
  if action == "write" or action == "set" then
    return config_write(ctx)
  end
  if action == "clear" or action == "remove" then
    return config_clear(ctx)
  end
  log.failure(1, string.format("unknown config action %q", tostring(action)),
    "config, config write, config clear")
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

  -- `--json` is the machine-readable contract: nothing but the document on
  -- stdout (ISSUES #4). Every other command mutes log.* for it; the exporter never
  -- did, so a warning - such as the typed-argument hint - landed in the JSON.
  if args.bool(ctx, "json") then
    log.set_quiet(true)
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
M.result = result
M.open_folder = open_folder
M.history = history
M.project_group = project_group
M.book_group = book_group
M.launch = launch
M.serve = serve
M.config = config

return M
