-- lib.editor_controller — the editor command layer (docs/EDITOR.md §4).
--
-- One entry point, `ed:dispatch(cmd)`, over the extracted operation cores
-- (`lib.layer_ops`, `lib.command_ops`, `lib.asset_ops`) — the same code the
-- `kwik layer`/`command`/`asset` verbs call, so the editor and the CLI cannot
-- write differently (docs/EDITOR.md §5, D5). The live rows (select,
-- select-book, select-page, right-click, interact, screenshot) talk to the
-- running Simulator's HTTP server instead of the tree (§4.5, §8); `lua/commands/`
-- plus the JSONL session are A.5.
--
-- The contract (docs/EDITOR.md §4.2):
--
--   * `attach(ctx)` returns an independent instance — no module globals, no
--     `init`-then-hope, so two editors never share state;
--   * addresses are structural, never a rendered label: `layer` is the scene
--     path (`readMe/en`), and the editor row's own spelling is normalized once
--     (`├ en` and a bare child alias both become a scene path);
--   * a command returns a result table or raises `log.failure`
--     (`{kwikError, code, message, hint}`) — never `nil` for "not found";
--   * nothing here prints and nothing reads argv: diagnostics travel in
--     `result.warnings`;
--   * `changed` is derived from the project tree, see below.
--
-- `cmd` is `{ noun, verb, target, args, flags }` (docs/EDITOR.md §4.1, §7):
--
--   * `target` is the address: `book`, `page`, `layer` (the scene path),
--     `class`, plus `command` and `asset` (the two address fields `ed:get`
--     needs — §4.6). A missing `book` falls back the way the CLI does
--     (`env.book`, then the only book) and the operations still resolve for
--     themselves, so the controller never second-guesses their error. A missing
--     `page` means "the pages the verb chooses by itself" — every page for
--     `layer list/get/diff/add`, the `pages` option for the rest — which is what
--     keeps the CLI and the controller the same writer; `state` reports the
--     current selection (`env.page`, or the addressed page) as its own field;
--   * `args` is the verb's arguments, and an address key in `args` overrides the
--     one in `target`. For `layer set` / `class set` it is the **property map**
--     (`{ width = 200 }`, nested keys flattened to the dotted form `set`
--     understands), and the option flags are read from `flags` only;
--   * `flags` is the option set, camelCase (`dryRun`, `force`, `summary`,
--     `pages`, `unset`, `against`, `images`, `empty`, `from`, `actionsFile`,
--     `propsFile`, `prune`, `orphans`, `page`, `noAttach`, `noReplace`); a
--     kebab-case alias (`dry-run`, `props-file`, …) is accepted too.
--
-- Every row of the catalog (docs/EDITOR.md §4.7) is routed to an operation core
-- or to the live adapter; `command get` is deliberately absent, because no
-- `command_ops.get` exists yet.

local asset_ops = require("lib.asset_ops")
local command_ops = require("lib.command_ops")
local editor_tables = require("lib.editor_tables")
local http = require("lib.http")
local layer_ops = require("lib.layer_ops")
local log = require("lib.log")
local project = require("lib.project")
local scaffold = require("lib.scaffold")
local scene = require("lib.scene")

local M = {}

local Instance = {}
Instance.__index = Instance

-- ---------------------------------------------------------------------------
-- the catalog (docs/EDITOR.md §4.7, closed)
-- ---------------------------------------------------------------------------

-- `default` is the verb a noun without one means, matching the CLI's default.
local ROUTES = {
  state = { verbs = {} },
  book = { default = "list", verbs = { list = true } },
  page = { default = "list", verbs = { list = true } },
  layer = { default = "list", verbs = {
    list = true, get = true, diff = true, add = true, set = true, remove = true,
  } },
  class = { default = "get", verbs = { get = true, set = true } },
  command = { default = "list", verbs = {
    list = true, add = true, set = true, remove = true, diff = true,
  } },
  asset = { default = "list", verbs = {
    list = true, show = true, check = true, link = true, unlink = true, sync = true,
  } },

  -- live rows (docs/EDITOR.md §4.7): each is a bare noun, because it names a
  -- transport, not a verb, and each needs `ctx.live`
  select = { verbs = {} },
  ["select-book"] = { verbs = {} },
  ["select-page"] = { verbs = {} },
  ["right-click"] = { verbs = {} },
  interact = { verbs = {} },
  screenshot = { verbs = {} },
}

-- The rows that write. Everything else is a read, and `changed` is false.
local WRITES = {
  ["layer.add"] = true, ["layer.set"] = true, ["layer.remove"] = true,
  ["class.set"] = true,
  ["command.add"] = true, ["command.set"] = true, ["command.remove"] = true,
  ["asset.link"] = true, ["asset.unlink"] = true, ["asset.sync"] = true,
}

-- Address fields each row needs. A missing one is a usage error (exit 1) here,
-- not a nil concatenation inside the ops (docs/EDITOR.md §4.2.3, §4.4).
local REQUIRED = {
  ["layer.add"] = { "layer" },
  ["layer.get"] = { "layer" },
  ["layer.set"] = { "layer" },
  ["layer.remove"] = { "layer" },
  ["layer.diff"] = { "layer" },
  ["command.add"] = { "command" },
  ["command.set"] = { "command" },
  ["command.remove"] = { "command" },
  ["command.diff"] = { "command" },
  ["asset.link"] = { "asset", "layer", "class" },
  ["asset.unlink"] = { "asset", "layer", "class" },
}

