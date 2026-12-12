-- commands/editor — the editor controller on the command line
-- (docs/EDITOR.md §6, ROADMAP Phase 6 A.5).
--
-- Three forms, one command table:
--
--   kwik editor                     report the running Simulator's editor server
--   kwik editor <noun> <verb> <name> [key=value…] [--flags]
--                                   run one editor command and print its result
--   kwik editor --headless          read a JSONL command stream on stdin
--
-- The controller (`lib.editor_controller`) owns the operations, the addressing
-- and the errors; this file is argv, flags, exit codes and presentation, the
-- repo's rule (AGENTS.md). The headless protocol is `lib.editor_session`.
--
-- The positional `<name>` fills the address field the row is addressed by, and
-- `key=value` positionals become the verb's `args` (docs/EDITOR.md §4.1):
--
--   kwik editor layer get readMe/en --json
--   kwik editor layer set hero width=200 --page page1
--   kwik editor class get hero --class video
--   kwik editor command add actWitch --actions '[{"command":"animation.play"}]'
--   kwik editor asset link intro.mp4 hero --class video
--   kwik editor select readMe/en
--   kwik editor select --command autoPlay --book MyBook     (one row of any table, §4.10)
--
-- Every other `--flag` is the controller's own option set, passed through with
-- its spelling (the controller accepts the dashed aliases too); a flag no row
-- reads is a usage error, so a typo cannot become a silent no-op. `--json`
-- prints the result document itself; the human form renders it.

local args = require("lib.args")
local Editor = require("lib.editor_controller")
local editor_tables = require("lib.editor_tables")
local http = require("lib.http")
local log = require("lib.log")
local session = require("lib.editor_session")

local M = {}

local DEFAULT_URL = "http://127.0.0.1:9090"

local USAGE = table.concat({
  "usage: kwik editor                       report the running Simulator's editor server",
  "       kwik editor <noun> [<verb>] [<name>] [key=value…] [--flags]",
  "       kwik editor --headless [--continue] [--out <file>]",
}, "\n       ")

local HELP = table.concat({
  "kwik editor — run one editor command, or a JSONL session (docs/EDITOR.md §4.7)",
  "",
  USAGE,
  "",
  "nouns (offline unless noted):",
  "  state                            the books, their pages, the current selection",
  "  book list | page list            the book/page scaffold",
  "  layer list|get|diff|add|set|remove",
  "  class get | class set            one class's properties",
  "  command list|add|set|remove|diff",
  "  asset list|show|check|link|unlink|sync",
  "  select|select-book|select-page|right-click|interact|screenshot   (live)",
  "",
  "flags:",
  "  --project <path>   the project root (default .)",
  "  --url <base>       the server base (default " .. DEFAULT_URL .. ")",
  "  --timeout <s>      bound a live request",
  "  --book <b>         the target's book (headless: the session default)",
  "  --page <p>         the target's page (headless: the session default)",
  "  --layer/--class/--action/--command/--asset <name>   the target's other address fields",
  "                     select/right-click address one row with one of them; a class with",
  "                     --layer filters that row (how an ambiguous class is narrowed), and",
  "                     --table <name> picks one when two addresses are given; docs/EDITOR.md §4.10)",
  "  --tab <label>      select: a tab of a selector bar — its label (Audio), its store",
  "                     (audios) or its command (selectAudioAsset). Opens the table the",
  "                     tab heads; --table assetsSelector|componentSelector|pageSelector",
  "                     picks the bar (default assetsSelector, docs/EDITOR.md §4.12)",
  "  --table <name>     select: which editor table the row is in (docs/EDITOR.md §4.10).",
  "                     Required for commandView/commandbox, whose --class names a command",
  "                     class (page.autoPlay) rather than a component class (§4.11)",
  "  --index <n>        select: the 1-based entry inside a commandbox class (docs/EDITOR.md §4.11)",
  "  --new              select: the action panel's create flow, for commandView/commandbox",
  "  --dry-run          plan a write; nothing is written",
  "  --json             print the result document",
  "  --headless         read a JSONL command stream on stdin",
  "  --continue         headless: keep reading after a failure",
  "  --out <file>       headless: tee the request+response log",
  "",
  "every other --flag is the controller's option set (--summary, --pages, --force, …);",
  "see docs/EDITOR.md §4.7 for the rows and the options each one reads",
}, "\n")

