-- commands/layer — list, add, set and remove layers (SPEC.md §19.9, §20).
--
-- Layer CRUD. `add` creates a layer and inserts it into each page's scene;
-- `set` writes properties to `<layer>_properties.lua` (or the class file), which
-- survives the next export; `remove` deletes the code and the scene entry;
-- bare `layer` lists what is there.
--
-- Shape is the default kind, because a shape needs no pixel asset. An image
-- layer reuses an existing `assets/images/<page>/<layer>.{png,jpg,jpeg}` or gets
-- a generated dummy.

local args = require("lib.args")
local asset = require("lib.asset")
local binding = require("lib.binding")
local classes = require("lib.classes")
local layer = require("lib.layer")
local log = require("lib.log")
local project = require("lib.project")
local scaffold = require("lib.scaffold")
local scene = require("lib.scene")

local M = {}

local USAGE = "usage: kwik layer [list] | kwik layer add <layer> [--parent <parent>] [--class <c> --asset <file>] | kwik layer set <layer> [key=value…] [--props-file <path>] [--asset <file>] | kwik layer get <layer> [--summary] | kwik layer diff <layer> --against <project> [--summary] | kwik layer remove <layer>"

-- ---------------------------------------------------------------------------
-- shared resolution
-- ---------------------------------------------------------------------------

local function require_book(root, flag)
  local book, source = scaffold.resolve_book(root, { flag = flag })
  if not book then
    log.failure(3, "cannot tell which book to use: " .. source, "pass --book <book>")
  end
  return book
end

-- book_pages(root, book) -> { pages } from the book's index.lua
local function book_pages(root, book)
  return scaffold.index_names(root, book) or {}
end

-- resolve_pages(ctx, root, book, start, default_all) -> { pages }, source
--
-- `--pages` wins; otherwise the positionals after `start`; otherwise, when
-- default_all, every page in the book.
local function resolve_pages(ctx, root, book, start, default_all)
  local named = {}
  if start and start >= 1 then
    for i = start, #ctx.positional do
      named[#named + 1] = ctx.positional[i]
    end
  end

  local pages = scaffold.collect_pages(args.list(ctx, "pages"), named)
  if #pages > 0 then
    return pages, "argument"
  end
  if default_all then
    local all = book_pages(root, book)
    if #all == 0 then
      log.failure(3, "book " .. book .. " has no pages", "create one with: kwik page add " .. book .. " <page>")
    end
    return all, "every page"
  end
  log.failure(1, "which pages? `kwik layer " .. ctx.positional[1] .. "` needs --pages",
    "for example: --pages " .. (book_pages(root, book)[1] or "page1"))
end

local function scene_path(root, book, page)
  return root .. "/Solar2D/App/" .. book .. "/" .. page .. ".lua"
end

local function layers_dir(root, book, page)
  return root .. "/Solar2D/App/" .. book .. "/components/" .. page .. "/layers"
end

local function read_scene(root, book, page)
  local path = scene_path(root, book, page)
  local src = kwik.fs.read(path)
  if not src then
    return nil, path .. " does not exist"
  end
  return src, path
end

-- each_layer(entries, fn[, prefix]) — visit every layer in the scene model, and
-- hand `fn(entry, path)` the layer's full path (`bg`, or `readMe/en` when it is
-- nested — SPEC.md §26.3). Order is the scene's, parents before children.
local function each_layer(entries, fn, prefix)
  for _, e in ipairs(entries or {}) do
    local path = prefix and (prefix .. "/" .. e.name) or e.name
    fn(e, path)
    if e.children then
      each_layer(e.children, fn, path)
    end
  end
end

-- ---------------------------------------------------------------------------
-- class actions ↔ page commands (SPEC.md §19.9) — lib.binding
-- ---------------------------------------------------------------------------

