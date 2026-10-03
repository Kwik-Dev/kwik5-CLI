-- commands/layer — list, add, set, get, diff, rename and remove layers
-- (SPEC.md §19.9, §20, §21).
--
-- Layer CRUD. `add` creates a layer and inserts it into each page's scene;
-- `set` writes properties to `<layer>_properties.lua` (or the class file), which
-- survives the next export; `remove` deletes the code and the scene entry;
-- bare `layer` lists what is there.
--
-- This file is argv, presentation and exit codes only. The operations live in
-- `lib/layer_ops.lua`, which takes `(root, opts)` and returns the report printed
-- here (the same core the editor controller calls — docs/EDITOR.md §5), so the
-- `--json` document is the report itself and did not change when it moved.
--
-- Shape is the default kind, because a shape needs no pixel asset. An image
-- layer reuses an existing `assets/images/<page>/<layer>.{png,jpg,jpeg}` or gets
-- a generated dummy.

local args = require("lib.args")
local ops = require("lib.layer_ops")
local log = require("lib.log")
local project = require("lib.project")

local M = {}

local USAGE = ops.USAGE

-- named_pages(ctx, start) -> the positionals after the layer name
--
-- `--pages` wins over these (lib.layer_ops takes both), but `layer add <layer>
-- page1 page2` reads the positionals as page names.
local function named_pages(ctx, start)
  local named = {}
  if start and start >= 1 then
    for i = start, #ctx.positional do
      named[#named + 1] = ctx.positional[i]
    end
  end
  return named
end

-- number_flag(ctx, name) -> number | nil, or a usage error
local function number_flag(ctx, name)
  local raw = args.value(ctx, name)
  if raw == nil then
    return nil
  end
  local n = tonumber(raw)
  if not n then
    log.failure(1, "--" .. name .. " needs a number, got " .. tostring(raw), USAGE)
  end
  return n
end

-- parse_actions(ctx) -> { onTap = "actWitch", … } | nil
--
-- `--action onTap=actWitch` (repeatable) binds the class's M.actions table at
-- generation time. A leading `actions.` is accepted too, so the same spelling as
-- `layer set` works.
local function parse_actions(ctx)
  local list = args.list(ctx, "action")
  if #list == 0 then
    return nil
  end
  local out = {}
  for _, item in ipairs(list) do
    local key, value = item:match("^([^=]+)=(.*)$")
    if not key then
      log.failure(1, "--action needs name=value, got " .. tostring(item),
        "for example: --action onTap=actWitch")
    end
    out[key:gsub("^actions%.%s*", "")] = value
  end
  return out
end

-- ---------------------------------------------------------------------------
-- list
-- ---------------------------------------------------------------------------

local function list_layers(ctx, root)
  local report = ops.list(root, {
    book = args.value(ctx, "book"),
    pages = args.list(ctx, "pages"),
    named = named_pages(ctx, 2),
    verb = ctx.positional[1],
  })

  if ctx.flags.json == true then
    print(kwik.json_encode(report))
    return 0
  end
  for _, p in ipairs(report.pages) do
    log.step("%s", p.page)
    if #p.layers == 0 then
      log.note("  (no layers)")
    end
    for _, l in ipairs(p.layers) do
      local suffix = #l.classes > 0 and ("  class= " .. table.concat(l.classes, ",")) or ""
      log.note("  %s%s", l.name, suffix)
    end
  end
  return 0
end

-- ---------------------------------------------------------------------------
-- get
-- ---------------------------------------------------------------------------

local function get_layer(ctx, root)
  local name = ctx.positional[2]
  if name == nil or name == "" then
    log.failure(1, "kwik layer get needs a layer name", USAGE)
  end

  local content = args.bool(ctx, "content") or args.bool(ctx, "src")
  local summary = args.bool(ctx, "summary")

  local report = ops.get(root, {
    book = args.value(ctx, "book"),
    layer = name,
    pages = args.list(ctx, "pages"),
    named = named_pages(ctx, 3),
    class = args.value(ctx, "class"),
    summary = summary,
    verb = ctx.positional[1],
  })

  if ctx.flags.json == true then
    -- the sources are the presentation's, not the report's (`--content`)
    for _, p in ipairs(report.pages) do
      for _, f in ipairs(p.files or {}) do
        f.src = nil
      end
    end
    print(kwik.json_encode(report))
    return 0
  end

  for _, p in ipairs(report.pages) do
    log.step("%s", p.page)
    if not p.present then
      log.note("  %s is not in the scene", name)
    elseif summary then
      for _, s in ipairs(p.summaries or {}) do
        log.note("  %-14s %s", s.kind, s.file)
        for _, group in ipairs({ "properties", "actions" }) do
          for _, pair in ipairs(s.summary[group] or {}) do
            log.note("      %s.%s = %s", group, pair.key, pair.source)
          end
        end
        if #s.summary.properties == 0 and #s.summary.actions == 0 then
          log.note("      (no %s)", "properties or actions")
        end
      end
    else
      for _, f in ipairs(p.files or {}) do
        if f.exists then
          log.note("  %-14s %-28s %7d bytes  %s", f.kind, f.file, f.bytes, f.sha)
        else
          log.note("  %-14s %-28s (none)", f.kind, f.file)
        end
      end
      for _, a in ipairs(p.actions or {}) do
        log.note("  %-14s %s.%s = %q  %s", "action", a.class, a.key, a.value, a.status)
      end
      if content then
        for _, f in ipairs(p.files or {}) do
          if f.exists then
            print("")
            print("--- " .. f.path)
            print((f.src:gsub("\n$", "")))
          end
        end
      end
    end
  end
  return 0
end

-- ---------------------------------------------------------------------------
-- diff
-- ---------------------------------------------------------------------------

local function diff_layer(ctx, root)
  local name = ctx.positional[2]
  if name == nil or name == "" then
    log.failure(1, "kwik layer diff needs a layer name", USAGE)
  end
  local against = args.value(ctx, "against")
  if not against then
    log.failure(1, "kwik layer diff needs --against <project>",
      "for example: kwik layer diff rect_0 --book animation --against <reference>")
  end

  local summary = args.bool(ctx, "summary")

  local report = ops.diff(root, {
    book = args.value(ctx, "book"),
    layer = name,
    pages = args.list(ctx, "pages"),
    named = named_pages(ctx, 3),
    class = args.value(ctx, "class"),
    summary = summary,
    against = against,
    verb = ctx.positional[1],
  })

  if ctx.flags.json == true then
    print(kwik.json_encode(report))
    return 0
  end

  for _, p in ipairs(report.pages) do
    log.step("%s", p.page)
    for _, f in ipairs(p.files) do
      if f.status == "identical" then
        log.ok("%-28s identical%s", f.file, summary and " (summary)" or "")
      elseif f.status == "missing" then
        log.note("%-28s neither project has it", f.file)
      else
        log.warn("%-28s %s  (here %d bytes %s, against %d bytes %s)",
          f.file, f.status, f.here.bytes, tostring(f.here.sha),
          f.against.bytes, tostring(f.against.sha))
      end
    end
    if summary then
      for _, f in ipairs(p.files) do
        for _, c in ipairs(f.changes or {}) do
          if c.status == "only here" then
            log.note("  + %s.%s = %s", c.group, c.key, tostring(c.here))
          elseif c.status == "only against" then
            log.note("  - %s.%s = %s", c.group, c.key, tostring(c.against))
          else
            log.note("  ~ %s.%s: %s → %s", c.group, c.key, c.here, c.against)
          end
        end
      end
    else
      for _, f in ipairs(p.files) do
        if f.diff then
          print("")
          print(f.diff)
        end
      end
    end
  end
  if report.differing == 0 then
    log.ok("%s matches %s", report.layer, report.against)
  else
    log.note("%d file(s) differ from %s", report.differing, report.against)
  end
  return 0
end

-- ---------------------------------------------------------------------------
-- add
-- ---------------------------------------------------------------------------

local function add_layers(ctx, root)
  local name = ctx.positional[2]
  if name == nil or name == "" then
    log.failure(1, "kwik layer add needs a layer name", USAGE)
  end

  local dry_run = args.bool(ctx, "dry-run")

  local report = ops.add(root, {
    book = args.value(ctx, "book"),
    layer = name,
    pages = args.list(ctx, "pages"),
    named = named_pages(ctx, 3),
    -- `--parent` nests the new layer under a top-level layer (SPEC.md §26.5)
    parent = args.value(ctx, "parent"),
    image = args.bool(ctx, "image"),
    force = args.bool(ctx, "force"),
    dry_run = dry_run,
    no_dummy = args.bool(ctx, "no-dummy"),
    type = args.value(ctx, "type"),
    shape = args.value(ctx, "shape"),
    size = args.value(ctx, "size") or args.value(ctx, "dummy-size"),
    color = args.value(ctx, "color") or args.value(ctx, "dummy-color"),
    -- explicit placement; without them the layer is tiled into the next free
    -- cell (lib.layer_ops.next_position)
    x = number_flag(ctx, "x"),
    y = number_flag(ctx, "y"),
    rotation = number_flag(ctx, "rotation"),
    actions = parse_actions(ctx),
    asset = args.value(ctx, "asset"),
    folder = args.value(ctx, "folder"),
    -- `--layer <file>` copies an existing layer file and its class siblings, the
    -- same semantics as `page add --layer` (SPEC.md §19.6); without it the layer
    -- is generated from a template.
    source_spec = args.value(ctx, "layer") or args.value(ctx, "src"),
    replace = args.list(ctx, "replace"),
    no_replace = args.bool(ctx, "no-replace"),
    classes = args.list(ctx, "class"),
    verb = ctx.positional[1],
  })

  if ctx.flags.json == true then
    print(kwik.json_encode(report))
    return 0
  end
  log.step("%s %s on %d page(s) of %s", dry_run and "would add" or "added",
    report.pages[1].kind .. " layer " .. report.layer, #report.pages, report.book)
  if report.pages[1].source == "exporter" then
    log.warn("imported from the exporter's output: the next export rewrites %s.lua",
      report.layer)
  end
  for _, p in ipairs(report.pages) do
    log.note("%s: %s, %s%s", p.page, p.source, p.kind,
      p.shape and (" (" .. p.shape .. ")") or "")
    for _, f in ipairs(p.files) do
      log.note("  %s", f)
    end
  end
  return 0
end

-- ---------------------------------------------------------------------------
-- set
-- ---------------------------------------------------------------------------

local function set_layers(ctx, root)
  local name = ctx.positional[2]
  if name == nil or name == "" then
    log.failure(1, "kwik layer set needs a layer name", USAGE)
  end

  -- `set` positionals are key=value pairs, so pages come only from --pages
  local pairs_list = {}
  for i = 3, #ctx.positional do
    local k, v = ctx.positional[i]:match("^([^=]+)=(.*)$")
    if not k then
      log.failure(1, "not a key=value pair: " .. ctx.positional[i], USAGE)
    end
    pairs_list[#pairs_list + 1] = { key = k, value = v }
  end

  local dry_run = args.bool(ctx, "dry-run")

  local report = ops.set(root, {
    book = args.value(ctx, "book"),
    layer = name,
    pages = args.list(ctx, "pages"),
    class = args.value(ctx, "class"),
    dry_run = dry_run,
    props_file = args.value(ctx, "props-file") or args.value(ctx, "props"),
    pairs = pairs_list,
    unset = args.list(ctx, "unset"),
    asset = args.value(ctx, "asset"),
    folder = args.value(ctx, "folder"),
    verb = ctx.positional[1],
  })

  if ctx.flags.json == true then
    print(kwik.json_encode(report))
    return 0
  end
  log.step("%s properties on %s", dry_run and "would set" or "set", report.layer)
  for _, p in ipairs(report.pages) do
    log.note("%s: %s", p.page, p.file)
    for _, k in ipairs(p.keys) do
      log.note("  %s = %s (%s)", k.key, k.source, k.kind)
    end
  end
  return 0
end

-- ---------------------------------------------------------------------------
-- remove
-- ---------------------------------------------------------------------------

local function remove_layers(ctx, root)
  local name = ctx.positional[2]
  if name == nil or name == "" then
    log.failure(1, "kwik layer remove needs a layer name", USAGE)
  end

  local dry_run = args.bool(ctx, "dry-run")

  local report = ops.remove(root, {
    book = args.value(ctx, "book"),
    layer = name,
    pages = args.list(ctx, "pages"),
    named = named_pages(ctx, 3),
    class = args.value(ctx, "class"),
    images = args.bool(ctx, "images"),
    dry_run = dry_run,
    verb = ctx.positional[1],
  })

  if ctx.flags.json == true then
    print(kwik.json_encode(report))
    return 0
  end
  log.step("%s %s%s", dry_run and "would remove" or "removed", report.layer,
    report.class and (" (class " .. report.class .. ")") or "")
  for _, p in ipairs(report.pages) do
    log.note("%s", p.page)
    for _, f in ipairs(p.files) do
      log.note("  %s", f)
    end
    for _, f in ipairs(p.images) do
      log.note("  %s", f)
    end
  end
  return 0
end

-- ---------------------------------------------------------------------------
-- rename
-- ---------------------------------------------------------------------------

-- rename_layer(ctx, root) — the core is `lib.layer_ops.rename`; this reads the
-- argv (`layer rename <layer> <newName> [<book>] --pages …`).
local function rename_layer(ctx, root)
  ops.rename(root, {
    book = args.value(ctx, "book"),
    book_positional = ctx.positional[4],
    layer = ctx.positional[2],
    new_name = ctx.positional[3],
    pages = args.list(ctx, "pages"),
    named = {},
    force = args.bool(ctx, "force"),
    dry_run = args.bool(ctx, "dry-run"),
    json = ctx.flags.json == true,
  })
  return 0
end

-- ---------------------------------------------------------------------------

function M.run(ctx)
  local root = args.value(ctx, "project", ".")
  project.require_project(root)

  local sub = ctx.positional[1]

  if sub == nil or sub == "list" then
    return list_layers(ctx, root)
  end
  if sub == "add" or sub == "create" then
    return add_layers(ctx, root)
  end
  if sub == "set" or sub == "update" then
    return set_layers(ctx, root)
  end
  if sub == "get" or sub == "show" then
    return get_layer(ctx, root)
  end
  if sub == "diff" or sub == "compare" then
    return diff_layer(ctx, root)
  end
  if sub == "remove" or sub == "delete" then
    return remove_layers(ctx, root)
  end
  if sub == "rename" or sub == "mv" then
    return rename_layer(ctx, root)
  end

  log.failure(1, "unknown layer subcommand " .. tostring(sub), USAGE)
end

return M