-- The nouns whose rows are `noun verb` (docs/EDITOR.md §4.7). Everything else
-- is a bare row (`state`, `select`, …) that takes an address and no verb. This
-- is the one thing argv has to know to read `kwik editor layer get hero`
-- (verb `get`, name `hero`) apart from `kwik editor select hero`; the controller
-- still validates the row and owns the route, so a mistyped verb like
-- `kwik editor layer explode` is its usage error, not a name.
local VERB_NOUNS = {
  book = true, page = true, layer = true, class = true, command = true, asset = true,
}

-- The address fields the positional `<name>`s fill, in order, per row. A row
-- that is not listed takes nothing positionally; a verb not listed falls back to
-- its noun. `out` is a flag, not an address: `kwik editor screenshot <file>` is
-- `kwik screenshot <file>`.
local POSITIONALS = {
  state = {},
  book = {},
  ["book.list"] = {},
  page = { "book" },
  ["page.list"] = { "book" },
  layer = { "layer" },
  ["layer.list"] = { "book" },
  class = { "layer" },
  command = { "command" },
  ["command.list"] = { "book" },
  asset = { "book" },
  ["asset.list"] = { "book" },
  ["asset.show"] = { "book" },
  ["asset.check"] = { "book" },
  ["asset.sync"] = { "book" },
  ["asset.link"] = { "asset", "layer" },
  ["asset.unlink"] = { "asset", "layer" },
  select = { "layer" },
  ["select-book"] = { "book" },
  ["select-page"] = { "page" },
  ["right-click"] = { "layer" },
  interact = {},
  screenshot = { "out" },
}

-- The flags this command owns; everything else is the controller's.
local OWN_FLAGS = {
  project = true, url = true, timeout = true, json = true, headless = true,
  ["continue"] = true, help = true, h = true,
  book = true, page = true, layer = true, class = true, action = true, command = true,
  asset = true, tab = true,
}

-- ---------------------------------------------------------------------------
-- flags
-- ---------------------------------------------------------------------------

local function url(ctx)
  return (args.value(ctx, "url", DEFAULT_URL)):gsub("/+$", "")
end

local function timeout(ctx)
  local raw = args.value(ctx, "timeout")
  if raw == nil then
    return nil
  end
  local n = tonumber(raw)
  if not n or n <= 0 then
    log.failure(1, "--timeout needs a positive number of seconds, got " .. tostring(raw), USAGE)
  end
  return n
end

-- live(ctx) -> { url, timeout } — the live rows always talk to the default
-- server unless --url points elsewhere, exactly as `kwik interact` does.
local function live(ctx)
  return { url = url(ctx), timeout = timeout(ctx) }
end

-- ---------------------------------------------------------------------------
-- presentation
-- ---------------------------------------------------------------------------