local NOUNS = {}
for noun in pairs(ROUTES) do
  NOUNS[#NOUNS + 1] = noun
end
table.sort(NOUNS)

local function verb_names(noun)
  local out = {}
  for verb in pairs(ROUTES[noun].verbs) do
    out[#out + 1] = verb
  end
  table.sort(out)
  return out
end

-- ---------------------------------------------------------------------------
-- reading the command table
-- ---------------------------------------------------------------------------

-- `target` and `args` both carry addresses; `args` wins (docs/EDITOR.md §4.1).
-- The field set is `lib.editor_tables.ADDRESS_KEYS`'s, shared with the JSONL
-- session and the argv layer so a new field (§4.10's `action`) cannot reach one
-- and not the others.

local function flag(cmd, ...)
  local flags = cmd.flags
  if type(flags) ~= "table" then
    return nil
  end
  for i = 1, select("#", ...) do
    local key = select(i, ...)
    if flags[key] ~= nil then
      return flags[key]
    end
  end
  return nil
end

-- field(cmd, …) reads an argument by any of its spellings: `args` first (the
-- verb's own arguments), then `flags` (the option set), so both the command
-- table's shape and the option shape reach the same operation.
local function field(cmd, ...)
  local args = cmd.args
  if type(args) == "table" then
    for i = 1, select("#", ...) do
      local key = select(i, ...)
      if args[key] ~= nil then
        return args[key]
      end
    end
  end
  return flag(cmd, ...)
end

local function bool_field(cmd, ...)
  return field(cmd, ...) == true
end

local function string_field(cmd, ...)
  local value = field(cmd, ...)
  if value == nil or value == true or value == false then
    return nil
  end
  return tostring(value)
end

local function string_flag(cmd, ...)
  local value = flag(cmd, ...)
  if value == nil or value == true or value == false then
    return nil
  end
  return tostring(value)
end

-- list_field(cmd, …) -> an array of strings; a JSON array, or one string.
local function list_field(cmd, ...)
  local value = field(cmd, ...)
  if type(value) == "table" then
    local out = {}
    for _, item in ipairs(value) do
      out[#out + 1] = tostring(item)
    end
    return out
  end
  if value == nil or value == true or value == false then
    return {}
  end
  return { tostring(value) }
end

local function list_flag(cmd, ...)
  local value = flag(cmd, ...)
  if type(value) == "table" then
    local out = {}
    for _, item in ipairs(value) do
      out[#out + 1] = tostring(item)
    end
    return out
  end
  if value == nil or value == true or value == false then
    return {}
  end
  return { tostring(value) }
end

-- split_flag(cmd, …) -> a list option: a JSON array, or one comma/space
-- separated string (`--pages a,b`, `--unset a`), the CLI's own spelling.
local function split_flag(cmd, ...)
  local out = {}
  for _, value in ipairs(list_flag(cmd, ...)) do
    for _, name in ipairs(scaffold.split_pages(value)) do
      out[#out + 1] = name
    end
  end
  return out
end

local function number_field(cmd, name)
  local raw = field(cmd, name)
  if raw == nil then
    return nil
  end
  local n = tonumber(raw)
  if not n then
    log.failure(1, "--" .. name .. " needs a number, got " .. tostring(raw), layer_ops.USAGE)
  end
  return n
end

-- ---------------------------------------------------------------------------
-- addressing (docs/EDITOR.md §4.3)
-- ---------------------------------------------------------------------------

-- The editor's layer table renders a nested layer as a row label (`├ en`); the
-- tree glyphs and their spacing are input noise, stripped once, and never
-- matched against a name (docs/EDITOR.md Appendix B.8).
local LABEL_GLYPHS = { "├", "└", "┌", "┐", "┘", "┼", "┬", "┴", "┤", "│", "─" }

local function strip_label(name)
  local out = name:gsub("^%s+", "")
  local again = true
  while again do
    again = false
    for _, glyph in ipairs(LABEL_GLYPHS) do
      if out:sub(1, #glyph) == glyph then
        out = out:sub(#glyph + 1):gsub("^%s+", "")
        again = true
      end
    end
  end
  return (out:gsub("%s+$", ""))
end

-- child_path(src, name) -> "parent/child" | nil
--
-- The first nested layer whose bare name is `name`. `scene.find` matches a
-- top-level name or a full path, so this is the one lookup it does not do.
local function child_path(src, name)
  local function walk(entries, prefix)
    for _, e in ipairs(entries or {}) do
      local path = prefix and (prefix .. "/" .. e.name) or e.name
      for _, c in ipairs(e.children or {}) do
        if c.name == name then
          return path .. "/" .. c.name
        end
      end
      local deeper = walk(e.children, path)
      if deeper then
        return deeper
      end
    end
    return nil
  end
  return walk(scene.parse(src) or {}, nil)
end

-- layer_alias(root, book, page, name) -> scene path | nil
--
-- A bare child (`en`) is the editor row's spelling; the canonical address is the
-- scene path (`readMe/en`, SPEC.md §26.3). Resolved against the target page, or
-- against the book's pages when none is named. An alias that matches two
-- different paths is left as typed, and the operation reports the miss.
local function layer_alias(root, book, page, name)
  if not book or name:find("/", 1, true) then
    return nil
  end
  local pages = page and { page } or (scaffold.index_names(root, book) or {})
  local found
  for _, candidate in ipairs(pages) do
    local src = kwik.fs.read(scaffold.book_dir(root, book) .. "/" .. candidate .. ".lua")
    if src then
      if scene.find(src, name) then
        return nil -- a top-level layer: the name is already canonical
      end
      local path = child_path(src, name)
      if path then
        if found and found ~= path then
          return nil -- ambiguous across pages
        end
        found = path
      end
    end
  end
  return found
end

local function address_value(cmd, key)
  local value
  local args = cmd.args
  if type(args) == "table" and args[key] ~= nil then
    value = args[key]
  else
    local target = cmd.target
    if type(target) == "table" then
      value = target[key]
    end
  end
  if value == nil then
    return nil
  end
  if type(value) ~= "string" or value == "" then
    log.failure(1, key .. " must be a non-empty string, got " .. tostring(value),
      editor_tables.address_hint())
  end
  return value
end

-- address(root, cmd) -> the normalized target
--
-- `page` stays as addressed: a target without one means "whatever pages the
-- operation defaults to", which is the CLI's own behaviour (`layer list` reads
-- every page, `layer set` asks for `--pages`). Resolving it from `env.page` here
-- would narrow a read the verb does not narrow, and the equality with the verb's
-- `--json` document (docs/EDITOR-TESTING §3.5) would fail.
local function address(root, cmd)
  local book = address_value(cmd, "book")
  local page = address_value(cmd, "page")
  local layer = address_value(cmd, "layer")

  if not book then
    book = scaffold.resolve_book(root, {})
  end
  if layer then
    layer = strip_label(layer)
    layer = layer_alias(root, book, page, layer) or layer
  end

  return {
    book = book,
    page = page,
    layer = layer,
    class = address_value(cmd, "class"),
    action = address_value(cmd, "action"),
    command = address_value(cmd, "command"),
    asset = address_value(cmd, "asset"),
    tab = address_value(cmd, "tab"),
  }
end

-- ---------------------------------------------------------------------------
-- `changed` — derived from the tree, not from the report
-- ---------------------------------------------------------------------------
--
-- No operation reports "I changed something": replacing a file and rewriting it
-- with the identical bytes are both a successful write, and `--dry-run` reports
-- a plan without writing. So `changed` is derived by snapshotting the tree the
-- offline writers can touch (`Solar2D/App` holds every scene, layer, command,
-- model and asset file) before the call and comparing it after. A read never
-- snapshots; a `--dry-run` is `false` by definition (docs/EDITOR.md §4.2.6–7).
local function snapshot(root)
  local out = {}
  local function walk(dir)
    for _, name in ipairs(kwik.fs.list(dir) or {}) do
      local path = dir .. "/" .. name
      if kwik.fs.is_dir(path) then
        walk(path)
      else
        out[path] = kwik.fs.read(path)
      end
    end
  end
  walk(root .. "/Solar2D/App")
  return out
end

local function tree_changed(before, now)
  for path, content in pairs(before) do
    if now[path] ~= content then
      return true
    end
  end
  for path in pairs(now) do
    if before[path] == nil then
      return true
    end
  end
  return false
end

-- ---------------------------------------------------------------------------
-- option assembly
-- ---------------------------------------------------------------------------

local function dry_run(cmd)
  return bool_field(cmd, "dryRun", "dry-run")
end

-- pages_opts(cmd, addr) -> { pages, named }
--
-- The target's page is the page to work on; without one, the `pages` option is
-- how several pages are addressed at once. `named` (the CLI's positionals) is
-- always empty: a command table has no positionals.
local function pages_opts(cmd, addr)
  return {
    pages = addr.page and { addr.page } or split_flag(cmd, "pages"),
    named = {},
  }
end

local function layer_opts(cmd, addr, verb)
  local opts = pages_opts(cmd, addr)
  opts.book = addr.book
  opts.layer = addr.layer
  opts.class = addr.class
  opts.dry_run = dry_run(cmd)
  opts.verb = verb
  return opts
end

local function command_opts(cmd, addr, verb)
  local opts = pages_opts(cmd, addr)
  opts.book = addr.book
  opts.command = addr.command
  opts.dry_run = dry_run(cmd)
  opts.force = bool_field(cmd, "force")
  opts.verb = verb
  return opts
end

local function asset_opts(cmd, addr)
  return {
    book = addr.book,
    folder = string_field(cmd, "folder"),
    page = addr.page,
    dry_run = dry_run(cmd),
  }
end

-- properties(cmd) -> { {key, value}, … } — the `layer set` / `class set` pairs
--
-- `args` is the property map; an address key is not a property. A nested table
-- becomes the dotted form `set` understands (`layerOptions = { deltaX = 40 }` →
-- `layerOptions.deltaX`), and the keys are sorted so the written file is
-- deterministic whatever order JSON arrived in. The asset shortcut's `folder`
-- is a flag rather than an argument, because `folder` is a real class property
-- (`video_png`).
local function flatten_property(key, value, out)
  if type(value) == "table" then
    local keys = {}
    for k in pairs(value) do
      keys[#keys + 1] = k
    end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    for _, k in ipairs(keys) do
      flatten_property(key .. "." .. tostring(k), value[k], out)
    end
    return
  end
  if value == nil then
    return
  end
  out[#out + 1] = { key = key, value = tostring(value) }
end

local function properties(cmd)
  local out = {}
  local args = cmd.args
  if type(args) ~= "table" then
    return out
  end
  local keys = {}
  for key in pairs(args) do
    if not editor_tables.is_address(key) then
      keys[#keys + 1] = key
    end
  end
  table.sort(keys)
  for _, key in ipairs(keys) do
    flatten_property(key, args[key], out)
  end
  return out
end

-- classes_field(cmd, addr) — the classes a `layer add` generates: the `classes`
-- list, or the one class an address names.
local function classes_field(cmd, addr)
  local list = list_field(cmd, "classes")
  if #list > 0 then
    return list
  end
  if addr.class then
    return { addr.class }
  end
  return {}
end

-- actions_map(cmd) -> the `layer add --action key=value` bindings as a table.
-- A malformed command is a usage error, never a Lua error deeper in the render.
local function actions_map(cmd)
  local value = field(cmd, "actions")
  if value == nil then
    return nil
  end
  if type(value) ~= "table" then
    log.failure(1, "actions must be an object of key = command",
      'actions = { onTap = "actWitch" }')
  end
  return value
end

-- actions_field(cmd) -> the JSON text `command add`/`set` consume
--
-- An action list may arrive decoded (a JSON array or the editor's
-- `{ name, actions }` object) or as the JSON text the CLI flag takes; decoded,
-- it is re-encoded so the operation's own validation reads it.
local function actions_field(cmd)
  local value = field(cmd, "actions")
  if value == nil then
    return nil
  end
  if type(value) == "table" then
    local encoded, err = kwik.json_encode(value)
    if not encoded then
      log.failure(1, "cannot encode the action list: " .. tostring(err), command_ops.USAGE)
    end
    return encoded
  end
  if value == true or value == false then
    log.failure(1, "--actions needs a JSON list", command_ops.USAGE)
  end
  return tostring(value)
end

-- strip_sources(report) — the file sources are the presentation's, not the
-- report's: `commands/layer.lua` drops them from `--json` too (they print under
-- `--content`), and the equality with the CLI document depends on it.
local function strip_sources(report)
  for _, page in ipairs(report.pages or {}) do
    for _, file in ipairs(page.files or {}) do
      file.src = nil
    end
  end
  return report
end

-- ---------------------------------------------------------------------------
-- the operations
-- ---------------------------------------------------------------------------

local HANDLERS = {}

-- book_list(root) -> the `kwik book list --json` document: an array of
-- `{ book, pages = { { name, inIndex, onDisk } } }`.
local function book_list(root)
  local out = {}
  for _, book in ipairs(scaffold.books(root)) do
    local pages = {}
    for _, page in ipairs(scaffold.list_pages(root, book)) do
      pages[#pages + 1] = { name = page.name, inIndex = page.index, onDisk = page.disk }
    end
    out[#out + 1] = { book = book, pages = pages }
  end
  return out
end

local function has_book(list, name)
  for _, entry in ipairs(list) do
    if entry.book == name then
      return entry
    end
  end
  return nil
end

-- state — the books, their pages and the current selection
--
-- `book`/`page` are the selection: the addressed book/page, or what
-- `env.book`/`env.page` name (or the only book when there is one). A selection
-- that names nothing is reported in `warnings` rather than raised, because
-- "which book is selected" is exactly the question `state` answers.
HANDLERS.state = function(root, cmd, addr, warnings)
  local books = book_list(root)
  local selection = addr.page or scaffold.env_value(root, "page")
  local data = { book = addr.book, page = selection, books = books }

  local env_book = scaffold.env_value(root, "book")
  local selected = addr.book and has_book(books, addr.book) or nil
  if env_book and not selected then
    warnings[#warnings + 1] = "env.book is " .. env_book .. ", which is not a book of " .. root
  end
  local env_page = scaffold.env_value(root, "page")
  if env_page and selected then
    local known = false
    for _, entry in ipairs(selected.pages) do
      if entry.name == env_page then
        known = true
      end
    end
    if not known then
      warnings[#warnings + 1] = "env.page is " .. env_page .. ", which is not a page of " .. addr.book
    end
  end

  return data
end

HANDLERS["book.list"] = function(root)
  return book_list(root)
end

HANDLERS["page.list"] = function(root, cmd, addr)
  local book, source = scaffold.resolve_book(root, { flag = addr.book })
  if not book then
    log.failure(3, "cannot tell which book to list: " .. source, "pass --book <book>")
  end
  local pages = {}
  for _, page in ipairs(scaffold.list_pages(root, book)) do
    pages[#pages + 1] = { name = page.name, inIndex = page.index, onDisk = page.disk }
  end
  return { book = book, pages = pages }
end

HANDLERS["layer.list"] = function(root, cmd, addr)
  return layer_ops.list(root, layer_opts(cmd, addr, "list"))
end

HANDLERS["layer.get"] = function(root, cmd, addr)
  local opts = layer_opts(cmd, addr, "get")
  opts.summary = field(cmd, "summary") == true
  return strip_sources(layer_ops.get(root, opts))
end

HANDLERS["layer.diff"] = function(root, cmd, addr)
  local opts = layer_opts(cmd, addr, "diff")
  opts.summary = field(cmd, "summary") == true
  opts.against = string_field(cmd, "against")
  -- lib.layer_ops reads `against` as a project root; without the check the
  -- comparison would build a path from nil (exit 10) instead of a usage error.
  if not opts.against then
    log.failure(1, "layer diff needs --against <project>",
      "for example: kwik layer diff rect_0 --book animation --against <reference>")
  end
  return layer_ops.diff(root, opts)
end

HANDLERS["layer.add"] = function(root, cmd, addr)
  local opts = layer_opts(cmd, addr, "add")
  opts.parent = string_field(cmd, "parent")
  opts.image = bool_field(cmd, "image")
  opts.force = bool_field(cmd, "force")
  opts.no_dummy = bool_field(cmd, "noDummy", "no-dummy")
  opts.type = string_field(cmd, "type")
  opts.shape = string_field(cmd, "shape")
  opts.size = string_field(cmd, "size", "dummy-size")
  opts.color = string_field(cmd, "color", "dummy-color")
  opts.x = number_field(cmd, "x")
  opts.y = number_field(cmd, "y")
  opts.rotation = number_field(cmd, "rotation")
  opts.actions = actions_map(cmd)
  opts.asset = string_field(cmd, "asset") or addr.asset
  opts.folder = string_field(cmd, "folder")
  -- the CLI's `--layer <file>` (copy an existing layer and its class siblings)
  opts.source_spec = string_field(cmd, "source")
  opts.replace = list_field(cmd, "replace")
  opts.no_replace = bool_field(cmd, "noReplace", "no-replace")
  opts.classes = classes_field(cmd, addr)
  return layer_ops.add(root, opts)
end

HANDLERS["layer.set"] = function(root, cmd, addr)
  local opts = layer_opts(cmd, addr, "set")
  opts.pairs = properties(cmd)
  opts.unset = split_flag(cmd, "unset")
  opts.props_file = string_flag(cmd, "propsFile", "props-file", "props")
  opts.asset = addr.asset
  opts.folder = string_flag(cmd, "folder")
  return layer_ops.set(root, opts)
end

HANDLERS["layer.remove"] = function(root, cmd, addr)
  local opts = layer_opts(cmd, addr, "remove")
  opts.images = field(cmd, "images") == true
  return layer_ops.remove(root, opts)
end

-- class get — the semantic summary of one class (`--summary`'s values: the
-- class's `M.properties` and `M.actions`), narrowed to the class file(s). It is
-- `kwik layer get <layer> --class <class> --summary`, so there is one summary
-- implementation, not a second reader.
HANDLERS["class.get"] = function(root, cmd, addr)
  if not addr.layer then
    log.failure(1, "class get needs the layer the class is on",
      "the address is { book, page, layer, class }")
  end
  if not addr.class then
    log.failure(1, "class get needs a class", "pass class = \"<class>\" in the target")
  end
  local opts = layer_opts(cmd, addr, "get")
  opts.summary = true
  return strip_sources(layer_ops.get(root, opts))
end

-- class set — `layer set --class`'s property writer (docs/EDITOR.md §4.7).
HANDLERS["class.set"] = function(root, cmd, addr)
  if not addr.layer then
    log.failure(1, "class set needs the layer the class is on",
      "the address is { book, page, layer, class }")
  end
  if not addr.class then
    log.failure(1, "class set needs a class", "pass class = \"<class>\" in the target")
  end
  local opts = layer_opts(cmd, addr, "set")
  opts.pairs = properties(cmd)
  opts.unset = split_flag(cmd, "unset")
  opts.props_file = string_flag(cmd, "propsFile", "props-file", "props")
  opts.asset = addr.asset
  opts.folder = string_flag(cmd, "folder")
  return layer_ops.set(root, opts)
end

-- `command list` takes `--pages` only; the command name is the address.
HANDLERS["command.list"] = function(root, cmd, addr)
  local opts = pages_opts(cmd, addr)
  opts.book = addr.book
  return command_ops.list(root, opts)
end

HANDLERS["command.add"] = function(root, cmd, addr)
  local opts = command_opts(cmd, addr, "add")
  opts.from = string_field(cmd, "from")
  opts.actions = actions_field(cmd)
  opts.actions_file = string_field(cmd, "actionsFile", "actions-file")
  opts.empty = bool_field(cmd, "empty")
  return command_ops.add(root, opts)
end

HANDLERS["command.set"] = function(root, cmd, addr)
  local opts = command_opts(cmd, addr, "set")
  opts.from = string_field(cmd, "from")
  opts.actions = actions_field(cmd)
  opts.actions_file = string_field(cmd, "actionsFile", "actions-file")
  opts.empty = bool_field(cmd, "empty")
  return command_ops.set(root, opts)
end

HANDLERS["command.remove"] = function(root, cmd, addr)
  return command_ops.remove(root, command_opts(cmd, addr, "remove"))
end

HANDLERS["command.diff"] = function(root, cmd, addr)
  local opts = command_opts(cmd, addr, "diff")
  opts.against = string_field(cmd, "against")
  return command_ops.diff(root, opts)
end

HANDLERS["asset.list"] = function(root, cmd, addr)
  local opts = asset_opts(cmd, addr)
  opts.orphans = field(cmd, "orphans") == true
  return asset_ops.list(root, opts)
end

HANDLERS["asset.show"] = function(root, cmd, addr)
  return asset_ops.show(root, asset_opts(cmd, addr))
end

-- `check` and `sync` report findings in `data` (`clean`, `broken`, `stale`)
-- rather than raising: the report is the answer, and the CLI maps the verdict to
-- exit 3 (SPEC.md §23.3/§23.7), exactly as it does for its own verb.
HANDLERS["asset.check"] = function(root, cmd, addr)
  return asset_ops.check(root, asset_opts(cmd, addr))
end

HANDLERS["asset.link"] = function(root, cmd, addr)
  local opts = asset_opts(cmd, addr)
  opts.class = addr.class
  opts.layer = addr.layer
  opts.asset = addr.asset
  opts.pages = split_flag(cmd, "pages")
  opts.type = string_field(cmd, "type")
  opts.no_attach = bool_field(cmd, "noAttach", "no-attach")
  return asset_ops.link(root, opts)
end

HANDLERS["asset.unlink"] = function(root, cmd, addr)
  local opts = asset_opts(cmd, addr)
  opts.class = addr.class
  opts.layer = addr.layer
  opts.asset = addr.asset
  opts.pages = split_flag(cmd, "pages")
  opts.type = string_field(cmd, "type")
  return asset_ops.unlink(root, opts)
end

HANDLERS["asset.sync"] = function(root, cmd, addr)
  local opts = asset_opts(cmd, addr)
  opts.prune = field(cmd, "prune") == true
  return asset_ops.sync(root, opts)
end

-- ---------------------------------------------------------------------------
-- the live adapter (docs/EDITOR.md §4.5, §8)
-- ---------------------------------------------------------------------------
--
-- The live rows talk to the running Simulator's HTTP server instead of the
-- tree: select / select-book / select-page / right-click / interact post one
-- event to `POST /api/interaction/dispatch`, and screenshot reads
-- `GET /api/screenshot`. The URL, the routes and the request body are the ones
-- `lua/commands/interact.lua` and `lua/commands/screenshot.lua` already use, so
-- the server keeps one dialect (§8, C1).
--
-- `ctx.live = { url = <base>, timeout = <s> }`; without it a live row is exit 4
-- with the `--url` / `httpServer = true` hint, never a nil URL.
--
-- The four failure surfaces of §8 are kept apart:
--   1. a literal `null` body           -> 3, "initialize the page first"
--   2. {success = false, error = "…"}  -> 3, with the server's own string
--   3. non-JSON / non-2xx response     -> 4
--   4. a deferred response             -> the request's own timeout; a timeout is 4
-- An unreachable server is 4 with the URL and the httpServer hint.
--
-- The channel and table sets are SPEC_interaction_endpoint.md §1.1 and §9.0.
-- They are spelled out here rather than imported: `commands/interact.lua` keeps
-- its copies local (they are its argv validation), and A.4 does not touch
-- `lua/commands/`. The members are the same.

local DEFAULT_URL = "http://127.0.0.1:9090"
local DISPATCH_PATH = "/api/interaction/dispatch"
local SCREENSHOT_PATH = "/api/screenshot"
local DEFAULT_TIMEOUT = 30
local PNG_MAGIC = "\137PNG\r\n\26\n"

local CHANNELS = {
  tap = true, touch = true, swipe = true, accelerometer = true, release = true,
  select = true, alt = true, control = true, rightClick = true,
}

local EDITOR_CHANNELS = {
  select = true, alt = true, control = true, rightClick = true,
}

-- The editor tables a request may name are `lib.editor_tables`'s list — one
-- copy, shared with `commands/interact`, which is why this module does not
-- spell them again (docs/EDITOR.md §4.10: "one list, sourced once").

local function sorted_names(set)
  local names = {}
  for name in pairs(set) do
    names[#names + 1] = name
  end
  table.sort(names)
  return table.concat(names, ", ")
end

-- live_config(instance) -> { url, timeout } | raises 4
--
-- The plugin answers from a `timer` when a request needs `settleMs` or a page
-- switch, so the socket is held rather than polled (§8 "deferred response").
-- The HTTP client is synchronous, so `timeout` is the request's own bound.
local function live_config(instance)
  local config = instance.live
  if type(config) ~= "table" then
    log.failure(4, "this command needs the running Simulator's HTTP server",
      "run with --url <base> (default " .. DEFAULT_URL
      .. "), and set env.props.httpServer = true in main.lua")
  end
  local url = tostring(config.url or "")
  if url == "" then
    url = DEFAULT_URL
  end
  url = url:gsub("/+$", "")
  local timeout = tonumber(config.timeout) or tonumber(instance.timeout) or DEFAULT_TIMEOUT
  return { url = url, timeout = timeout }
end

-- live_failure(url, timeout, err) — raise 4 for a request that never answered.
local function live_failure(url, timeout, err)
  local text = tostring(err):lower()
  if text:find("timeout", 1, true) or text:find("deadline", 1, true) then
    log.failure(4, string.format("%s did not answer within %gs: %s", url, timeout, tostring(err)),
      "the endpoint answers from a timer; raise --timeout for a deferred response")
  end
  log.failure(4, "cannot reach " .. url .. ": " .. tostring(err),
    "start the simulator's HTTP server (main.lua: env.props.httpServer = true) or point --url at a stub")
end

-- live_response(url, response) -> the decoded body | raises
--
-- The four surfaces of docs/EDITOR.md §8, in order: a non-2xx is 4; a literal
-- `null` (the router's write for a handler that returned nothing, C3 — most
-- often a cold editor) is 3; a body that is not a JSON object is 4; and
-- `{success = false, error = …}` is 3 with the server's own string.
local function live_response(url, response)
  if not response.ok then
    log.failure(4, string.format("%s returned HTTP %d", url, response.status),
      "response body: " .. tostring(response.body):sub(1, 200))
  end

  local text = tostring(response.body or "")
  local trimmed = text:gsub("^%s+", ""):gsub("%s+$", "")
  if trimmed == "null" then
    log.failure(3, "the interaction endpoint returned no body: the page is not initialized",
      "initialize the page first: GET /<book>/<page>")
  end

  local decoded, derr = kwik.json_decode(text)
  if type(decoded) ~= "table" then
    log.failure(4, "the interaction endpoint did not return a JSON object: "
      .. tostring(derr or decoded), "response body: " .. text:sub(1, 200))
  end
  if decoded.success == false then
    log.failure(3, "the endpoint rejected the request: " .. tostring(decoded.error or "unknown error"),
      "the interaction endpoint at " .. url)
  end
  return decoded
end

local function dispatch_request(instance, body)
  local config = live_config(instance)
  local url = config.url .. DISPATCH_PATH
  local response, err = http.post_json(url, body, { timeout = config.timeout })
  if not response then
    live_failure(url, config.timeout, err)
  end
  return live_response(url, response)
end

-- select_channel(cmd) -> the editor channel a select row names: the `alt` and
-- `control` modifiers §4.5 lists, `channel` for any other editor channel, and
-- `select` by default.
local function select_channel(cmd)
  local alt = bool_field(cmd, "alt")
  local control = bool_field(cmd, "control")
  if alt and control then
    log.failure(1, "select takes alt or control, not both",
      "ed:select(target, { alt = true }) or ed:select(target, { control = true })")
  end
  if alt then
    return "alt"
  end
  if control then
    return "control"
  end
  return string_flag(cmd, "channel") or "select"
end

-- dispatch_body(cmd, addr, channel, editor_table) -> the request body
--
-- The fields and their defaults mirror `lua/commands/interact.lua`'s
-- `payload_for` (SPEC_interaction_endpoint.md §3.2): layer, channel, book, page,
-- class, table, and the channel's own fields, plus `target` (injected unless the
-- option opts out). `editor_table` is the row's own table — layerTable for select
-- and right-click, bookTable/pageTable for the two selection rows — and the
-- `table` option overrides it.
--
-- `layer` is the body's **row key**: `matchRow` (`interactionManager.lua:114-127`)
-- compares `row.layer`, `row.page`, `row.book`, `row.name`, `row.asset.name` and
-- `row.text` against it, so whatever named the row — a book, a page, an asset, an
-- action, an actionCommand — travels as `layer` (that is what `select-book` and
-- `select-page` already do). The address field that named it is carried too, so
-- `--asset`/`--action`/`--command` stop being dropped on the floor (docs/EDITOR.md
-- §4.10: "send `payload.asset`", and the action row's own address is
-- `target.action` at `actionTableListener.lua:43`).
local function dispatch_body(cmd, addr, channel, editor_table)
  if not EDITOR_CHANNELS[channel] then
    log.failure(1, "unknown editor channel " .. tostring(channel),
      "one of: " .. sorted_names(EDITOR_CHANNELS))
  end

  local body = { layer = addr.layer, channel = channel }
  if addr.book then body.book = addr.book end
  if addr.page then body.page = addr.page end
  if addr.class then body.class = addr.class end
  if addr.asset then body.asset = addr.asset end
  if addr.action then body.action = addr.action end
  if addr.command then body.command = addr.command end
  -- §4.11: the human-equivalent Edit click, carried as an option so it never
  -- becomes an address field.
  if bool_field(cmd, "edit") then
    body.edit = true
    -- The endpoint's body schema requires a non-empty `layer` before any table is
    -- resolved, and the Edit click has no row of its own. The action name is what
    -- the panel passes to `selectAction`, so it is the honest value to carry.
    if body.layer == nil then body.layer = addr.action end
  end

  local table_name = string_flag(cmd, "table", "editorTable", "editor-table") or editor_table

  -- D14 surfaces take a command class, and the endpoint's body schema still
  -- requires a non-empty `layer`; the class is the row key there, exactly as an
  -- asset name is for assetTable (§4.10).
  if body.layer == nil and table_name ~= nil and editor_tables.command_class(table_name) then
    body.layer = addr.class
  end
  -- A selector's row key is the tab (§4.12), and `layer` is the only row field
  -- the endpoint reads (`interactionManager.lua` `pickTab` matches on it), so the
  -- tab travels there. `--tab` names no scene object, so nothing else can.
  if body.layer == nil and addr.tab ~= nil then
    body.layer = addr.tab
  end
  -- actionCommandTable's row key is the action it belongs to: the endpoint requires a
  -- non-empty `layer` before it resolves anything (§4.10 rule 4).
  if body.layer == nil and table_name == "actionCommandTable" then
    body.layer = addr.action
  end

  -- The two D14 options (docs/EDITOR.md §4.11). Both are options, not address
  -- fields: a mode is not what a row is addressed by, and a position inside a
  -- class is not a name. They are read outside the `--table` branch so a flag the
  -- named table does not take is a usage error — this file's rule for every other
  -- option — rather than a flag dropped on the floor.
  local index = number_field(cmd, "index")
  if index ~= nil and not editor_tables.takes_index(table_name) then
    log.failure(1, "--index picks an entry inside a commandbox class, not "
        .. tostring(table_name or "a row with no table"),
      "--table commandbox --class page.autoPlay --index 1 (docs/EDITOR.md §4.11)")
  end
  if index ~= nil and (index < 1 or index % 1 ~= 0) then
    log.failure(1, "--index is 1-based, got " .. tostring(index),
      "the first entry of the class is --index 1 (docs/EDITOR.md §4.11)")
  end
  local new_mode = bool_field(cmd, "new")
  if new_mode and not editor_tables.command_class(table_name) then
    log.failure(1, "--new is the action panel's create flow, not "
        .. tostring(table_name or "another editor table"),
      "--new --table " .. editor_tables.command_class_names()
        .. " --class page.autoPlay (docs/EDITOR.md §4.11)")
  end

  if table_name then
    if not editor_tables.has(table_name) then
      log.failure(1, "unknown table " .. tostring(table_name),
        "one of: " .. editor_tables.names())
    end
    -- The props widget is not a row at all: §4.10 rule 1 says the CLI never drives
    -- it, because the table is a side effect of selecting the actionCommand row,
    -- and driving it directly would be a second writer.
    -- That is a usage error (SPEC.md §13 code 1), and the way forward is the
    -- spelling that selects the row instead.
    local by_design = editor_tables.by_design(table_name)
    if by_design then
      log.failure(1, table_name .. " is not a row to select",
        by_design .. " (docs/EDITOR.md §4.10 rule 1)")
    end
    -- A table the plugin's own whitelist does not hold cannot be resolved: it
    -- answers `unknown table: <name>`, which reaches the user as a generic exit 3
    -- with no route forward. Refuse it here, with the issue that has to land
    -- first (docs/EDITOR.md §4.10, "Prerequisite, and it is a plugin change").
    -- `interact` stays a raw passthrough (§4.7) and keeps the server's answer.
    local issue = editor_tables.issue(table_name)
    if issue then
      local hint = string.format(
        "kwik5-plugin#%d grows the endpoint's table list; it serves %s today",
        issue, editor_tables.served_names())
      if index ~= nil then
        -- §4.11 "a miss, never a no-op": in mode 1 the box is on screen with an
        -- empty list (`if model`, controller/selectActionCommand.lua:71), so once
        -- the table is served this same request answers exit 3 — and the refusal
        -- may not promise otherwise now.
        hint = hint .. "; an --index against an empty commandbox is a miss (exit 3),"
          .. " never a no-op"
      end
      log.failure(4, "the running Simulator cannot select in " .. table_name .. " yet", hint)
    end
    body.table = table_name
    -- §4.11's two payload fields: the mode, and the 1-based entry inside a class.
    -- The tables that read them are the ones refused just above until
    -- kwik5-plugin#47 lands, so nothing sends them today; they sit here for the
    -- reason `action`/`command` travel beside `layer` — so the flag a user spelled
    -- is not silently lost the day the endpoint serves the table.
    if new_mode then body.new = true end
    if index ~= nil then body.index = index end
  end

  -- A tap must carry numTaps: the button class filters on it (SPEC §2.1).
  local num_taps = number_field(cmd, "numTaps") or number_field(cmd, "num-taps")
  if num_taps == nil and channel == "tap" then
    num_taps = 1
  end
  if num_taps ~= nil then body.numTaps = num_taps end

  local phase = string_field(cmd, "phase")
  if phase then body.phase = phase end

  local x, y = number_field(cmd, "x"), number_field(cmd, "y")
  if x ~= nil then body.x = x end
  if y ~= nil then body.y = y end

  local dx = number_field(cmd, "deltaX") or number_field(cmd, "delta-x")
  local dy = number_field(cmd, "deltaY") or number_field(cmd, "delta-y")
  if dx ~= nil then body.deltaX = dx end
  if dy ~= nil then body.deltaY = dy end

  local direction = string_field(cmd, "direction")
  if direction then body.direction = direction end

  local id = number_field(cmd, "id")
  if id ~= nil then body.id = id end

  body.target = not bool_field(cmd, "noTarget", "no-target")

  local settle = number_field(cmd, "settleMs") or number_field(cmd, "settle-ms")
  if settle ~= nil then body.settleMs = settle end

  return body
end

-- The live handlers return `target, data`, the way an offline handler returns
-- `data`: the address the row names and the endpoint body passed through.
local LIVE = {}

-- The address kinds `select`/`right-click` take and the editor table each one
-- names, in the order `select_row` prefers them (docs/EDITOR.md §4.10). `class`
-- stands alone as a kind: with a layer it is that row's filter, resolved by the
-- endpoint's own `findClassRow` (`interactionManager.lua:130`); on its own it is
-- resolved into one here.
local SELECT_TABLES = {
  layer = "layerTable",
  class = "layerTable",
  asset = "assetTable",
  action = "actionTable",
  command = "actionCommandTable",
  -- D15 (§4.12): a tab opens a table but lives in no row of one, so `--tab`
  -- names a selector bar rather than an item table. The assets bar is the
  -- default because its tabs (Audio, Video, Particles, Sprite, SyncText) are
  -- what a reader means by "the tabs"; `--table` picks another bar.
  tab = "assetsSelector",
}

-- The kinds that name a row no `layer` addresses, so only one table can hold it
-- (§4.10). `layer` and `class` are excluded: a different `--table` beside them
-- is an existing spelling — how a book/page row is right-clicked (SPEC §9.5)
-- and §4.10's `--layer <asset-name> --table assetTable` — not a contradiction.
-- `tab` is here for the same reason as `asset`: it names a row in a selector bar
-- and in nothing else.
local OWN_TABLE_KINDS = { asset = true, action = true, command = true, tab = true }

-- class_layers(root, addr, class) -> { {path=, page=} }, { {path=, page=, reason=} }
--
-- The layerTable rows that carry `class`, as scene paths (`readMe/en`) and the
-- page each was found on. The endpoint resolves a class *from* a layer —
-- `findRow` then `findClassRow` (`interactionManager.lua:134`) — so a `--class`
-- with no `--layer` has to be resolved here, offline, into the one row it means
-- (§4.10 rule 2). Searched on the addressed page, or across the book's pages when
-- none is named, the way `layer_alias` resolves a bare child name.
--
-- A page whose scene cannot be read is returned as a candidate that was searched
-- and could not be, not as a page with no classes: the two are different claims,
-- and only one of them is evidence that the class is absent (`commands/interact`
-- reports the same two cases, `page_layers`/`project_layers` at
-- `lua/commands/interact.lua:81-111`).
local function class_layers(root, addr, class)
  local found, seen, unread = {}, {}, {}
  local pages = addr.page and { addr.page } or nil
  if not pages then
    -- `--class` alone has to read the book's scenes, so a book must be resolved
    -- before there is anything to read. Without one, `book_dir` concatenates a
    -- nil and the run ends as an internal error (exit 10) instead of a
    -- diagnosis; `commands/page.lua:98-104` answers the same question for the
    -- same reason, and this mirrors it.
    if not addr.book then
      local _, why = scaffold.resolve_book(root, {})
      log.failure(3, "cannot tell which book to search for the class " .. class .. ": " .. tostring(why),
        "pass --book <book>, or create one first: kwik book new <book>")
    end
    pages = scaffold.index_names(root, addr.book) or {}
  end
  for _, candidate in ipairs(pages) do
    local path = scaffold.book_dir(root, addr.book) .. "/" .. candidate .. ".lua"
    local src = kwik.fs.read(path)
    local entries, reason = nil, "does not exist"
    if src then
      entries, reason = scene.parse(src)
    end
    if not entries then
      unread[#unread + 1] = { path = path, page = candidate, reason = reason }
      entries = {}
    end
    local function walk(list, prefix)
      for _, entry in ipairs(list or {}) do
        local row = prefix and (prefix .. "/" .. entry.name) or entry.name
        for _, name in ipairs(entry.classes or {}) do
          if name == class and not seen[row] then
            seen[row] = true
            found[#found + 1] = { path = row, page = candidate }
          end
        end
        walk(entry.children, row)
      end
    end
    walk(entries, nil)
  end
  return found, unread
end

-- select_row(root, addr, cmd, verb) -> row, editor_table | raises
--
-- D13's addressing (docs/EDITOR.md §4.10): one row of one editor table, named by
-- exactly one address kind. `layer` (the default), `class` alone, `asset`,
-- `action` and `command` each resolve to a table; two kinds at once are a usage
-- error, because guessing would silently select the wrong row, unless `--table`
-- says which of the two tables was meant. One of the three D13 kinds with a
-- `--table` naming another table is a usage error too, for the same reason.
--
-- D14 (docs/EDITOR.md §4.11) adds a second addressing, decided by `--table`
-- alone: `commandView`/`commandbox` take a command class, resolved first and
-- without the scene, because their `--class` is not the component class below.
local function select_row(root, addr, cmd, verb)
  local requested = string_flag(cmd, "table", "editorTable", "editor-table")

  -- The action panel's two editing surfaces are addressed by a *command* class,
  -- and `--table` is the only thing that says so (docs/EDITOR.md §4.11): the same
  -- `--class button` is §4.10's layerTable filter without it. Nothing here is
  -- resolved against the scene — the row is the class itself, and in `commandbox`
  -- a position inside it — because that is the address those surfaces take, not a
  -- `layer` key the endpoint could match. `dispatch_body` refuses the table with
  -- kwik5-plugin#47 before a request is sent.
  -- `--action <name> --index <n>` names one actionCommand of that action (§4.10/D13).
  -- The row is the nth entry of the action's stored command list, so both halves are
  -- required: the endpoint decodes the action first (§4.10 rule 4).
  if requested == "actionCommandTable"
    or (requested == nil and addr.action ~= nil and number_field(cmd, "index") ~= nil) then
    local idx = number_field(cmd, "index")
    if not addr.action then
      log.failure(1, "actionCommandTable needs the action whose command list it addresses",
        "--action autoPlay --index 1 (docs/EDITOR.md §4.10)")
    end
    if idx == nil then
      log.failure(1, "actionCommandTable needs the 1-based index of the entry",
        "--action autoPlay --index 1 (docs/EDITOR.md §4.10)")
    end
    local row = {}
    for _, key in ipairs(editor_tables.ADDRESS_KEYS) do
      row[key] = addr[key]
    end
    return row, "actionCommandTable"
  end

  if requested and editor_tables.command_class(requested) then
    for _, field in ipairs({ "layer", "asset", "action", "command" }) do
      if addr[field] then
        log.failure(1, requested .. " takes a command class, not --" .. field,
          "--table " .. requested .. " --class page.autoPlay (docs/EDITOR.md §4.11)")
      end
    end
    if not addr.class then
      log.failure(1, requested .. " needs the command class it addresses",
        "--table " .. requested .. " --class page.autoPlay (docs/EDITOR.md §4.11)")
    end
    local row = {}
    for _, key in ipairs(editor_tables.ADDRESS_KEYS) do
      row[key] = addr[key]
    end
    return row, requested
  end

  -- `--edit` is the human-equivalent click on the action panel's **Edit** button
  -- (§4.11), not a row in a table: that button's handler dispatches
  -- `editor.action.selectAction` for the selected action, so the caller names the
  -- action to open. It composes with a D14 selection — after it, commandView has
  -- rows — which is why it is a flag on `select` and not a surface of its own.
  if bool_field(cmd, "edit") then
    if not addr.action then
      log.failure(1, "--edit needs the action to open",
        "--action autoPlay --edit (docs/EDITOR.md §4.11)")
    end
    if requested and not editor_tables.command_class(requested) then
      log.failure(1, "--edit opens the action editor, not " .. tostring(requested),
        "--action autoPlay --edit (docs/EDITOR.md §4.11)")
    end
    local row = {}
    for _, key in ipairs(editor_tables.ADDRESS_KEYS) do
      row[key] = addr[key]
    end
    return row, "actionTable"
  end

  local kinds = {}
  if addr.layer then
    kinds[#kinds + 1] = { field = "layer", table = SELECT_TABLES.layer }
  elseif addr.class then
    kinds[#kinds + 1] = { field = "class", table = SELECT_TABLES.class }
  end
  for _, field in ipairs({ "asset", "action", "command", "tab" }) do
    if addr[field] then
      kinds[#kinds + 1] = { field = field, table = SELECT_TABLES[field] }
    end
  end

  if #kinds == 0 then
    log.failure(1, verb .. " has no row to address",
      "--layer <path>, --class <name>, --asset <name>, --action <name>, --command <name> or --tab <name>")
  end

  local kind = kinds[1]
  if #kinds > 1 then
    if not requested then
      log.failure(1, verb .. " was given two addresses: --" .. kinds[1].field
        .. " and --" .. kinds[2].field,
        "name one of them, or say which table the row is in with --table: "
        .. kinds[1].table .. " (--" .. kinds[1].field .. ") or "
        .. kinds[2].table .. " (--" .. kinds[2].field .. ")")
    end
    kind = nil
    for _, candidate in ipairs(kinds) do
      if candidate.table == requested then
        kind = candidate
      end
    end
    if not kind then
      log.failure(1, "--table " .. requested .. " does not match either address",
        "the addresses given name " .. kinds[1].table .. " (--" .. kinds[1].field
        .. ") and " .. kinds[2].table .. " (--" .. kinds[2].field .. ")")
    end
  end

  -- An `asset`/`action`/`command` address names a row in one table, so a
  -- `--table` that names another would post that row to a table that cannot
  -- hold it (`--asset intro.mp4 --table bookTable`). That is a usage error, not
  -- an override. The two refusals that own a table outright keep theirs: the
  -- widgets §4.10 rule 1 never drives (exit 1) and the endpoint's unserved
  -- action tables (exit 4).
  --
  -- `--tab` is the one address that names three tables (§4.12): a selector bar is
  -- picked by name, so any bar is a legitimate `--table` beside it and only a
  -- non-bar is refused.
  local tab_bar = kind.field == "tab" and requested ~= nil
    and editor_tables.is_tab(requested)
  if OWN_TABLE_KINDS[kind.field] and requested and requested ~= kind.table
      and not tab_bar
      and not editor_tables.issue(requested) and not editor_tables.by_design(requested) then
    log.failure(1, "--" .. kind.field .. " " .. addr[kind.field] .. " names a row in "
        .. kind.table .. ", not " .. requested,
      kind.field == "tab"
        and ("a tab lives in a selector bar: " .. editor_tables.tab_names())
        or "drop --table, or spell the row that table holds")
  end

  -- the row, with `layer` as its key: the endpoint matches a row through
  -- `row.layer`/`row.asset.name`/`row.text` (`interactionManager.lua:114-127`),
  -- so an asset, action or command row is addressed as `layer` and its own
  -- address field travels beside it (`dispatch_body`).
  local row = {}
  for _, key in ipairs(editor_tables.ADDRESS_KEYS) do
    row[key] = addr[key]
  end
  if kind.field == "class" then
    local found, unread = class_layers(root, addr, addr.class)
    if #found == 0 and #unread > 0 then
      -- Nothing was found, but not every page was searched: the miss is only
      -- established for the pages that could be read.
      local names = {}
      for _, page in ipairs(unread) do
        names[#names + 1] = page.path .. " (" .. page.reason .. ")"
      end
      log.failure(3, "no layer carries the class " .. addr.class
          .. " in the pages that could be read",
        "could not read " .. table.concat(names, ", ")
        .. "; `kwik layer list` shows the layers of the pages it can read")
    elseif #found == 0 then
      log.failure(3, "no layer carries the class " .. addr.class,
        "nothing on " .. (addr.page or (addr.book .. "'s pages"))
        .. " lists it in its class={ … }; `kwik layer list` shows the layers")
    elseif #found > 1 then
      -- Only a same-page collision is ambiguous: the endpoint matches the row
      -- key against the page it is showing (`matchRow`, `interactionManager.lua:114-127`),
      -- so the same path on two pages is one address the session's page decides.
      local per_page = {}
      for _, hit in ipairs(found) do
        per_page[hit.page] = (per_page[hit.page] or 0) + 1
      end
      local clash = false
      for _, count in pairs(per_page) do
        if count > 1 then
          clash = true
        end
      end
      if clash then
        local candidates = {}
        for _, hit in ipairs(found) do
          candidates[#candidates + 1] = hit.page .. ": " .. hit.path
        end
        log.failure(3, string.format("the class %s is on %d layers: %s",
            addr.class, #found, table.concat(candidates, ", ")),
          "name the row's layer with --layer <path>, and its page with --page <name>"
          .. " when the class is on more than one page")
      end
    end
    row.layer = found[1].path
  elseif kind.field ~= "layer" then
    row.layer = addr[kind.field]
  end

  return row, requested or kind.table
end

LIVE["select"] = function(instance, root, cmd)
  local row, table_name = select_row(root, address(root, cmd), cmd, "select")
  return row, dispatch_request(instance, dispatch_body(cmd, row, select_channel(cmd), table_name))
end

LIVE["right-click"] = function(instance, root, cmd)
  local row, table_name = select_row(root, address(root, cmd), cmd, "right-click")
  return row, dispatch_request(instance, dispatch_body(cmd, row, "rightClick", table_name))
end

-- `select-book` / `select-page` select the store (SPEC §9.6): the payload names
-- the row to match and the book/page to switch to, so the endpoint performs the
-- ordering precondition itself (§3.4). The channel is `select`, not the §9.6
-- example's `tap`: `interactionManager.dispatchEditor` resolves the row method by
-- capability for every non-`rightClick` editor channel ("select/alt/control/tap
-- are one stimulus"), so `select` -> `row:tap` is the same call today. This
-- depends on that capability resolution; if §3.3's "fixed call" ever lands,
-- these two rows must switch to `tap`. A request carrying `book`/`page` is also
-- refused with `{success=false, error="app not selected..."}` (exit 3) while
-- `editor.bookStore` is empty.
LIVE["select-book"] = function(instance, root, cmd)
  local addr = address(root, cmd)
  if not addr.book then
    log.failure(1, "select-book needs a book in the target", 'ed:select-book{ book = "MyBook" }')
  end
  local row = { book = addr.book, layer = addr.book }
  return row, dispatch_request(instance, dispatch_body(cmd, row, "select", "bookTable"))
end

LIVE["select-page"] = function(instance, root, cmd)
  local addr = address(root, cmd)
  if not addr.page then
    log.failure(1, "select-page needs a page in the target", 'ed:select-page{ page = "landscape" }')
  end
  local row = { book = addr.book, page = addr.page, layer = addr.page }
  return row, dispatch_request(instance, dispatch_body(cmd, row, "select", "pageTable"))
end

-- `interact` is the raw passthrough: the payload is the request body, unchanged
-- (no `target`/`numTaps` defaults are injected). Only the channel and the table
-- are validated, because they decide which route the server takes; the D13
-- table refusal in `dispatch_body` is the *addressing* path's rule
-- (docs/EDITOR.md §4.10) and does not narrow this passthrough, so a raw payload
-- still reaches the endpoint and answers with the server's own string.
LIVE["interact"] = function(instance, root, cmd)
  local payload = cmd.args
  if type(payload) ~= "table" then
    log.failure(1, "interact needs a request payload", 'ed:interact{ layer = "bg", channel = "tap" }')
  end
  local channel = payload.channel
  if channel == nil or not CHANNELS[channel] then
    log.failure(1, "unknown channel " .. tostring(channel), "one of: " .. sorted_names(CHANNELS))
  end
  if payload.table ~= nil and not editor_tables.has(payload.table) then
    log.failure(1, "unknown table " .. tostring(payload.table),
      "one of: " .. editor_tables.names())
  end
  local target = {
    book = payload.book,
    page = payload.page,
    layer = payload.layer,
    class = payload.class,
    action = payload.action,
  }
  return target, dispatch_request(instance, payload)
end

-- `screenshot` mirrors `commands/screenshot.lua`: the capture lands at the same
-- fixed path and the route's own answers keep that verb's codes (a non-2xx or a
-- non-PNG body is 3, an unwritable file is 10). The result is the path, never
-- the bytes.
LIVE["screenshot"] = function(instance, root, cmd)
  local config = live_config(instance)
  local url = config.url .. SCREENSHOT_PATH
  local response, err = http.request("GET", url, { timeout = config.timeout })
  if not response then
    live_failure(url, config.timeout, err)
  end
  if not response.ok then
    log.failure(3, string.format("screenshot failed: HTTP %d", response.status),
      "response body: " .. tostring(response.body):sub(1, 200))
  end
  local body = tostring(response.body or "")
  if body:sub(1, #PNG_MAGIC) ~= PNG_MAGIC then
    log.failure(3, "the server did not return a PNG", "response body: " .. body:sub(1, 200))
  end

  local out = string_flag(cmd, "out") or (root .. "/.kwik/logs/screenshot.png")
  local _, werr = kwik.fs.write(out, body)
  if werr then
    log.failure(10, "cannot write " .. out .. ": " .. tostring(werr))
  end
  return address(root, cmd), { path = out, bytes = #body, url = url }
end

-- ---------------------------------------------------------------------------
-- dispatch (docs/EDITOR.md §4.1)
-- ---------------------------------------------------------------------------

local function route(cmd)
  local noun = cmd.noun
  local found = type(noun) == "string" and ROUTES[noun] or nil
  if not found then
    log.failure(1, "unknown editor noun " .. tostring(noun),
      "known nouns: " .. table.concat(NOUNS, ", "))
  end

  local verb = cmd.verb
  if verb == nil or verb == "" then
    verb = found.default
  end
  if verb ~= nil and not found.verbs[verb] then
    local names = verb_names(noun)
    local hint = #names > 0 and ("known: " .. table.concat(names, ", "))
      or ("`" .. noun .. "` takes no verb")
    log.failure(1, "unknown editor command " .. noun .. "." .. tostring(verb), hint)
  end
  return verb
end

-- dispatch(cmd) -> result | raises
--
-- `result` is `{ ok = true, cmd = "<noun>[.<verb>]", changed, target, data,
-- warnings }` (docs/EDITOR.md §4.4). Failures raise, and the code is the
-- operation's own (docs/EDITOR.md §4.4 / SPEC.md §13).
function Instance:dispatch(cmd)
  if type(cmd) ~= "table" then
    log.failure(1, "dispatch needs a command table", 'dispatch{ noun = "state" }')
  end

  local verb = route(cmd)
  local key = verb and (cmd.noun .. "." .. verb) or cmd.noun

  -- The live rows read the server, not the tree: they need `ctx.live`, not a
  -- project (docs/EDITOR.md §6 — the project root is the offline commands'
  -- precondition; screenshot still writes under it).
  local live = LIVE[key]
  if live then
    local target, data = live(self, self.root, cmd)
    local warnings = {}
    for _, message in ipairs(data.warnings or {}) do
      warnings[#warnings + 1] = message
    end
    return {
      ok = true,
      cmd = key,
      changed = false,
      target = target,
      data = data,
      warnings = warnings,
    }
  end

  local handler = HANDLERS[key]
  if not handler then
    log.failure(1, "unknown editor command " .. key, "this row has no operation core yet")
  end

  local root = self.root
  project.require_project(root)

  local addr = address(root, cmd)
  local needed = REQUIRED[key]
  if needed then
    for _, name in ipairs(needed) do
      if addr[name] == nil or addr[name] == "" then
        log.failure(1, key .. " needs " .. name .. " in the target",
          "the address is { book, page, layer, class }")
      end
    end
  end
  local warnings = {}

  local before
  if WRITES[key] and not dry_run(cmd) then
    before = snapshot(root)
  end

  local data = handler(root, cmd, addr, warnings)
  for _, page in ipairs(data.pages or {}) do
    for _, message in ipairs(page.warnings or {}) do
      warnings[#warnings + 1] = message
    end
  end

  local changed = false
  if before then
    changed = tree_changed(before, snapshot(root))
  end

  return {
    ok = true,
    cmd = key,
    changed = changed,
    target = addr,
    data = data,
    warnings = warnings,
  }
end

-- ---------------------------------------------------------------------------
-- lifecycle and sugar (docs/EDITOR.md §4.6)
-- ---------------------------------------------------------------------------

-- attach(ctx) -> editor. `ctx = { project = <root>, live?, timeout? }` with
-- `live = { url = <base>, timeout = <s> }` for the live rows; the instance holds
-- the context and nothing else is shared (docs/EDITOR.md §4.2.1).
function M.attach(ctx)
  if type(ctx) ~= "table" then
    log.failure(1, "Editor.attach needs a context", 'Editor.attach{ project = "<root>" }')
  end
  if type(ctx.project) ~= "string" or ctx.project == "" then
    log.failure(1, "Editor.attach needs ctx.project", 'Editor.attach{ project = "<root>" }')
  end
  return setmetatable({ root = ctx.project, live = ctx.live, timeout = ctx.timeout }, Instance)
end

function Instance:state()
  return self:dispatch{ noun = "state" }
end

function Instance:list(noun, target)
  return self:dispatch{ noun = noun, verb = "list", target = target }
end

-- get(target, opts) — the noun follows the address: a class (`class get`, the
-- class summary), a layer (`layer get`), an asset (`asset show`).
function Instance:get(target, opts)
  target = target or {}
  local noun, verb
  if target.command then
    log.failure(1, "there is no command get in the catalog",
      "use `command list` (the names) or `command diff --against <project>` (the files)")
  elseif target.class then
    noun, verb = "class", "get"
  elseif target.layer then
    noun, verb = "layer", "get"
  elseif target.asset then
    noun, verb = "asset", "show"
  else
    log.failure(1, "get needs a layer, class or asset in the target",
      "for example: ed:get{ layer = \"bg\" }")
  end
  return self:dispatch{ noun = noun, verb = verb, target = target, flags = opts }
end

-- add(target, args) — a command (`command add`) when the address names one,
-- otherwise a layer (`layer add`).
function Instance:add(target, args)
  target = target or {}
  local noun = target.command and "command" or "layer"
  return self:dispatch{ noun = noun, verb = "add", target = target, args = args }
end

-- set(target, args) — a class (`class set`, which is `layer set --class`) when
-- the address names one, otherwise a layer.
function Instance:set(target, args)
  target = target or {}
  local noun = target.class and "class" or "layer"
  return self:dispatch{ noun = noun, verb = "set", target = target, args = args }
end

-- remove(target, opts) — a command when the address names one, otherwise a
-- layer (whose `--class` narrows the removal to one class).
function Instance:remove(target, opts)
  target = target or {}
  local noun = target.command and "command" or "layer"
  return self:dispatch{ noun = noun, verb = "remove", target = target, flags = opts }
end

-- select(target, opts) -> result — the live select (docs/EDITOR.md §4.5/§4.6).
-- `opts.alt` / `opts.control` choose the modifier channel, `opts.channel` any
-- editor channel, `opts.table` the editor table (`layerTable` by default).
-- `select-book` / `select-page` are the same dispatch with the table fixed.
function Instance:select(target, opts)
  return self:dispatch{ noun = "select", target = target, flags = opts }
end

-- rightClick(target, opts) -> result — the same dispatch, channel `rightClick`.
function Instance:rightClick(target, opts)
  return self:dispatch{ noun = "right-click", target = target, flags = opts }
end

-- interact(payload) -> result — the raw /api/interaction/dispatch passthrough.
function Instance:interact(payload)
  return self:dispatch{ noun = "interact", args = payload }
end

-- screenshot(opts) -> result — `{ path = "<root>/.kwik/logs/screenshot.png",
-- bytes, url }`; `opts.out` overrides the fixed path. Never the bytes.
function Instance:screenshot(opts)
  return self:dispatch{ noun = "screenshot", flags = opts }
end

-- await(handle) -> result
--
-- The HTTP client is synchronous, so a live row's handle *is* its result
-- (docs/EDITOR.md §4.5): there is nothing to settle and no bare sleep. The
-- method accepts either spelling so a caller can write `ed:await(ed:select(…))`
-- and the same call site works when the plugin side goes asynchronous.
function Instance:await(handle)
  if type(handle) ~= "table" then
    log.failure(1, "await needs the handle select/right-click returned",
      "await is not a sleep: the live rows return their result")
  end
  return handle
end

-- find(target) -> result | nil, err
--
-- The one non-raising *ask* (docs/EDITOR.md §4.2.3): it resolves the read the
-- address names and returns the dispatch result, or nil plus a plain error
-- table { code, message } when the target is not there. Commands are looked up
-- in `command list`; a layer or class in `layer get`/`class get`; an asset in
-- `asset show`.
function Instance:find(target)
  target = target or {}

  local function miss(message)
    return nil, { code = 3, message = message,
      hint = "list the page's contents, or check the name" }
  end

  if target.command then
    local res = self:dispatch{ noun = "command", verb = "list", target = target }
    for _, page in ipairs(res.data.pages or {}) do
      for _, entry in ipairs(page.commands or {}) do
        local name = type(entry) == "table" and entry.name or entry
        if name == target.command then
          return res
        end
      end
    end
    return miss("no command " .. tostring(target.command))
  end

  local ok, res = pcall(function()
    return self:get(target)
  end)
  if not ok then
    return nil, res
  end

  if target.layer or target.class then
    for _, page in ipairs(res.data.pages or {}) do
      if page.present then
        if not target.class then
          return res
        end
        for _, class in ipairs(page.classes or {}) do
          local name = type(class) == "table" and class.name or class
          if name == target.class then
            return res
          end
        end
      end
    end
    return miss("no layer or class " .. tostring(target.class or target.layer))
  end

  -- an asset read (`asset show`) reports the whole model; the entry is not a
  -- per-asset lookup yet (docs/EDITOR.md §4.6 note)
  return res
end

-- close() — release the live session. The HTTP client is synchronous, so there
-- is no socket to hold; dropping `ctx.live` makes a following live row exit 4,
-- which is the honest answer once the session is closed (docs/EDITOR.md §4.6).
function Instance:close()
  self.live = nil
end

return M