-- layer_actions(root, book, page, name, classes, src) -> { {class, key,
--   value, status}, … }
--
-- The read-only half of lib.binding: each generated class file's M.actions and
-- whether the page's commands resolve it. `layer get` is a report, so it says
-- `unbound` for an empty binding and never fails the exit code on findings.
local function layer_actions(root, book, page, name, classes_list, src)
  local commands = binding.commands(src)
  local dir = layers_dir(root, book, page)
  local out = {}
  for _, c in ipairs(classes_list or {}) do
    local actions = classes.parse_actions(kwik.fs.read(dir .. "/" .. name .. "_" .. c .. ".lua"))
    for _, key in ipairs(binding.sorted_keys(actions)) do
      local value = actions[key]
      local status = value == "" and "unbound" or binding.status(root, book, page, commands, value)
      out[#out + 1] = { class = c, key = key, value = value, status = status }
    end
  end
  return out
end

-- Design -> content scale. `x`/`y` in the layer files are PAGE/DESIGN coords
-- that `Application.getPosition` multiplies by 0.25, while `width`/`height` are
-- content coords passed straight to `display.newRect`. Placement must therefore
-- work in content space, or a layer's grid cell is four times too small.
local SCALE = 0.25

-- placed_rects(root, book, page, canvas, skip) -> { {x,y,w,h,oversized} }
--
-- The content-space rectangles of the layers already on the page, read from
-- their generated files. `skip` is the layer being replaced, whose old slot must
-- not block the new one. A layer bigger than the content canvas is marked
-- `oversized`: it can never be placed without overlap, so it is ignored as an
-- obstacle and centred instead of pushing every later layer off the screen.
local function placed_rects(root, book, page, canvas, skip)
  local dir = layers_dir(root, book, page)
  local src = read_scene(root, book, page)
  local entries = src and scene.parse(src) or {}
  local cw, ch = canvas.width * SCALE, canvas.height * SCALE

  local out = {}
  each_layer(entries, function(_, path)
    if path ~= skip then
      local file = kwik.fs.read(dir .. "/" .. path .. ".lua")
      local x = file and tonumber(file:match("\n%s*x%s*=%s*([%-%d%.]+)"))
      local y = file and tonumber(file:match("\n%s*y%s*=%s*([%-%d%.]+)"))
      local w = file and tonumber(file:match("\n%s*width%s*=%s*([%-%d%.]+)"))
      local h = file and tonumber(file:match("\n%s*height%s*=%s*([%-%d%.]+)"))
      if x and y and w and h then
        out[#out + 1] = {
          x = x * SCALE - w / 2,
          y = y * SCALE - h / 2,
          w = w,
          h = h,
          oversized = w > cw or h > ch,
        }
      end
    end
  end)
  return out
end

-- next_position(canvas, width, height, occupied) -> x, y (design coords)
--
-- Place a generated layer in the first free spot of the content canvas, scanned
-- top-left to bottom-right, so a page built one `layer add` at a time packs
-- instead of stacking layers on each other. `occupied` is what `placed_rects`
-- returned; a fitting layer avoids every non-oversized rectangle, and a layer
-- bigger than the screen (the presets `m`/`l`/`ll` are) is centred, because no
-- position could avoid the overlap.
local function next_position(canvas, width, height, occupied)
  local cw, ch = canvas.width * SCALE, canvas.height * SCALE
  local gap = 4

  local function collides(x, y)
    for _, o in ipairs(occupied or {}) do
      if not o.oversized
        and x < o.x + o.w + gap and o.x < x + width + gap
        and y < o.y + o.h + gap and o.y < y + height + gap then
        return true
      end
    end
    return false
  end

  -- a layer larger than the screen has no overlap-free position
  if width > cw or height > ch then
    return math.floor(canvas.width / 2 + 0.5), math.floor(canvas.height / 2 + 0.5)
  end

  local step = math.max(1, math.floor(math.min(cw, ch) / 60))
  local y = 0
  while y + height <= ch do
    local x = 0
    while x + width <= cw do
      if not collides(x, y) then
        return math.floor((x + width / 2) / SCALE + 0.5),
               math.floor((y + height / 2) / SCALE + 0.5)
      end
      x = x + step
    end
    y = y + step
  end

  -- the canvas is over-full: centre it so it is at least visible
  return math.floor(canvas.width / 2 + 0.5), math.floor(canvas.height / 2 + 0.5)
end

-- ---------------------------------------------------------------------------
-- list
-- ---------------------------------------------------------------------------

local function list_layers(ctx, root)
  local book = require_book(root, args.value(ctx, "book"))
  local pages = resolve_pages(ctx, root, book, 2, true)

  local out = { book = book, pages = {} }
  for _, page in ipairs(pages) do
    local src, path = read_scene(root, book, page)
    if not src then
      log.failure(3, path, "create it with: kwik page add " .. book .. " " .. page)
    end
    local entries, reason = scene.parse(src)
    if not entries then
      log.failure(3, scene_path(root, book, page) .. ": " .. reason,
        "the scene is not one the CLI can read; edit it by hand")
    end

    local list = {}
    each_layer(entries, function(e, layer_path)
      list[#list + 1] = { name = layer_path, classes = e.classes }
    end)
    out.pages[#out.pages + 1] = { page = page, layers = list }
  end

  if ctx.flags.json == true then
    print(kwik.json_encode(out))
    return 0
  end
  for _, p in ipairs(out.pages) do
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

-- DJB2, so `get`/`diff` can say "this file is this revision" without a crypto
-- dependency (and without Lua 5.3 bitwise operators, which gopher-lua is 5.1).
local function digest(text)
  local hash = 5381
  for i = 1, #text do
    hash = (hash * 33 + text:byte(i)) % 4294967296
  end
  return string.format("%08x", hash)
end

-- layer_files(root, book, page, name, classes) -> { {kind, file, path, exists,
--   bytes, sha, src} }
--
-- The files a layer owns. `code` and `properties` are always looked for;
-- `class:<c>` is added for each class asked for.
local function layer_files(root, book, page, name, classes)
  local dir = layers_dir(root, book, page)
  local files = {}
  local function add(kind, file)
    local path = dir .. "/" .. file
    local src = kwik.fs.read(path)
    files[#files + 1] = {
      kind = kind,
      file = file,
      path = path,
      exists = src ~= nil,
      bytes = src and #src or 0,
      sha = src and digest(src) or nil,
      src = src,
    }
  end
  add("code", name .. ".lua")
  add("properties", name .. "_properties.lua")
  for _, c in ipairs(classes or {}) do
    add("class:" .. c, name .. "_" .. c .. ".lua")
  end
  return files
end

-- classes_for(root, book, page, name, want) -> classes
--
-- `--class c` narrows to that one; otherwise the scene's class list.
local function classes_for(root, book, page, name, want)
  if want then
    return { want }
  end
  local src = read_scene(root, book, page)
  local entry = src and scene.find(src, name)
  return entry and entry.classes or {}
end

-- union_classes(here, there) -> classes on either side, here's order first
--
-- `layer diff` asks **each project's own scene** for its class list, then
-- compares the union, so a class the reference declares but this project does
-- not (or the reverse) is still compared rather than invisible (ROADMAP 4.2).
local function union_classes(here, there)
  local out, seen = {}, {}
  for _, list in ipairs({ here or {}, there or {} }) do
    for _, c in ipairs(list) do
      if not seen[c] then
        seen[c] = true
        out[#out + 1] = c
      end
    end
  end
  return out
end

-- summary_of(src) -> { properties = { {key, source}, … }, actions = { … } } | nil
--
-- The class's `M.properties` and `M.actions`, read textually (`--summary`).
-- Ordered, so the text and `--json` output is deterministic.
local function summary_of(src)
  if not src then
    return nil
  end
  local properties = {}
  for _, pair in ipairs(asset.table_pairs(src, "properties")) do
    properties[#properties + 1] = { key = pair.key, source = pair.source }
  end
  local actions = {}
  local parsed = classes.parse_actions(src)
  if parsed then
    local keys = {}
    for k in pairs(parsed) do
      keys[#keys + 1] = k
    end
    table.sort(keys)
    for _, k in ipairs(keys) do
      actions[#actions + 1] = { key = k, source = parsed[k] }
    end
  end
  return { properties = properties, actions = actions }
end

local function summary_map(list)
  local out = {}
  for _, pair in ipairs(list or {}) do
    out[pair.key] = pair.source
  end
  return out
end

-- summary_changes(here, there) -> { {group, key, status, here, against}, … }
--
-- A semantic comparison: added keys (`only here`), removed ones
-- (`only against`) and changed ones (`changed`), rather than a line diff.
local function summary_changes(here, there)
  local out = {}
  for _, group in ipairs({ "properties", "actions" }) do
    local a = summary_map(here and here[group])
    local b = summary_map(there and there[group])
    local keys, seen = {}, {}
    for k in pairs(a) do
      if not seen[k] then
        seen[k] = true
        keys[#keys + 1] = k
      end
    end
    for k in pairs(b) do
      if not seen[k] then
        seen[k] = true
        keys[#keys + 1] = k
      end
    end
    table.sort(keys)
    for _, k in ipairs(keys) do
      local ha, hb = a[k], b[k]
      if ha ~= nil and hb ~= nil then
        if ha ~= hb then
          out[#out + 1] = { group = group, key = k, status = "changed", here = ha, against = hb }
        end
      elseif ha ~= nil then
        out[#out + 1] = { group = group, key = k, status = "only here", here = ha }
      else
        out[#out + 1] = { group = group, key = k, status = "only against", against = hb }
      end
    end
  end
  return out
end

local function get_layer(ctx, root)
  local name = ctx.positional[2]
  if name == nil or name == "" then
    log.failure(1, "kwik layer get needs a layer name", USAGE)
  end

  local book = require_book(root, args.value(ctx, "book"))
  local pages = resolve_pages(ctx, root, book, 3, true)
  local want = args.value(ctx, "class")
  local content = args.bool(ctx, "content") or args.bool(ctx, "src")
  local summary = args.bool(ctx, "summary")

  local report = { book = book, layer = name, pages = {} }
  for _, page in ipairs(pages) do
    local src, path = read_scene(root, book, page)
    if not src then
      log.failure(3, path, "create it with: kwik page add " .. book .. " " .. page)
    end
    local entry = scene.find(src, name)
    if not entry then
      report.pages[#report.pages + 1] = { page = page, present = false }
    else
      local wanted = classes_for(root, book, page, name, want)
      local files = layer_files(root, book, page, name, wanted)
      local page_report = {
        page = page,
        present = true,
        classes = entry.classes,
        files = files,
        actions = layer_actions(root, book, page, name, wanted, src),
      }
      if summary then
        local summaries = {}
        for _, f in ipairs(files) do
          if f.exists then
            summaries[#summaries + 1] = {
              kind = f.kind,
              file = f.file,
              summary = summary_of(f.src),
            }
          end
        end
        page_report.summaries = summaries
      end
      report.pages[#report.pages + 1] = page_report
    end
  end

  if ctx.flags.json == true then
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

-- The line diff itself is `lib.diff`, shared with `command diff` (ROADMAP 4.2)
-- so the two verbs cannot drift.
local diff = require("lib.diff")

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

  local book = require_book(root, args.value(ctx, "book"))
  local pages = resolve_pages(ctx, root, book, 3, true)
  local want = args.value(ctx, "class")
  local summary = args.bool(ctx, "summary")

  local report = { book = book, layer = name, against = against, pages = {} }
  local differing = 0
  for _, page in ipairs(pages) do
    -- each side's own scene decides its class list, and the union is compared
    -- (ROADMAP 4.2), so a class only one side declares is still visible
    local here_classes = classes_for(root, book, page, name, want)
    local there_classes = classes_for(against, book, page, name, want)
    local classes = union_classes(here_classes, there_classes)
    local here = layer_files(root, book, page, name, classes)
    local there = layer_files(against, book, page, name, classes)
    local files = {}
    for i, a in ipairs(here) do
      local b = there[i]
      local status
      if a.exists and b.exists then
        status = (not summary and a.src == b.src) and "identical" or "different"
      elseif a.exists then
        status = "only here"
      elseif b.exists then
        status = "only against"
      else
        status = "missing"
      end
      local entry = {
        kind = a.kind,
        file = a.file,
        status = status,
        here = { path = a.path, bytes = a.bytes, sha = a.sha },
        against = { path = b.path, bytes = b.bytes, sha = b.sha },
      }
      if summary then
        entry.changes = summary_changes(summary_of(a.src), summary_of(b.src))
        -- the same property values are the same layer, however the bytes differ
        if status == "different" and #entry.changes == 0 then
          status = "identical"
          entry.status = "identical"
        end
      elseif status == "different" then
        entry.diff, entry.added, entry.removed =
          diff.unified(a.src, b.src, a.path, b.path, 3)
      elseif status == "only here" then
        entry.diff = diff.unified(a.src, "", a.path, b.path, 3)
      elseif status == "only against" then
        entry.diff = diff.unified("", b.src, a.path, b.path, 3)
      end
      if status == "different" or status == "only here" or status == "only against" then
        differing = differing + 1
      end
      files[#files + 1] = entry
    end
    report.pages[#report.pages + 1] = { page = page, files = files }
  end
  report.differing = differing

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
  if differing == 0 then
    log.ok("%s matches %s", name, against)
  else
    log.note("%d file(s) differ from %s", differing, against)
  end
  return 0
end

-- ---------------------------------------------------------------------------
-- add
-- ---------------------------------------------------------------------------

-- add_page(root, book, page, name, opts) -> report entry (raises on failure)
--
-- Three ways to get the code, in `opts`:
--   src_path      copy an existing layer file (and its class siblings) — the
--                 `page add --layer` semantics, for adding a real layer
--   image         render the image-layer template, resolving or generating the asset
--   (otherwise)   render a shape template
local function add_page(root, book, page, name, opts)
  local src, path = read_scene(root, book, page)
  if not src then
    log.failure(3, path, "create the page first: kwik page add " .. book .. " " .. page)
  end

  local entries, reason = scene.parse(src)
  if not entries then
    log.failure(3, path .. ": " .. reason, "the scene is not one the CLI can read; edit it by hand")
  end

  -- a nested layer is addressed by its full path; `--parent` names the
  -- top-level parent it goes under (SPEC.md §26.3/§26.5)
  local parent = opts.parent
  local full = parent and (parent .. "/" .. name) or name
  if parent then
    local p = scene.find(src, parent)
    if not p then
      log.failure(3, path .. " has no layer " .. parent,
        "add the parent first, or drop --parent")
    end
    if #(p.children or {}) == 0 and #p.classes > 0 then
      log.failure(3, "layer " .. parent .. " has a class, not a child list",
        "a parent that carries a class cannot hold nested layers")
    end
  end

  local existing = scene.find(src, full)
  if existing and not opts.force then
    log.failure(3, path .. " already has a layer " .. full, "pass --force to replace its files")
  end

  local warnings = binding.check(root, book, page, src, opts)

  local layers = layers_dir(root, book, page)
  local files = {}
  local kind, shape

  if opts.src_path then
    local content = kwik.fs.read(opts.src_path)
    if not content then
      log.failure(3, "cannot read " .. opts.src_path)
    end
    opts.exporter = layer.is_exporter_file(content)
    files[#files + 1] = { path = layers .. "/" .. full .. ".lua", content = content }
    for _, class in ipairs(opts.src_classes or {}) do
      local class_content = kwik.fs.read(class.src)
      if not class_content then
        log.failure(3, "cannot read " .. class.src)
      end
      if opts.replacements and #opts.replacements > 0 then
        class_content = scaffold.substitute(class_content, opts.replacements, page)
      end
      files[#files + 1] = {
        path = layers .. "/" .. full .. "_" .. class.name .. ".lua",
        content = class_content,
      }
    end
    kind = "imported"
  else
    local canvas = layer.canvas(root)
    local width, height = layer.parse_size(opts.size, canvas)
    if not width then
      log.failure(1, height, USAGE)
    end
    -- place the layer: replacing one with --force keeps its coordinates, and a
    -- new one packs into the first free spot (next_position)
    local x, y
    if existing and opts.force and not opts.x and not opts.y then
      local prev = kwik.fs.read(layers .. "/" .. full .. ".lua")
      x = prev and tonumber(prev:match("\n%s*x%s*=%s*([%-%d%.]+)"))
      y = prev and tonumber(prev:match("\n%s*y%s*=%s*([%-%d%.]+)"))
    end
    if not x or not y then
      local occupied = placed_rects(root, book, page, canvas, existing and full)
      x, y = next_position(canvas, width, height, occupied)
    end
    x = opts.x or x
    y = opts.y or y
    local rotation = opts.rotation or 0

    if opts.image then
      local ext = opts.type
      local image = layer.find_image(root, book, page, full)
      if image then
        ext = (image:match("%.(%w+)$") or "png"):lower()
        if ext == "jpeg" then
          ext = "jpg"
        end
      else
        if opts.no_dummy then
          log.failure(3, "no image for " .. name,
            "put one at assets/images/" .. page .. "/" .. name .. "." .. ext .. ", or drop --no-dummy")
        end
        local color = layer.parse_color(opts.color or layer.DUMMY_DEFAULT_COLOR)
        local written, err = layer.write_dummy(root, book, page, full, {
          width = width,
          height = height,
          type = ext,
          color = color,
        })
        if not written then
          log.failure(3, err)
        end
        for _, f in ipairs(written) do
          files[#files + 1] = { path = f, existing_ok = true }
        end
      end

      local rendered = layer.render(root, "new_image", {
        weight = "",
        blendMode = "normal",
        name = full,
        kind = "pixel",
        type = ext,
        x = x, y = y, width = width, height = height,
        alpha = 1,
        xScale = 1, yScale = 1, anchorX = 0.5, anchorY = 0.5, rotation = rotation,
        shapedWith = "",
        randXStart = "nil", randXEnd = "nil", randYStart = "nil", randYEnd = "nil",
        attachToEdge = "",
        layerAsBg = "false", isSharedAsset = "false",
      })
      if not rendered then
        log.failure(3, "cannot render the image layer template", "is the plugin installed? run: kwik update")
      end
      files[#files + 1] = { path = layers .. "/" .. full .. ".lua", content = rendered }
      kind = "image"
    else
      local color = layer.parse_color(opts.color or layer.SHAPE_DEFAULT_COLOR)
      local rendered = layer.render(root, opts.shape, {
        weight = "",
        name = full,
        x = x, y = y, width = width, height = height,
        xScale = 1, yScale = 1, anchorX = 0.5, anchorY = 0.5, rotation = rotation,
        fill = color and layer.rgba_table(color) or nil,
        text = name, font = "native.systemFont", size = 24, align = "center",
        imageFile = "", imageFolder = "",
      })
      if not rendered then
        log.failure(3, "cannot render the layer template", "is the plugin installed? run: kwik update")
      end
      files[#files + 1] = { path = layers .. "/" .. full .. ".lua", content = rendered }
      kind = "shape"
      shape = opts.shape
    end

    -- one file per class, rendered from the plugin's defaults
    for _, c in ipairs(opts.classes or {}) do
      local class_opts = { actions = opts.actions }
      if opts.asset_tables and opts.asset_tables[c] then
        class_opts.tables = opts.asset_tables[c]
      end
      local found = classes.locate(root, c)
      if found and found.template and found.template:match("layer_path%.lua$") then
        -- the path class reads `path.filename` at create time and fails when the
        -- file is missing; write a minimal curve next to the page's assets and
        -- point the class at it (a dummy image does the same for an image layer)
        local filename = full .. "_Path_open.json"
        local asset = root .. "/Solar2D/App/" .. book .. "/assets/images/" .. page .. "/" .. filename
        if not kwik.fs.is_file(asset) then
          files[#files + 1] = { path = asset, content = layer.path_json(x, y) }
        end
        class_opts.path_filename = filename
      end
      local rendered, err = classes.render(root, c, full, class_opts)
      if not rendered then
        log.failure(3, err, "is the plugin installed? run: kwik update")
      end
      files[#files + 1] = { path = layers .. "/" .. full .. "_" .. c .. ".lua", content = rendered }
    end
  end

  -- a new parent directory gets the exporter's module stub (SPEC.md §26.5, Q37)
  if parent then
    local index_path = layers .. "/" .. parent .. "/index.lua"
    if not kwik.fs.exists(index_path) then
      local index = layer.nested_index(root)
      if index then
        files[#files + 1] = { path = index_path, content = index }
      end
    end
  end

  if not opts.dry_run then
    for _, f in ipairs(files) do
      -- dummy images are written by kwik.image.write; only source files land here
      if f.content ~= nil then
        local _, werr = kwik.fs.write(f.path, f.content)
        if werr then
          log.failure(10, "cannot write " .. f.path .. ": " .. tostring(werr))
        end
      end
    end
    if not existing then
      local updated, insert_err
      if parent then
        updated, insert_err = scene.insert_child(src, parent, name, opts.classes or {})
      else
        updated, insert_err = scene.insert(src, name, opts.classes or {})
      end
      if not updated then
        log.failure(3, path .. ": " .. tostring(insert_err))
      end
      kwik.fs.write(path, updated)
    end
  end

  local paths = {}
  for _, f in ipairs(files) do
    paths[#paths + 1] = f.path
  end
  return {
    page = page,
    name = name,
    kind = kind,
    source = opts.src_path and (opts.exporter and "exporter" or "file") or "generated",
    shape = shape,
    classes = opts.classes or {},
    files = paths,
    replaced = existing ~= nil,
    warnings = warnings,
  }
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
-- --asset (SPEC.md §23.6) — the one-pass shortcut on add / set
-- ---------------------------------------------------------------------------

-- resolve_asset_class(ctx, root, book, classes_list) -> class, entry, binding | nil
--
-- `--asset <file>` needs exactly one `--class` that names an asset. Returns nil
-- when the flag is absent or the class names no asset (the caller warns and
-- ignores it). The binding and the resolution are `lib.asset`'s, so `layer add
-- --asset` and `asset link` cannot drift apart.
local function resolve_asset_class(ctx, root, book, classes_list)
  local arg = args.value(ctx, "asset")
  if not arg or arg == "" then
    return nil
  end
  if #classes_list == 0 then
    log.failure(1, "--asset needs --class", "for example: --class video")
  end

  local chosen
  for _, c in ipairs(classes_list) do
    if asset.class_tables(c, "x") then
      if chosen then
        log.failure(1, "--asset needs one asset-bearing --class, got " .. chosen
          .. " and " .. c, "link the second class with: kwik asset link")
      end
      chosen = c
    end
  end
  if not chosen then
    log.warn("--class %s names no asset; --asset %s ignored",
      table.concat(classes_list, ","), arg)
    return nil
  end

  local entry, message, candidates = asset.resolve(root, book, arg, args.value(ctx, "folder"))
  if not entry then
    if candidates then
      log.failure(3, message .. ":\n  " .. table.concat(candidates, "\n  "),
        "add --folder <folder> or pass the full path")
    end
    log.failure(3, message, "`kwik asset list` shows what is there")
  end
  return chosen, entry, asset.class_tables(chosen, entry.key)
end

-- apply_asset_links(root, book, pages, layer_name, entry, binding, dry)
--
-- Merge the page/layer link into `model.lua`. Called once with `dry = true`
-- before any file is written, so a model the CLI cannot update refuses the
-- whole `layer add` (SPEC.md §23.6's all-or-nothing).
local function apply_asset_links(root, book, pages, layer_name, entry, binding, dry)
  local text, _, model_path = asset.read_text(root, book)
  local model, reason = asset.parse_text(text)
  if not model then
    log.failure(3, model_path .. " cannot be read: " .. tostring(reason),
      "fix the line it names, or delete the file so the scan starts from the code")
  end

  local sheetInfo
  if binding.tables.properties then
    sheetInfo = binding.tables.properties.sheetInfo
  end
  for _, page in ipairs(pages) do
    local next_text, err = asset.add_link({
      text = text,
      section = binding.section,
      key = entry.key,
      name = entry.name,
      path = entry.path,
      sheetInfo = sheetInfo,
      page = page,
      layers = { layer_name },
    })
    if not next_text then
      log.failure(3, model_path .. ": " .. tostring(err))
    end
    text = next_text
  end

  if not dry then
    local _, err = kwik.fs.write(model_path, text)
    if err then
      log.failure(10, "cannot write " .. model_path .. ": " .. tostring(err))
    end
  end
  return model_path
end

local function add_layers(ctx, root)
  local name = ctx.positional[2]
  if name == nil or name == "" then
    log.failure(1, "kwik layer add needs a layer name", USAGE)
  end
  if not scaffold.valid_name(name) then
    log.failure(1, "invalid layer name " .. tostring(name), "a layer name cannot contain a path separator")
  end

  local book = require_book(root, args.value(ctx, "book"))
  local pages = resolve_pages(ctx, root, book, 3, true)

  -- `--parent` nests the new layer under a top-level layer (SPEC.md §26.5). The
  -- child is a plain name; the parent is the path's first segment.
  local parent = args.value(ctx, "parent")
  if parent and not scaffold.valid_name(parent) then
    log.failure(1, "invalid parent name " .. tostring(parent),
      "--parent takes a top-level layer name (no path separator)")
  end
  local full = parent and (parent .. "/" .. name) or name

  local opts = {
    parent = parent,
    image = args.bool(ctx, "image"),
    force = args.bool(ctx, "force"),
    dry_run = args.bool(ctx, "dry-run"),
    no_dummy = args.bool(ctx, "no-dummy"),
    type = args.value(ctx, "type", "png"):lower(),
    shape = args.value(ctx, "shape", "new_rectangle"),
    size = args.value(ctx, "size") or args.value(ctx, "dummy-size") or "m",
    color = args.value(ctx, "color") or args.value(ctx, "dummy-color"),
    -- explicit placement; without them the layer is tiled into the next free
    -- cell (next_position)
    x = number_flag(ctx, "x"),
    y = number_flag(ctx, "y"),
    rotation = number_flag(ctx, "rotation"),
    actions = parse_actions(ctx),
  }

  -- `--asset` (SPEC.md §23.6) is refused where it cannot mean anything, before
  -- any other validation so the usage error is the one reported.
  if args.value(ctx, "asset") then
    if opts.image then
      log.failure(1, "--asset cannot be combined with --image",
        "an image layer's pixels come from assets/images/<page>/ (SPEC §19.9)")
    end
    if args.value(ctx, "shape") then
      log.failure(1, "--asset cannot be combined with --shape",
        "a shape has no asset; name an asset-bearing class with --class")
    end
    if args.value(ctx, "layer") or args.value(ctx, "src") then
      log.failure(1, "--asset cannot be combined with --layer",
        "a copied layer brings its own code; run `kwik asset link` after it is added")
    end
  end

  -- `--layer <file>` copies an existing layer file and its class siblings, the
  -- same semantics as `page add --layer` (SPEC.md §19.6); without it the layer
  -- is generated from a template.
  local source_spec = args.value(ctx, "layer") or args.value(ctx, "src")
  opts.classes = scaffold.collect_pages(args.list(ctx, "class"), {})

  if source_spec then
    if opts.image or args.value(ctx, "shape") then
      log.failure(1, "--layer cannot be combined with --image or --shape",
        "a copied layer brings its own code")
    end
    -- `--layer <file>@blink,button` is the same shorthand `page add` uses
    local spec, spec_err = scaffold.parse_layer_spec(source_spec)
    if not spec then
      log.failure(1, spec_err, USAGE)
    end
    for _, c in ipairs(spec.classes) do
      opts.classes[#opts.classes + 1] = c
    end

    local path, label = scaffold.resolve_layer(root, spec.path)
    if not path then
      log.failure(3, label, "pass a path relative to the project or Solar2D/")
    end
    opts.src_path = path
    opts.source_label = label
    if #opts.classes > 0 then
      local resolved, reason = scaffold.class_sources(path, scaffold.basename(path), opts.classes)
      if not resolved then
        log.failure(3, reason, "a class file must be a sibling of --layer, named <layer>_<class>.lua")
      end
      opts.src_classes = resolved
    end
    local replacements, err = scaffold.parse_assignments(args.list(ctx, "replace"))
    if not replacements then
      log.failure(1, err, USAGE)
    end
    if args.bool(ctx, "no-replace") then
      opts.replacements = {}
    elseif #replacements > 0 then
      opts.replacements = replacements
    else
      opts.replacements = scaffold.DEFAULT_REPLACEMENTS
    end
  else
    -- classes are generated from the plugin's defaults (lib/classes.lua)
    if #opts.classes > 0 then
      for _, c in ipairs(opts.classes) do
        if not classes.exists(root, c) then
          log.failure(3, "unknown class " .. c,
            "the installed plugin provides: " .. table.concat(classes.known(root), ", "))
        end
      end
    end
    if opts.image and args.value(ctx, "shape") then
      log.failure(1, "--image and --shape are mutually exclusive", USAGE)
    end
    if not opts.image and not layer.SHAPES[opts.shape] then
      log.failure(1, "unknown shape " .. tostring(opts.shape),
        "use one of: new_rectangle, new_ellipse, new_text")
    end
    if opts.image and not ({ png = true, jpg = true, jpeg = true })[opts.type] then
      log.failure(1, "unknown image type " .. tostring(opts.type), "use --type png or --type jpg")
    end
  end

  -- `--asset` (SPEC.md §23.6): the generated class carries the asset property
  -- and model.lua gains the link, in the same pass. Validated against model.lua
  -- before any page is written.
  local asset_class, asset_entry, asset_binding = resolve_asset_class(ctx, root, book, opts.classes)
  if asset_class then
    opts.asset_tables = { [asset_class] = asset_binding.tables }
    apply_asset_links(root, book, pages, full, asset_entry, asset_binding, true)
  end

  local report = { book = book, layer = full, dry_run = opts.dry_run, pages = {} }
  for _, page in ipairs(pages) do
    report.pages[#report.pages + 1] = add_page(root, book, page, name, opts)
  end
  if asset_class then
    apply_asset_links(root, book, pages, full, asset_entry, asset_binding, opts.dry_run)
    report.asset = { key = asset_entry.key, class = asset_class, section = asset_binding.section }
  end

  if ctx.flags.json == true then
    print(kwik.json_encode(report))
    return 0
  end
  log.step("%s %s on %d page(s) of %s", opts.dry_run and "would add" or "added",
    report.pages[1].kind .. " layer " .. full, #pages, book)
  if report.pages[1].source == "exporter" then
    log.warn("imported from the exporter's output: the next export rewrites %s.lua",
      full)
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

local PROPERTIES_HEADER = [[local parent,root, M = newModule(...)
local layerMod = require(M.layerMod)
--
M.properties = {
%s}
--
return M
]]

-- render_value(raw) -> lua source, type
local function render_value(raw)
  local quoted = raw:match('^"(.*)"$')
  if quoted then
    return '"' .. quoted .. '"', "string"
  end
  if raw == "true" or raw == "false" then
    return raw, "boolean"
  end
  if raw == "nil" then
    return "nil", "nil"
  end
  if tonumber(raw) then
    return raw, "number"
  end
  return '"' .. raw .. '"', "string"
end

-- locate `key = { … }` and return open/close offsets of the table.
--
-- Two shapes are produced by the plugin's class templates: the animation one
-- writes `M.properties = { … }`, the filter one nests it in the module table
-- (`local M = { properties = { … } }`). Try the qualified name first, then the
-- bare one, so `layer set --class filter` edits the nested table rather than
-- refusing.
local function locate_table(src, key)
  local names = { key }
  local bare = key:match("^M%.(.+)$")
  if bare then
    names[#names + 1] = bare
  end

  local after
  for _, name in ipairs(names) do
    local _, open = src:find(name:gsub("%W", "%%%1") .. "%s*=%s*{")
    if open then
      after = open
      break
    end
  end
  if not after then
    return nil
  end
  -- after is the `{`
  local depth, i = 0, after
  repeat
    local c = src:sub(i, i)
    if c == "{" then
      depth = depth + 1
    elseif c == "}" then
      depth = depth - 1
    elseif c == "" then
      return nil
    end
    i = i + 1
  until depth == 0
  return after, i - 1
end

-- mask_comments(src) -> src', each comment byte replaced by a space and
-- newlines kept, so byte offsets are unchanged. gopher-lua's pattern engine
-- cannot express "comments between the previous entry and the key" as a
-- quantified group, so the key is searched for in the masked text instead.
local function mask_comments(src)
  local out, i, n = {}, 1, #src
  while i <= n do
    local c = src:sub(i, i)
    if c == '"' or c == "'" then
      local j = i + 1
      while j <= n do
        local d = src:sub(j, j)
        if d == "\\" then
          j = j + 2
        elseif d == c then
          j = j + 1
          break
        else
          j = j + 1
        end
      end
      out[#out + 1] = src:sub(i, j - 1)
      i = j
    elseif c == "-" and src:sub(i + 1, i + 1) == "-" then
      local nl = src:find("\n", i, true)
      if nl then
        out[#out + 1] = string.rep(" ", nl - i)
        out[#out + 1] = "\n"
        i = nl + 1
      else
        out[#out + 1] = string.rep(" ", n - i + 1)
        i = n + 1
      end
    else
      out[#out + 1] = c
      i = i + 1
    end
  end
  return table.concat(out)
end

-- set_key(src, table_key, key, value_source) -> src | nil, reason
--
-- Replaces `key = …` inside `table_key = { … }`, or appends it. Comments and
-- ordering elsewhere are preserved, and both an inline table
-- (`M.properties = { duration = 500 }`) and a multi-line one are handled.
local function set_key(src, table_key, key, value_source)
  local open, close = locate_table(src, table_key)
  if not open then
    return nil, "no `" .. table_key .. " = {` table"
  end

  local body = src:sub(open + 1, close - 1)
  local kpat = key:gsub("%W", "%%%1")
  local value = value_source:gsub("%%", "%%%%")

  -- A synthetic leading comma lets one pattern handle the first entry
  -- (`M.properties = { width = 200 }`) and the ones after it. gopher-lua does
  -- not match `(^[%s]*key…)(…)` — an anchored capture plus a second capture —
  -- so the anchor is avoided rather than used. Comment lines between the
  -- previous entry and the key (the plugin's defaults are full of them) are
  -- masked out, so a key after `-- 'Linear'` is replaced and not duplicated.
  local padded = "," .. body
  local masked = "," .. mask_comments(body)
  local s, e, mpre = masked:find("([,][%s]*" .. kpat .. "%s*=%s*)([^,}]+)")
  if s then
    -- take the prefix from the original, so a masked comment keeps its text
    local pre = padded:sub(s, s + #mpre - 1)
    local replaced = padded:sub(1, s - 1) .. pre .. value .. padded:sub(e + 1)
    return src:sub(1, open) .. replaced:sub(2) .. src:sub(close)
  end

  -- append: keep the closing brace where it was, and make sure the previous
  -- entry is comma-terminated
  local tail = body:match("([ \t\r\n]*)$") or ""
  local trimmed = body:sub(1, #body - #tail):gsub("[ \t\r\n]+$", "")
  if not trimmed:match("{$") and not trimmed:match(",$") then
    trimmed = trimmed .. ","
  end
  local indent = body:match("\n([ \t]*)%S") or "  "
  return src:sub(1, open) .. trimmed .. "\n" .. indent .. key .. " = " .. value_source .. ","
    .. tail .. src:sub(close)
end

-- render_json_value(value) -> lua source, type. A JSON value is already typed,
-- so it needs no `render_value` guessing.
local function render_json_value(value)
  local t = type(value)
  if t == "number" then
    return tostring(value), "number"
  end
  if t == "boolean" then
    return value and "true" or "false", "boolean"
  end
  if t == "string" then
    local escaped = value:gsub("\\", "\\\\"):gsub('"', '\\"')
    return '"' .. escaped .. '"', "string"
  end
  return "nil", "nil"
end

-- flatten_props(value, prefix, out) walks a decoded JSON object, turning nested
-- keys into the dotted form `set` understands (`layerOptions = { deltaX = 40 }`
-- becomes `layerOptions.deltaX`).
local function flatten_props(value, prefix, out)
  if type(value) ~= "table" then
    local source, kind = render_json_value(value)
    out[#out + 1] = { key = prefix, source = source, kind = kind, action = "set" }
    return
  end
  for k, v in pairs(value) do
    local key = prefix and (prefix .. "." .. tostring(k)) or tostring(k)
    flatten_props(v, key, out)
  end
end

-- read_props_file(path) -> { pairs } | raises exit 3
--
-- Two forms, chosen by the first non-blank character:
--   * `{ … }`          a JSON object, nested keys flattened with dots
--   * anything else    `key=value` lines, `#` comments and blanks ignored
local function read_props_file(path)
  local content, err = kwik.fs.read(path)
  if content == nil then
    log.failure(3, "cannot read props file " .. path .. ": " .. tostring(err))
  end

  local pairs_list = {}
  if content:match("^%s*{") then
    local obj, derr = kwik.json_decode(content)
    if type(obj) ~= "table" then
      log.failure(3, path .. " is not a JSON object: " .. tostring(derr),
        'expected a JSON object like {"duration": 500}')
    end
    flatten_props(obj, nil, pairs_list)
    return pairs_list
  end

  for line in (content .. "\n"):gmatch("([^\n]*)\n") do
    local text = line:gsub("^%s+", ""):gsub("%s+$", "")
    if text ~= "" and text:sub(1, 1) ~= "#" then
      local k, v = text:match("^([^=]+)=(.*)$")
      if not k then
        log.failure(3, path .. ": not a key=value line: " .. text,
          "use `key=value` lines or a JSON object")
      end
      local source, kind = render_value(v)
      pairs_list[#pairs_list + 1] = {
        key = k:gsub("%s+$", ""),
        source = source,
        kind = kind,
        action = "set",
      }
    end
  end
  return pairs_list
end

local function set_layers(ctx, root)
  local name = ctx.positional[2]
  if name == nil or name == "" then
    log.failure(1, "kwik layer set needs a layer name", USAGE)
  end

  local pairs_list = {}

  -- `--props-file` (alias `--props`) first, so explicit positionals win
  local props_path = args.value(ctx, "props-file") or args.value(ctx, "props")
  if props_path then
    for _, p in ipairs(read_props_file(props_path)) do
      pairs_list[#pairs_list + 1] = p
    end
  end

  for i = 3, #ctx.positional do
    local k, v = ctx.positional[i]:match("^([^=]+)=(.*)$")
    if not k then
      log.failure(1, "not a key=value pair: " .. ctx.positional[i], USAGE)
    end
    local source, kind = render_value(v)
    pairs_list[#pairs_list + 1] = { key = k, source = source, kind = kind, action = "set" }
  end
  for _, k in ipairs(args.list(ctx, "unset")) do
    pairs_list[#pairs_list + 1] = { key = k, source = "nil", kind = "nil", action = "unset" }
  end

  -- last one wins: a positional (or --unset) beats the same key in --props-file,
  -- and the created-from-scratch file gets one line per key
  local by_key, order = {}, {}
  for _, p in ipairs(pairs_list) do
    if by_key[p.key] == nil then
      order[#order + 1] = p.key
    end
    by_key[p.key] = p
  end
  local deduped = {}
  for _, k in ipairs(order) do
    deduped[#deduped + 1] = by_key[k]
  end
  pairs_list = deduped

  local class = args.value(ctx, "class")
  local book = require_book(root, args.value(ctx, "book"))

  -- `--asset` re-points the class at another file (SPEC.md §23.6). It may
  -- accompany key=value pairs, and is the only reason to call `set` with none.
  local asset_arg = args.value(ctx, "asset")
  local asset_entry, asset_binding
  if asset_arg then
    if not class then
      log.failure(1, "--asset needs --class", "for example: --class video")
    end
    asset_binding = asset.class_tables(class, "x")
    if not asset_binding then
      log.warn("--class %s names no asset; --asset %s ignored", class, asset_arg)
      asset_arg = nil
    else
      local entry, message, candidates = asset.resolve(root, book, asset_arg, args.value(ctx, "folder"))
      if not entry then
        if candidates then
          log.failure(3, message .. ":\n  " .. table.concat(candidates, "\n  "),
            "add --folder <folder> or pass the full path")
        end
        log.failure(3, message, "`kwik asset list` shows what is there")
      end
      asset_entry = entry
      asset_binding = asset.class_tables(class, entry.key)
    end
  end

  if #pairs_list == 0 and not asset_entry then
    log.failure(1, "nothing to set",
      "pass key=value pairs, a --props-file, --unset <key>, or --asset <file>")
  end

  -- `set` positionals are key=value pairs, so pages come only from --pages
  local pages = resolve_pages(ctx, root, book, 0, false)
  if asset_entry then
    -- validate the model merge before the class files are written
    apply_asset_links(root, book, pages, name, asset_entry, asset_binding, true)
  end

  local report = { book = book, layer = name, class = class, dry_run = args.bool(ctx, "dry-run"), pages = {} }
  for _, page in ipairs(pages) do
    local file = layers_dir(root, book, page) .. "/" .. name ..
      (class and ("_" .. class .. ".lua") or "_properties.lua")
    local src = kwik.fs.read(file)
    local existed = src ~= nil

    if not src then
      if class then
        log.failure(3, "no class file: " .. file, "add the class first: kwik page add … --class " .. class)
      end
      -- create the override from scratch (SPEC.md Q20), with the page's own
      -- generated layer loaded as layerMod so the plugin merges onto it
      local lines = {}
      for _, p in ipairs(pairs_list) do
        lines[#lines + 1] = "  " .. p.key .. " = " .. p.source .. ","
      end
      src = PROPERTIES_HEADER:format(table.concat(lines, "\n") .. (lines[1] and "\n" or ""))
    else
      -- keys that start with layerOptions. address M.layerOptions instead
      local updated = src
      for _, p in ipairs(pairs_list) do
        local table_key = "M.properties"
        local key = p.key
        local nested = p.key:match("^layerOptions%.(.+)$")
        if nested then
          table_key, key = "M.layerOptions", nested
        end
        local next_src, err = set_key(updated, table_key, key, p.source)
        if not next_src then
          log.failure(3, file .. ": " .. err, "`set` refuses rather than guess; edit the file by hand")
        end
        updated = next_src
      end
      src = updated
    end

    if asset_entry then
      for _, w in ipairs(asset_binding.writes) do
        local next_src, err = asset.set_property_string(src, w[1], w[2], w[3])
        if not next_src then
          log.failure(3, file .. ": " .. tostring(err))
        end
        src = next_src
      end
    end

    if not args.bool(ctx, "dry-run") then
      kwik.fs.write(file, src)
    end
    report.pages[#report.pages + 1] = {
      page = page,
      file = file,
      keys = pairs_list,
      created = not existed,
    }
  end

  if asset_entry then
    apply_asset_links(root, book, pages, name, asset_entry, asset_binding, args.bool(ctx, "dry-run"))
    report.asset = { key = asset_entry.key, class = class, section = asset_binding.section }
  end

  if ctx.flags.json == true then
    print(kwik.json_encode(report))
    return 0
  end
  log.step("%s properties on %s", args.bool(ctx, "dry-run") and "would set" or "set", name)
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

  local class = args.value(ctx, "class")
  local book = require_book(root, args.value(ctx, "book"))
  local pages = resolve_pages(ctx, root, book, 3, false)
  local with_images = args.bool(ctx, "images")
  local dry_run = args.bool(ctx, "dry-run")

  -- all-or-nothing across the scenes: work out every change first
  local plan = {}
  for _, page in ipairs(pages) do
    local src, path = read_scene(root, book, page)
    if not src then
      log.failure(3, path, "nothing was deleted")
    end
    local entries, reason = scene.parse(src)
    if not entries then
      log.failure(3, path .. ": " .. reason, "nothing was deleted")
    end
    local entry = scene.find(src, name)
    if not entry then
      log.failure(3, path .. " has no layer " .. name, "nothing was deleted")
    end

    -- with --class, only that class leaves the scene; the layer stays
    local updated
    if class then
      local rest = {}
      for _, c in ipairs(entry.classes) do
        if c ~= class then
          rest[#rest + 1] = c
        end
      end
      if #rest == #entry.classes then
        log.failure(3, path .. ": layer " .. name .. " has no class " .. class, "nothing was deleted")
      end
      updated = scene.set_classes(src, name, rest)
    else
      updated = scene.remove(src, name)
    end
    if not updated then
      log.failure(3, path .. ": cannot update the scene", "nothing was deleted")
    end
    plan[#plan + 1] = { page = page, path = path, src = updated, children = entry.children }
  end

  -- the layer's own directory: a nested layer's files live under its parent's
  local parent = name:match("^(.*)/[^/]+$")
  local base = name:match("([^/]+)$") or name

  local report = { book = book, layer = name, class = class, dry_run = dry_run, pages = {} }
  for _, p in ipairs(plan) do
    local dir = layers_dir(root, book, p.page) .. (parent and ("/" .. parent) or "")
    local files = {}
    if class then
      files[#files + 1] = dir .. "/" .. base .. "_" .. class .. ".lua"
    elseif p.children then
      -- a parent takes its whole directory with it (SPEC.md §26.6)
      files[#files + 1] = dir .. "/" .. base
    else
      files[#files + 1] = dir .. "/" .. base .. ".lua"
      files[#files + 1] = dir .. "/" .. base .. "_properties.lua"
      local existing = kwik.fs.list(dir) or {}
      for _, f in ipairs(existing) do
        if f:match("^" .. base:gsub("%W", "%%%1") .. "_[%w_]+%.lua$") and not f:match("_properties%.lua$") then
          files[#files + 1] = dir .. "/" .. f
        end
      end
    end

    local images = {}
    if with_images and not class then
      local image_dir = root .. "/Solar2D/App/" .. book .. "/assets/images/" .. p.page
        .. (parent and ("/" .. parent) or "")
      for _, f in ipairs(kwik.fs.list(image_dir) or {}) do
        if f:match("^" .. base:gsub("%W", "%%%1") .. "[%w_@]*%.%w+$") then
          images[#images + 1] = image_dir .. "/" .. f
        end
      end
      if p.children then
        -- the children's images live under the parent's own image folder
        local nested = image_dir .. "/" .. base
        if kwik.fs.is_dir(nested) then
          images[#images + 1] = nested
        end
      end
    end

    if not dry_run then
      kwik.fs.write(p.path, p.src)
      for _, f in ipairs(files) do
        if kwik.fs.exists(f) then
          kwik.fs.rm_rf(f)
        end
      end
      for _, f in ipairs(images) do
        kwik.fs.rm_rf(f)
      end
    end

    report.pages[#report.pages + 1] = {
      page = p.page,
      scene = p.path,
      files = files,
      images = images,
    }
  end

  if ctx.flags.json == true then
    print(kwik.json_encode(report))
    return 0
  end
  log.step("%s %s%s", dry_run and "would remove" or "removed", name,
    class and (" (class " .. class .. ")") or "")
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
  if sub == "rename" then
    log.failure(1, "layer rename is not implemented yet", "it is specified in SPEC.md §21")
  end

  log.failure(1, "unknown layer subcommand " .. tostring(sub), USAGE)
end

return M