local function sorted_keys(t)
  local keys = {}
  for key in pairs(t) do
    keys[#keys + 1] = key
  end
  table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
  return keys
end

-- inline(entry) -> "key=value key=value" — one line for one report entry.
local function inline(entry)
  local parts = {}
  for _, key in ipairs(sorted_keys(entry)) do
    local value = entry[key]
    if type(value) ~= "table" then
      parts[#parts + 1] = tostring(key) .. "=" .. tostring(value)
    end
  end
  return table.concat(parts, " ")
end

-- render(value, indent, depth) — the human form of a result document: a scalar
-- per line, a list as its length then one line per entry, one nested object.
local function render(value, indent, depth)
  if type(value) ~= "table" or depth > 2 then
    return
  end
  for _, key in ipairs(sorted_keys(value)) do
    local item = value[key]
    if type(item) ~= "table" then
      log.note("%s%s: %s", indent, tostring(key), tostring(item))
    elseif next(item) == nil then
      log.note("%s%s: (none)", indent, tostring(key))
    elseif #item > 0 then
      log.note("%s%s: %d", indent, tostring(key), #item)
      for i, entry in ipairs(item) do
        if type(entry) == "table" then
          log.note("%s  [%d] %s", indent, i, inline(entry))
        else
          log.note("%s  [%d] %s", indent, i, tostring(entry))
        end
      end
    else
      log.note("%s%s:", indent, tostring(key))
      render(item, indent .. "  ", depth + 1)
    end
  end
end

local function print_result(result)
  log.step("%s", result.cmd)
  local address = {}
  for _, key in ipairs(editor_tables.ADDRESS_KEYS) do
    if result.target and result.target[key] then
      address[#address + 1] = key .. "=" .. tostring(result.target[key])
    end
  end
  if #address > 0 then
    log.note("target %s", table.concat(address, " "))
  end
  if result.changed then
    log.ok("changed")
  else
    log.note("no change")
  end
  for _, warning in ipairs(result.warnings or {}) do
    log.warn("%s", tostring(warning))
  end
  render(result.data, "  ", 0)
end

-- ---------------------------------------------------------------------------
-- bare `kwik editor` — the running Simulator's editor server
-- ---------------------------------------------------------------------------

local function show_panel(ctx)
  local base = url(ctx)
  local target = base .. "/health"
  local response, err = http.request("GET", target, { timeout = timeout(ctx) or http.DEFAULT_TIMEOUT })
  if not response then
    log.failure(4, "cannot reach the editor server at " .. base .. ": " .. tostring(err),
      "run with --url <base> (default " .. DEFAULT_URL
      .. "), and set env.props.httpServer = true in main.lua")
  end
  if not response.ok then
    log.failure(4, string.format("%s returned HTTP %d", target, response.status),
      "the editor panel needs the Simulator's HTTP server (main.lua: env.props.httpServer = true)")
  end

  local document = { url = base, reachable = true }
  local health = kwik.json_decode(tostring(response.body or ""))
  if type(health) == "table" then
    document.health = health
  end

  if args.bool(ctx, "json") then
    print(kwik.json_encode(document))
    return 0
  end
  log.step("editor server %s", base)
  log.note("the panel runs inside the Simulator; this command reports the server")
  log.ok("reachable")
  return 0
end

-- ---------------------------------------------------------------------------
-- `kwik editor <noun> …`
-- ---------------------------------------------------------------------------

local function command_from_argv(ctx, noun)
  local positional = ctx.positional
  local verb = nil
  local start = 2
  if VERB_NOUNS[noun] and positional[2] ~= nil then
    verb = positional[2]
    start = 3
  end

  local fields = POSITIONALS[verb and (noun .. "." .. verb) or noun] or POSITIONALS[noun]
  if fields == nil then
    -- an unknown noun: the controller owns that error (exit 1), so no
    -- positional is guessed at
    return { noun = noun, verb = verb, target = {}, args = {}, flags = {} }
  end
  local target, flags, cmd_args = {}, {}, {}
  local names = {}
  for i = start, #positional do
    local item = positional[i]
    local key, value = item:match("^([^=]+)=(.*)$")
    if key then
      cmd_args[key] = value
    else
      names[#names + 1] = item
    end
  end
  for i, name in ipairs(names) do
    local field = fields[i]
    if not field then
      log.failure(1, "unexpected argument " .. tostring(name), USAGE)
    end
    if field == "out" then
      flags.out = name
    else
      target[field] = name
    end
  end

  for _, field in ipairs(editor_tables.ADDRESS_KEYS) do
    local value = args.value(ctx, field)
    if value ~= nil then
      target[field] = value
    end
  end

  for key, value in pairs(ctx.flags) do
    if not OWN_FLAGS[key] then
      if not session.FLAGS[key] then
        log.failure(1, "unknown option --" .. tostring(key),
          "run `kwik editor --help` for the option list")
      end
      flags[key] = value
    end
  end

  return { noun = noun, verb = verb, target = target, args = cmd_args, flags = flags }
end

local function run_command(ctx, root, noun)
  local editor = Editor.attach{ project = root, live = live(ctx), timeout = timeout(ctx) }
  local result = editor:dispatch(command_from_argv(ctx, noun))

  if args.bool(ctx, "json") then
    print(kwik.json_encode(result))
    return 0
  end
  print_result(result)
  return 0
end

-- ---------------------------------------------------------------------------
-- `kwik editor --headless`
-- ---------------------------------------------------------------------------

local function run_headless(ctx, root)
  return session.run{
    root = root,
    live = live(ctx),
    timeout = timeout(ctx),
    book = args.value(ctx, "book"),
    page = args.value(ctx, "page"),
    dry_run = args.bool(ctx, "dry-run"),
    continue_on_error = args.bool(ctx, "continue"),
    out = args.value(ctx, "out"),
  }
end

-- ---------------------------------------------------------------------------

function M.run(ctx)
  if args.bool(ctx, "help") or args.bool(ctx, "h") then
    print(HELP)
    return 0
  end

  local root = args.value(ctx, "project", ".")
  if args.bool(ctx, "headless") then
    return run_headless(ctx, root)
  end
  if args.bool(ctx, "continue") then
    log.failure(1, "--continue needs --headless", USAGE)
  end

  local noun = ctx.positional[1]
  if noun == nil then
    return show_panel(ctx)
  end
  return run_command(ctx, root, noun)
end

return M
