-- lib.editor_controller — the editor command layer (docs/EDITOR.md §4).
--
-- One entry point, `ed:dispatch(cmd)`, over the extracted operation cores
-- (`lib.layer_ops`, `lib.command_ops`, `lib.asset_ops`) — the same code the
-- `kwik layer`/`command`/`asset` verbs call, so the editor and the CLI cannot
-- write differently (docs/EDITOR.md §5, D5). Offline only: the live adapter
-- (select / right-click / interact / screenshot) is A.4, and `lua/commands/`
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
-- Every row of the catalog (docs/EDITOR.md §4.7) is routed to an operation core;
-- `command get` is deliberately absent, because no `command_ops.get` exists yet.

local asset_ops = require("lib.asset_ops")
local command_ops = require("lib.command_ops")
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
local ADDRESS_KEYS = {
  book = true, page = true, layer = true, class = true, command = true, asset = true,
}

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
      "the address is { book, page, layer, class, command, asset }")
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
    command = address_value(cmd, "command"),
    asset = address_value(cmd, "asset"),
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
    if not ADDRESS_KEYS[key] then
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
  opts.asset = string_field(cmd, "asset")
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
    log.failure(1, "unknown editor command " .. noun .. "." .. tostring(verb),
      "known: " .. table.concat(verb_names(noun), ", "))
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

-- attach(ctx) -> editor. `ctx = { project = <root>, live?, timeout? }`; the
-- instance holds the context and nothing else is shared (docs/EDITOR.md §4.2.1).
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

-- close() — release the live session. Offline there is nothing to release; the
-- live adapter (A.4) gives this something to do (docs/EDITOR.md §4.6).
function Instance:close()
  self.live = nil
end

return M
