-- commands/asset — the asset library (`kwik asset`, SPEC.md §23).
--
-- The console half of the editor's asset panel:
--
--   * `show`  — read `<book>/assets/model.lua` and print its sections, entries
--               and links (`lib.asset` parses the literal in an empty env);
--   * `list`  — scan `<book>/assets/` the way the editor's asset table does,
--               marking the linked and the unreferenced files;
--   * `check` — the read-only report: compare the model with the code and the
--               filesystem, exit 3 when anything is found;
--   * `link`  — bind an asset to a layer's class: write (or edit) the class
--               file, attach the class in the scene, and merge `model.lua`;
--   * `unlink` — the inverse: drop the link and clear the class property;
--   * `sync`  — reconcile `model.lua` with the code and the files (`--prune`
--               drops what nothing references).
--
-- The `--asset` shortcut on `layer add`/`layer set` (SPEC.md §23.6) reuses
-- `lib.asset`'s binding table and writer, so it and `link` cannot drift; the
-- page-level `link --class audio` form writes an audio component, the scene's
-- `components.audios.<type>` list and a `{ page = … }` link. `list`/`show`/`check`
-- never write; the writers are all-or-nothing across the selected pages and
-- `model.lua`.
--
-- Exit codes follow SPEC.md §23.7/§13: 9 not a project, 3 conflicts (`check`
-- findings included) and 1 usage.

local args = require("lib.args")
local asset = require("lib.asset")
local classes = require("lib.classes")
local log = require("lib.log")
local project = require("lib.project")
local scaffold = require("lib.scaffold")
local scene = require("lib.scene")

local M = {}

local USAGE = "usage: kwik asset [list] [<book>] [<folder>] [--page <p>] [--linked] [--orphans] "
  .. "[--json] | kwik asset show [<book>] [<folder>] [--json] "
  .. "| kwik asset check [<book>] [--json] "
  .. "| kwik asset link <asset> <layer> --class <c> --book <b> [--pages …] [key=value …] "
  .. "| kwik asset unlink <asset> <layer> --class <c> --book <b> [--pages …] "
  .. "| kwik asset sync [<book>] [--prune] [--dry-run] [--json]"

-- The verb's first positional is a verb only when it names one (SPEC.md §23.2);
-- `ls` → `list`, `doctor` → `check`, `use` → `link`.
local VERBS = {
  list = "list", ls = "list",
  show = "show",
  check = "check", doctor = "check",
  link = "link", use = "link",
  unlink = "unlink",
  sync = "sync",
}

local KINDS = { "bad-entry", "broken", "dangling", "duplicate", "stale", "unlinked" }

-- ---------------------------------------------------------------------------
-- shared resolution
-- ---------------------------------------------------------------------------

local function split(ctx)
  local first = ctx.positional[1]
  if first and VERBS[first] then
    return VERBS[first], ctx.positional[2], ctx.positional[3]
  end
  return "list", first, ctx.positional[2]
end

-- folder_matches(path, folder) -> bool
--
-- `<folder>` is one of the editor's own or any directory the book has
-- (SPEC.md §23.2). An exact path, a path prefix and the folder's last segment
-- all match, so `sync` reaches `audios/sync` and `videos` reaches
-- `videos/my_png_seq`.
local function folder_matches(path, folder)
  if not folder or folder == "" then
    return true
  end
  if path == folder or path:sub(1, #folder + 1) == folder .. "/" then
    return true
  end
  return path:match("[^/]+$") == folder
end

-- `show` filters sections, where `sync`/`web`/… are the editor's singular names.
local SECTION_ALIAS = {
  audio = "audios", sync = "syncs", video = "videos", particle = "particles",
  sprite = "sprites", web = "www", www = "www", image = "images",
  font = "fonts", thumbnail = "thumbnails",
}

local function section_matches(name, folder)
  if not folder or folder == "" then
    return true
  end
  return name == folder or SECTION_ALIAS[folder] == name
end

-- link_labels(links) -> { "<page>/<layer>", …, "<page>" }
local function link_labels(links)
  local out = {}
  for _, link in ipairs(links or {}) do
    if #link.layers == 0 then
      out[#out + 1] = link.page
    else
      for _, name in ipairs(link.layers) do
        out[#out + 1] = link.page .. "/" .. name
      end
    end
  end
  return out
end

-- links_json(links) -> a JSON array | nil
--
-- An empty Lua table has no JSON array form (the encoder emits `{}`), so an
-- entry with no links carries no `links` key — the same shape the model file
-- writes. A page-level link carries no `layers` for the same reason.
local function links_json(links)
  if not links or #links == 0 then
    return nil
  end
  local out = {}
  for _, link in ipairs(links) do
    local item = { page = link.page }
    if #link.layers > 0 then
      item.layers = link.layers
    end
    out[#out + 1] = item
  end
  return out
end

local function read_model(root, book)
  local path = asset.model_path(root, book)
  local model, err = asset.read(root, book)
  if err == nil then
    return model, nil
  end
  if err == "missing" then
    return {}, "missing"
  end
  log.failure(3, path .. " cannot be read: " .. tostring(err),
    "fix the line it names, or delete the file so the scan starts from the code")
end

-- ---------------------------------------------------------------------------
-- list — the console assetTable (SPEC.md §23.3)
-- ---------------------------------------------------------------------------

local function page_matches(entry, page)
  if not page or page == "" then
    return true
  end
  -- `--page` is the images folder or the page's own assets (audio links)
  if entry.path == "images/" .. page then
    return true
  end
  for _, link in ipairs(entry.links or {}) do
    if link.page == page then
      return true
    end
  end
  return false
end

local function list_assets(ctx, root, book, folder)
  local model = read_model(root, book)
  local by_key = asset.index(model)
  local page = args.value(ctx, "page")
  local orphans_only = args.bool(ctx, "orphans")

  local groups, order = {}, {}
  local function group(top)
    if not groups[top] then
      groups[top] = {}
      order[#order + 1] = top
    end
    return groups[top]
  end

  for _, entry in ipairs(asset.scan(root, book)) do
    local record = by_key[entry.key]
    entry.model = record ~= nil
    entry.links = record and record.entry.links or {}
    if folder_matches(entry.path, folder) and page_matches(entry, page)
      and not (orphans_only and entry.model) then
      local list = group(entry.top)
      list[#list + 1] = entry
    end
  end
  table.sort(order)
  for _, top in ipairs(order) do
    table.sort(groups[top], function(a, b) return a.key < b.key end)
  end

  if args.bool(ctx, "json") then
    local out = { book = book, folders = {} }
    for _, top in ipairs(order) do
      local files = {}
      for _, entry in ipairs(groups[top]) do
        local item = {
          name = entry.name,
          path = entry.path,
          key = entry.key,
          folder = entry.folder and true or false,
          model = entry.model and true or false,
        }
        local links = links_json(entry.links)
        if links then
          item.links = links
        end
        files[#files + 1] = item
      end
      out.folders[#out.folders + 1] = { name = top, files = files }
    end
    print(kwik.json_encode(out))
    return 0
  end

  if #order == 0 then
    log.note("no assets under %s", asset.assets_dir(root, book))
    return 0
  end
  local linked = args.bool(ctx, "linked")
  for _, top in ipairs(order) do
    log.step("%s", top)
    for _, entry in ipairs(groups[top]) do
      local suffix = entry.folder and " (folder)" or ""
      if linked then
        local labels = link_labels(entry.links)
        suffix = suffix .. (#labels > 0 and ("  " .. table.concat(labels, ", ")) or "  (unlinked)")
      end
      log.note("%s%s", entry.key, suffix)
    end
  end
  return 0
end

-- ---------------------------------------------------------------------------
-- show — model.lua (SPEC.md §23.3)
-- ---------------------------------------------------------------------------

local function entry_json(root, book, entry)
  local out = {
    name = entry.name,
    path = entry.path,
    key = entry.key or "",
    folder = entry.folder and true or false,
    exists = asset.exists(root, book, entry),
  }
  if entry.sheetInfo then
    out.sheetInfo = entry.sheetInfo
  end
  local links = links_json(entry.links)
  if links then
    out.links = links
  end
  return out
end

local function show_assets(ctx, root, book, folder)
  local model, missing = read_model(root, book)

  local sections = {}
  for _, section in ipairs(asset.sections(model)) do
    if section_matches(section.name, folder) then
      sections[#sections + 1] = section
    end
  end

  if args.bool(ctx, "json") then
    local payload = {
      book = book,
      model = missing and "missing" or "assets/model.lua",
      sections = {},
    }
    for _, section in ipairs(sections) do
      local entries = {}
      for _, entry in ipairs(section.entries) do
        entries[#entries + 1] = entry_json(root, book, entry)
      end
      payload.sections[#payload.sections + 1] = {
        name = section.name,
        linkable = section.linkable and true or false,
        entries = entries,
      }
    end
    print(kwik.json_encode(payload))
    return 0
  end

  if missing then
    log.warn("no %s; no asset is recorded yet", asset.model_path(root, book))
  end
  for _, section in ipairs(sections) do
    log.step("%s%s", section.name, section.linkable and "" or " (registry)")
    if #section.entries == 0 then
      log.note("  (empty)")
    end
    for _, entry in ipairs(section.entries) do
      local state = asset.exists(root, book, entry) and "present" or "missing"
      local labels = link_labels(entry.links)
      log.note("%-44s %s  %s%s", entry.key or "(no name)", state,
        #labels > 0 and ("links: " .. table.concat(labels, ", ")) or "links: none",
        entry.sheetInfo and ("  sheetInfo=" .. entry.sheetInfo) or "")
    end
  end
  return 0
end

-- ---------------------------------------------------------------------------
-- check — the read-only health report (SPEC.md §23.3)
-- ---------------------------------------------------------------------------

-- scene_index(root, book) -> { page = { layer = entry } }, for the dangling and
-- duplicate checks (a link names a page and a layer the project must have).
local function scene_index(root, book)
  local cache = {}
  return function(page, layer)
    if cache[page] == nil then
      local src = kwik.fs.read(root .. "/Solar2D/App/" .. book .. "/" .. page .. ".lua")
      local entries = {}
      for _, entry in ipairs((src and scene.parse(src)) or {}) do
        entries[entry.name] = entry
      end
      cache[page] = entries
    end
    local entry = cache[page][layer]
    return entry
  end
end

local function check_assets(ctx, root, book)
  local model_path = asset.model_path(root, book)
  local model = read_model(root, book)
  local sections = asset.sections(model)
  local _, by_section = asset.index(model)
  local refs = asset.referenced(root, book)

  local findings = {}
  local function finding(kind, message, detail)
    detail = detail or {}
    detail.kind = kind
    detail.message = message
    findings[#findings + 1] = detail
  end

  local pages = {}
  for _, name in ipairs(asset.pages(root, book)) do
    pages[name] = true
  end
  local layer_entry = scene_index(root, book)

  -- an entry's shape, its file, and each of its links
  local seen_key, seen_layer = {}, {}
  for _, section in ipairs(sections) do
    for _, entry in ipairs(section.entries) do
      local where = section.name .. "/" .. (entry.key or entry.name)
      if entry.name == "" then
        finding("bad-entry", "an entry in " .. section.name .. " has an empty name")
      end

      if entry.key then
        if entry.key:sub(1, 1) == "/" or entry.key:find("%.%.") then
          finding("broken", where .. " is not under assets/")
        elseif not asset.exists(root, book, entry) then
          finding("broken", where .. (entry.folder and " is not a folder under assets/"
            or " is not a file under assets/"))
        end
        if section.name == "www" and entry.key:sub(1, 4) ~= "www/" then
          finding("bad-entry", where .. " is a web entry whose file is not under assets/www/")
        end
      end

      if entry.name:find("@[24]x") then
        local base = { name = entry.name:gsub("@[24]x", ""), path = entry.path }
        if not asset.exists(root, book, base) then
          finding("bad-entry", where .. " is a @2x/@4x file with no 1x sibling")
        end
      end

      if entry.key then
        local id = section.name .. "\0" .. entry.key
        if seen_key[id] then
          finding("duplicate", "two entries in " .. section.name .. " share the key " .. entry.key)
        end
        seen_key[id] = true
      end

      for _, link in ipairs(entry.links) do
        if link.page == "" then
          finding("bad-entry", where .. " has a link with an empty page")
        elseif not pages[link.page] then
          finding("dangling", where .. " links to page " .. link.page
            .. ", which the project does not have")
        else
          for _, layer_name in ipairs(link.layers) do
            local found = layer_entry(link.page, layer_name)
            if not found then
              finding("dangling", where .. " links to layer " .. link.page .. "/" .. layer_name
                .. ", which is not in the scene")
            end
            local id = section.name .. "\0" .. link.page .. "/" .. layer_name
            if seen_layer[id] then
              finding("duplicate", link.page .. "/" .. layer_name
                .. " is in two " .. section.name .. " entries")
            end
            seen_layer[id] = true
            -- a `video_png` layer needs the folder form (SPEC.md §23.3)
            if section.name == "videos" and not entry.folder and found then
              for _, class in ipairs(found.classes) do
                if class == "video_png" then
                  finding("bad-entry", where .. " is a video_png asset that is not a folder")
                end
              end
            end
          end
        end
      end
    end
  end

  -- what the code names, keyed by section (audios and syncs overlap under
  -- `assets/audios/`, so a bare key would be ambiguous)
  local ref_by_key, ref_at = {}, {}
  for _, ref in ipairs(refs) do
    local id = ref.section .. "\0" .. ref.key
    ref_by_key[id] = true
    ref_at[id] = ref_at[id] or { pages = {}, layers = {} }
    ref_at[id].pages[ref.page] = true
    if ref.layer then
      ref_at[id].layers[ref.page .. "/" .. ref.layer] = true
    end
  end

  for _, ref in ipairs(refs) do
    local known = by_section[ref.section]
    if not (known and known[ref.key]) then
      finding("unlinked", ref.property .. " names " .. ref.key
        .. ", which has no " .. ref.section .. " entry in model.lua",
        { key = ref.key, page = ref.page, layer = ref.layer, source = ref.source })
    end
  end

  for _, section in ipairs(sections) do
    if section.linkable then
      for _, entry in ipairs(section.entries) do
        if entry.key then
          local id = section.name .. "\0" .. entry.key
          if not ref_by_key[id] then
            finding("stale", entry.key .. " is not referenced by any class")
          else
            for _, link in ipairs(entry.links) do
              local backed
              if #link.layers > 0 then
                backed = false
                for _, layer_name in ipairs(link.layers) do
                  if ref_at[id].layers[link.page .. "/" .. layer_name] then
                    backed = true
                  end
                end
              else
                backed = ref_at[id].pages[link.page] == true
              end
              if not backed then
                finding("stale", "the link " .. link.page
                  .. (#link.layers > 0 and ("/" .. table.concat(link.layers, ", ")) or "")
                  .. " on " .. entry.key .. " is not backed by a class")
              end
            end
          end
        end
      end
    end
  end

  local counts = {}
  for _, kind in ipairs(KINDS) do
    counts[kind] = 0
  end
  for _, f in ipairs(findings) do
    counts[f.kind] = counts[f.kind] + 1
  end
  local editor_writes = asset.editor_can_write_model(root)

  if args.bool(ctx, "json") then
    print(kwik.json_encode({
      book = book,
      clean = #findings == 0,
      counts = counts,
      findings = findings,
      editorCanWriteModel = editor_writes,
    }))
  else
    log.step("checking %s", model_path)
    if editor_writes then
      log.warn("the editor can still write model.lua: set env.props.assetModelWrite = false (SPEC.md §23.10)")
    end
    if #findings == 0 then
      log.ok("model.lua is consistent with the code and the files")
    else
      for _, f in ipairs(findings) do
        log.fail("%-10s %s", f.kind, f.message)
      end
      local parts = {}
      for _, kind in ipairs(KINDS) do
        if counts[kind] > 0 then
          parts[#parts + 1] = counts[kind] .. " " .. kind
        end
      end
      log.note("%d finding(s): %s", #findings, table.concat(parts, ", "))
    end
  end

  return #findings == 0 and 0 or 3
end

-- ---------------------------------------------------------------------------
-- link / unlink — the writers (SPEC.md §23.4–§23.5)
-- ---------------------------------------------------------------------------

-- The class binding and the asset resolution both live in `lib.asset` so
-- `layer add/set --asset` (SPEC.md §23.6) uses the exact same rules.
local class_asset = asset.class_tables

-- resolve_asset(root, book, arg, folder) -> entry | nil, message, candidates
-- A thin wrapper that owns the usage error; the search is `asset.resolve`.
local function resolve_asset(root, book, arg, folder)
  if not arg or arg == "" then
    log.failure(1, "which asset?", USAGE)
  end
  return asset.resolve(root, book, arg, folder)
end

-- resolve_link_pages(ctx, root, book, layer) -> { page, … }
--
-- `--pages`/`--page` win; otherwise the pages that declare `<layer>`. A
-- page-level link has no layer, so it needs an explicit page.
local function resolve_link_pages(ctx, root, book, layer)
  local named = scaffold.collect_pages(args.list(ctx, "pages"), {})
  local page = args.value(ctx, "page")
  if page and page ~= "" then
    named[#named + 1] = page
  end

  local known = {}
  for _, name in ipairs(asset.pages(root, book)) do
    known[name] = true
  end

  if #named == 0 and layer then
    for _, name in ipairs(asset.pages(root, book)) do
      local src = kwik.fs.read(root .. "/Solar2D/App/" .. book .. "/" .. name .. ".lua")
      if src and scene.find(src, layer) then
        named[#named + 1] = name
      end
    end
  end

  local out = {}
  for _, name in ipairs(named) do
    if not known[name] then
      log.failure(3, "page " .. name .. " is not in book " .. book,
        "`kwik page` lists the book's pages")
    end
    out[#out + 1] = name
  end
  return out
end

-- has_class(entry, class) -> bool
local function has_class(entry, class)
  for _, name in ipairs(entry.classes or {}) do
    if name == class then
      return true
    end
  end
  return false
end

-- write_all(writes, dry) — write the built files, or list them.
local function write_all(writes, dry)
  if dry then
    for _, w in ipairs(writes) do
      log.note("would write %s", w.path)
    end
    return
  end
  for _, w in ipairs(writes) do
    local _, err = kwik.fs.write(w.path, w.content)
    if err then
      log.failure(10, "cannot write " .. w.path .. ": " .. tostring(err))
    end
  end
end

local function write_paths(writes)
  local out = {}
  for _, w in ipairs(writes) do
    out[#out + 1] = w.path
  end
  return out
end

-- link_asset(ctx, root, book, asset_arg, layer, class) -> exit code
-- audio_parts(key, type) -> { sub, filename, kind, name } | nil
--
-- An audio asset's pieces: the class file records `filename` and `folder`
-- (`sub`, e.g. `short` or `sync/en`), the scene lists it under `audios.<kind>`
-- (`short`/`long`/`sync`) and the component is named after the file without its
-- extension (SPEC.md §23.4).
local AUDIO_TYPES = { short = true, long = true, sync = true }

local function audio_parts(key, kind)
  if key:sub(1, 7) ~= "audios/" then
    return nil
  end
  local rel = key:sub(8)
  local sub, filename = rel:match("^(.*)/([^/]+)$")
  if not sub then
    return nil
  end
  return {
    sub = sub,
    filename = filename,
    kind = kind or (AUDIO_TYPES[sub:match("^([^/]+)")] and sub:match("^([^/]+)") or "short"),
    name = filename:gsub("%.[^%.]+$", ""),
  }
end

-- link_audio(ctx, root, book, asset_arg, layer, class) -> exit code
--
-- The page-level audio component (SPEC.md §23.4): `components/<page>/audios/
-- <type>/<name>.lua` from the plugin's `audio/audio.lua`, the name in the
-- scene's `components.audios.<type>`, and a `{ page = … }` link in `model.lua`'s
-- `audios` — no layer.
local function link_audio(ctx, root, book, asset_arg, layer, class)
  if layer and layer ~= "" then
    log.failure(1, "asset link --class audio takes no <layer>",
      "audio is a page component: pass --page <page>")
  end

  local named = scaffold.collect_pages(args.list(ctx, "pages"), {})
  local page = args.value(ctx, "page") or (#named == 1 and named[1] or nil)
  if #named > 1 then
    log.failure(1, "--class audio links one page at a time", "pass a single --page")
  end
  if not page then
    log.failure(1, "--class audio needs --page", "for example: --page page1")
  end
  local found = false
  for _, name in ipairs(asset.pages(root, book)) do
    if name == page then
      found = true
    end
  end
  if not found then
    log.failure(3, "page " .. page .. " is not in book " .. book,
      "`kwik page` lists the book's pages")
  end

  local folder = args.value(ctx, "folder")
  local entry, message, candidates = resolve_asset(root, book, asset_arg, folder)
  if not entry then
    if candidates then
      log.failure(3, message .. ":\n  " .. table.concat(candidates, "\n  "),
        "add --folder <folder> or pass the full path")
    end
    log.failure(3, message, "`kwik asset list` shows what is there")
  end
  local kind = args.value(ctx, "type")
  if kind and not AUDIO_TYPES[kind] then
    log.failure(1, "--type must be short, long or sync", USAGE)
  end
  local parts = audio_parts(entry.key, kind)
  if not parts then
    log.failure(3, entry.key .. " is not a page audio asset",
      "audio files live under assets/audios/short|long|sync/")
  end
  if kind and kind ~= parts.sub:match("^([^/]+)") then
    log.failure(3, "--type " .. kind .. " does not match " .. entry.key,
      "the asset's folder decides its audio subclass")
  end

  local component = root .. "/Solar2D/App/" .. book .. "/components/" .. page
    .. "/audios/" .. parts.kind .. "/" .. parts.name .. ".lua"
  local scene_path = root .. "/Solar2D/App/" .. book .. "/" .. page .. ".lua"

  local writes, report = {}, {}
  local existing = kwik.fs.read(component)
  local content
  if existing then
    -- re-link edits the component in place, like `layer set` (SPEC.md §23.4)
    content = existing
    for _, w in ipairs({
      { "properties", "filename", parts.filename },
      { "properties", "folder", parts.sub },
    }) do
      local next_src, werr = asset.set_property_string(content, w[1], w[2], w[3])
      if not next_src then
        log.failure(3, component .. ": " .. tostring(werr))
      end
      content = next_src
    end
  else
    local rendered, err = classes.render(root, "audio", parts.name, {
      -- `filename`/`folder` are the class's binding; `type` is the component's
      -- own "global"/"recorded" field, unrelated to short/long/sync.
      tables = { properties = { filename = parts.filename, folder = parts.sub } },
      fields = { type = "" },
    })
    if not rendered then
      log.failure(3, tostring(err), "is the plugin installed? run: kwik update")
    end
    content = rendered
  end
  writes[#writes + 1] = { path = component, content = content }

  local src = kwik.fs.read(scene_path)
  if not src then
    log.failure(3, "page " .. page .. " has no scene at " .. scene_path)
  end
  local updated, serr = scene.insert_audio(src, parts.kind, parts.name)
  if not updated then
    log.failure(3, scene_path .. ": " .. tostring(serr))
  end
  writes[#writes + 1] = { path = scene_path, content = updated }

  local text, missing, model_path = asset.read_text(root, book)
  local model, mreason = asset.parse_text(text)
  if not model then
    log.failure(3, model_path .. " cannot be read: " .. tostring(mreason),
      "fix the line it names, or delete the file so the scan starts from the code")
  end
  local keyed = asset.split_key(entry.key, false)
  local next_text, aerr = asset.add_link({
    text = text,
    section = "audios",
    key = entry.key,
    name = keyed.name,
    path = keyed.path,
    page = page,
  })
  if not next_text then
    log.failure(3, model_path .. ": " .. tostring(aerr))
  end
  writes[#writes + 1] = { path = model_path, content = next_text }

  write_all(writes, args.bool(ctx, "dry-run"))
  report[#report + 1] = {
    page = page, class = class, type = parts.kind, name = parts.name,
    file = component, component = true, generated = existing == nil,
  }

  if args.bool(ctx, "json") then
    print(kwik.json_encode({
      book = book,
      asset = entry.key,
      class = class,
      section = "audios",
      value = entry.name,
      dryRun = args.bool(ctx, "dry-run") or false,
      model = model_path,
      modelMissing = missing or false,
      pages = report,
      wrote = write_paths(writes),
    }))
  else
    log.step("%s %s → audio/%s", args.bool(ctx, "dry-run") and "would link" or "linking",
      entry.key, parts.kind)
    log.note("%s  %s", page, component)
    log.ok("%s %s", args.bool(ctx, "dry-run") and "planned" or "linked", entry.key)
  end
  return 0
end

local function link_asset(ctx, root, book, asset_arg, layer, class)
  if not class or class == "" then
    log.failure(1, "kwik asset link needs --class", USAGE)
  end
  if class == "audio" then
    return link_audio(ctx, root, book, asset_arg, layer, class)
  end

  local folder = args.value(ctx, "folder")
  local entry, message, candidates = resolve_asset(root, book, asset_arg, folder)
  if not entry then
    if candidates then
      log.failure(3, message .. ":\n  " .. table.concat(candidates, "\n  "),
        "add --folder <folder> or pass the full path")
    end
    log.failure(3, message, "`kwik asset list` shows what is there")
  end

  local binding = class_asset(class, entry.key)
  if not binding then
    log.failure(3, "unknown asset class " .. class,
      "known: video, video_png, particles, sprite, web, sync")
  end
  if class == "video_png" and not entry.folder then
    log.failure(3, entry.key .. " is not a folder; video_png needs a frame sequence",
      "put the frames under assets/videos/<name>/ without a video file")
  end
  if class ~= "video_png" and entry.folder then
    log.failure(3, entry.key .. " is a folder; only video_png links a folder")
  end
  if not layer or layer == "" then
    log.failure(1, "kwik asset link needs <layer> for --class " .. class, USAGE)
  end

  local pages = resolve_link_pages(ctx, root, book, layer)
  if #pages == 0 then
    log.failure(3, "no page declares the layer " .. layer,
      "pass --pages <page> or add the layer first")
  end

  local dry = args.bool(ctx, "dry-run")
  local no_attach = args.bool(ctx, "no-attach")

  -- build every write first: link is all-or-nothing across the pages and the
  -- model (SPEC.md §23.7)
  local writes, report = {}, {}
  for _, page in ipairs(pages) do
    local scene_path = root .. "/Solar2D/App/" .. book .. "/" .. page .. ".lua"
    local src = kwik.fs.read(scene_path)
    if not src then
      log.failure(3, "page " .. page .. " has no scene at " .. scene_path)
    end
    local found = scene.find(src, layer)
    if not found then
      log.failure(3, "page " .. page .. " does not declare the layer " .. layer,
        "`kwik layer --book " .. book .. " --page " .. page .. "` lists it")
    end

    local class_path = root .. "/Solar2D/App/" .. book .. "/components/" .. page
      .. "/layers/" .. layer .. "_" .. class .. ".lua"
    local existing = kwik.fs.read(class_path)
    local content
    if existing then
      content = existing
      for _, w in ipairs(binding.writes) do
        local next_src, err = asset.set_property_string(content, w[1], w[2], w[3])
        if not next_src then
          log.failure(3, class_path .. ": " .. tostring(err))
        end
        content = next_src
      end
    else
      local rendered, err = classes.render(root, class, layer, { tables = binding.tables })
      if not rendered then
        log.failure(3, tostring(err), "is the plugin installed? run: kwik update")
      end
      content = rendered
    end
    writes[#writes + 1] = { path = class_path, content = content }

    local attached = has_class(found, class)
    if not no_attach and not attached then
      local want = {}
      for _, c in ipairs(found.classes or {}) do
        want[#want + 1] = c
      end
      want[#want + 1] = class
      local updated, err = scene.set_classes(src, layer, want)
      if not updated then
        log.failure(3, scene_path .. ": " .. tostring(err))
      end
      writes[#writes + 1] = { path = scene_path, content = updated }
      attached = true
    end

    report[#report + 1] = {
      page = page,
      layer = layer,
      class = class,
      file = class_path,
      generated = existing == nil,
      attached = attached,
    }
  end

  -- model.lua: one link per page, applied in order
  local text, missing, model_path = asset.read_text(root, book)
  local model, model_reason = asset.parse_text(text)
  if not model then
    log.failure(3, model_path .. " cannot be read: " .. tostring(model_reason),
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
      layers = { layer },
    })
    if not next_text then
      log.failure(3, model_path .. ": " .. tostring(err))
    end
    text = next_text
  end
  writes[#writes + 1] = { path = model_path, content = text }

  write_all(writes, dry)

  if args.bool(ctx, "json") then
    print(kwik.json_encode({
      book = book,
      asset = entry.key,
      class = class,
      section = binding.section,
      value = binding.value,
      dryRun = dry or false,
      model = model_path,
      modelMissing = missing or false,
      pages = report,
      wrote = write_paths(writes),
    }))
  else
    log.step("%s %s → %s", dry and "would link" or "linking", entry.key, class)
    for _, r in ipairs(report) do
      log.note("%s/%s  %s%s", r.page, r.layer, r.file, r.generated and "  (generated)" or "")
    end
    log.ok("%s %s on %d page(s)", dry and "planned" or "linked", entry.key, #pages)
  end
  return 0
end

-- unlink_asset(ctx, root, book, asset_arg, layer, class) -> exit code
local function unlink_asset(ctx, root, book, asset_arg, layer, class)
  if not class or class == "" then
    log.failure(1, "kwik asset unlink needs --class", USAGE)
  end
  local folder = args.value(ctx, "folder")
  local entry, message = resolve_asset(root, book, asset_arg, folder)
  if not entry then
    log.failure(3, message, "`kwik asset show` lists the model's entries")
  end
  local binding = asset.CLASS_BINDING[class]
  if not binding then
    log.failure(3, "unknown asset class " .. class,
      "known: video, video_png, particles, sprite, web, sync, audio")
  end

  -- A page-level audio link has no layer: `--page` is required and the
  -- component's `properties.filename`/`folder` are cleared (SPEC.md §23.5).
  local audio = class == "audio"
  local parts
  if audio then
    if layer and layer ~= "" then
      log.failure(1, "asset unlink --class audio takes no <layer>",
        "audio is a page component: pass --page <page>")
    end
    parts = audio_parts(entry.key, args.value(ctx, "type"))
    if not parts then
      log.failure(3, entry.key .. " is not a page audio asset",
        "audio files live under assets/audios/short|long|sync/")
    end
  end

  local pages = resolve_link_pages(ctx, root, book, layer)
  if #pages == 0 then
    log.failure(3, "no page to unlink from", "pass --pages <page> or --page <page>")
  end

  local text, missing, model_path = asset.read_text(root, book)
  if missing then
    log.failure(3, model_path .. " does not exist", "there is no link to remove")
  end
  local model, model_reason = asset.parse_text(text)
  if not model then
    log.failure(3, model_path .. " cannot be read: " .. tostring(model_reason))
  end

  local dry = args.bool(ctx, "dry-run")
  local writes, report = {}, {}

  for _, page in ipairs(pages) do
    local next_text, err = asset.drop_link({
      text = text,
      section = binding.section,
      key = entry.key,
      page = page,
      layers = layer and { layer } or nil,
    })
    if not next_text then
      log.failure(3, model_path .. ": " .. tostring(err))
    end
    text = next_text

    if audio then
      local class_path = root .. "/Solar2D/App/" .. book .. "/components/" .. page
        .. "/audios/" .. parts.kind .. "/" .. parts.name .. ".lua"
      local existing = kwik.fs.read(class_path)
      if existing then
        local content = existing
        for _, w in ipairs({ { "properties", "filename", "" }, { "properties", "folder", "" } }) do
          local next_src, werr = asset.set_property_string(content, w[1], w[2], w[3])
          if not next_src then
            log.failure(3, class_path .. ": " .. tostring(werr))
          end
          content = next_src
        end
        writes[#writes + 1] = { path = class_path, content = content }
      end
    elseif layer then
      local class_path = root .. "/Solar2D/App/" .. book .. "/components/" .. page
        .. "/layers/" .. layer .. "_" .. class .. ".lua"
      local existing = kwik.fs.read(class_path)
      if existing then
        local content = existing
        local info = class_asset(class, entry.key)
        for _, w in ipairs(info and info.writes or {}) do
          local next_src, werr = asset.set_property_string(content, w[1], w[2], "")
          if not next_src then
            log.failure(3, class_path .. ": " .. tostring(werr))
          end
          content = next_src
        end
        writes[#writes + 1] = { path = class_path, content = content }
      end
    end
    report[#report + 1] = { page = page, layer = layer, class = class }
  end

  writes[#writes + 1] = { path = model_path, content = text }
  write_all(writes, dry)

  if args.bool(ctx, "json") then
    print(kwik.json_encode({
      book = book,
      asset = entry.key,
      class = class,
      section = binding.section,
      dryRun = dry or false,
      model = model_path,
      pages = report,
      wrote = write_paths(writes),
    }))
  else
    log.step("%s %s ← %s", dry and "would unlink" or "unlinking", entry.key, class)
    for _, r in ipairs(report) do
      log.note("%s/%s", r.page, r.layer or "-")
    end
    log.ok("%s %s", dry and "planned" or "unlinked", entry.key)
  end
  return 0
end

-- ---------------------------------------------------------------------------
-- sync — reconcile model.lua with the code and the files (SPEC.md §23.5)
-- ---------------------------------------------------------------------------

local REGISTRY_SECTIONS = { "images", "fonts", "thumbnails" }

-- entry_backs_ref(entry, ref) -> bool
-- A normalized entry (from `asset.index`) already links ref's page/layer.
local function entry_backs_ref(entry, ref)
  for _, link in ipairs(entry.links or {}) do
    if link.page == ref.page then
      if ref.layer == nil then
        return true
      end
      for _, name in ipairs(link.layers or {}) do
        if name == ref.layer then
          return true
        end
      end
    end
  end
  return false
end

-- registry_entries(root, book, name) -> { { name, path, links = {} }, … }
--
-- The plain file list `sync` writes for `images`/`fonts`/`thumbnails`; they are
-- never link-checked (SPEC.md §23.5).
local function registry_entries(root, book, name)
  local out = {}
  for _, entry in ipairs(asset.scan(root, book)) do
    -- `scan`'s `top` groups `images/<page>` as one heading, so compare the
    -- entry's first path segment instead
    local top = entry.path:match("^([^/]+)") or entry.path
    if top == name then
      out[#out + 1] = { name = entry.name, path = entry.path, links = {} }
    end
  end
  return out
end

-- same_registry(current, wanted) -> bool, for the "only rewrite when it moved"
-- check: name/path in order, `links` ignored (registry entries always have none).
local function same_registry(current, wanted)
  if type(current) ~= "table" or #current ~= #wanted then
    return false
  end
  for i, entry in ipairs(wanted) do
    local have = current[i]
    if (have.name or "") ~= entry.name or (have.path or "") ~= entry.path then
      return false
    end
  end
  return true
end

local function sync_assets(ctx, root, book)
  local text, missing, model_path = asset.read_text(root, book)
  local model, reason = asset.parse_text(text)
  if not model then
    log.failure(3, model_path .. " cannot be read: " .. tostring(reason),
      "fix the line it names, or delete the file so the scan starts from the code")
  end

  local prune = args.bool(ctx, "prune")
  local dry = args.bool(ctx, "dry-run")

  local refs = asset.referenced(root, book)
  local _, by_section = asset.index(model)

  local refs_at = {}
  for _, ref in ipairs(refs) do
    local id = ref.section .. "\0" .. ref.key
    refs_at[id] = refs_at[id] or {}
    refs_at[id][#refs_at[id] + 1] = ref
  end

  local report = {
    book = book,
    model = model_path,
    modelMissing = missing or false,
    dryRun = dry or false,
    prune = prune or false,
    linked = 0,
    missing = {},
    broken = {},
    stale = {},
    registry = {},
    wrote = {},
  }

  -- 1. what the code names that the model does not have (or does not link)
  local additions = {}
  for _, ref in ipairs(refs) do
    local section = by_section[ref.section] or {}
    local entry = section[ref.key]
    if entry and entry_backs_ref(entry, ref) then
      report.linked = report.linked + 1
    else
      additions[#additions + 1] = ref
      report.missing[#report.missing + 1] = {
        section = ref.section,
        key = ref.key,
        page = ref.page,
        layer = ref.layer,
        property = ref.property,
        source = ref.source,
      }
    end
  end

  -- 2. entries/links the code does not back, and files that are not there
  local stale_entries, stale_links, broken = {}, {}, {}
  for _, section in ipairs(asset.sections(model)) do
    if section.linkable then
      for _, entry in ipairs(section.entries) do
        if entry.key then
          local id = section.name .. "\0" .. entry.key
          local mine = refs_at[id] or {}
          if not asset.exists(root, book, entry) then
            broken[#broken + 1] = { section = section.name, key = entry.key }
            report.broken[#report.broken + 1] = {
              section = section.name, key = entry.key,
              message = entry.key .. " is not under assets/",
            }
          elseif #mine == 0 then
            stale_entries[#stale_entries + 1] = { section = section.name, key = entry.key }
            report.stale[#report.stale + 1] = {
              section = section.name, key = entry.key,
              message = entry.key .. " is not referenced by any class",
            }
          else
            for _, link in ipairs(entry.links) do
              local unbacked = {}
              if #link.layers == 0 then
                local backed = false
                for _, ref in ipairs(mine) do
                  if ref.page == link.page and ref.layer == nil then
                    backed = true
                  end
                end
                if not backed then
                  unbacked = nil
                end
              else
                for _, name in ipairs(link.layers) do
                  local backed = false
                  for _, ref in ipairs(mine) do
                    if ref.page == link.page and ref.layer == name then
                      backed = true
                    end
                  end
                  if not backed then
                    unbacked[#unbacked + 1] = name
                  end
                end
              end
              if unbacked == nil or #unbacked > 0 then
                local item = {
                  section = section.name,
                  key = entry.key,
                  page = link.page,
                  layers = unbacked,
                }
                stale_links[#stale_links + 1] = item
                report.stale[#report.stale + 1] = {
                  section = section.name, key = entry.key, page = link.page,
                  layers = unbacked,
                  message = "the link " .. link.page
                    .. (#link.layers > 0 and ("/" .. table.concat(link.layers, ", ")) or "")
                    .. " on " .. entry.key .. " is not backed by a class",
                }
              end
            end
          end
        end
      end
    end
  end

  -- 3. the registry sections: plain file lists, (re)populated from disk
  local registry_apply = {}
  for _, name in ipairs(REGISTRY_SECTIONS) do
    local wanted = registry_entries(root, book, name)
    local current = model[name]
    if not prune and type(current) == "table" then
      local have = {}
      for _, entry in ipairs(wanted) do
        have[entry.path == "" and entry.name or (entry.path .. "/" .. entry.name)] = true
      end
      for _, entry in ipairs(current) do
        local key = asset.key(entry)
        if key and not have[key] then
          have[key] = true
          wanted[#wanted + 1] = { name = entry.name, path = entry.path, links = {} }
        end
      end
    end
    if not same_registry(current, wanted) then
      registry_apply[name] = wanted
      report.registry[name] = #wanted
    end
  end

  -- 4. apply: prune first, then add what the code names, then the registry
  if not dry then
    local function edit(next_text, err)
      if not next_text then
        log.failure(3, model_path .. ": " .. tostring(err))
      end
      return next_text
    end
    if prune then
      for _, item in ipairs(broken) do
        text = edit(asset.drop_entry({ text = text, section = item.section, key = item.key }))
      end
      for _, item in ipairs(stale_entries) do
        text = edit(asset.drop_entry({ text = text, section = item.section, key = item.key }))
      end
      for _, item in ipairs(stale_links) do
        text = edit(asset.drop_link({
          text = text, section = item.section, key = item.key,
          page = item.page, layers = item.layers,
        }))
      end
    end
    for _, ref in ipairs(additions) do
      local folder = kwik.fs.is_dir(asset.assets_dir(root, book) .. "/" .. ref.key)
      local parts = asset.split_key(ref.key, folder)
      local binding = asset.class_tables(ref.class, ref.key)
      local sheetInfo
      if binding and binding.tables.properties then
        sheetInfo = binding.tables.properties.sheetInfo
      end
      text = edit(asset.add_link({
        text = text,
        section = ref.section,
        key = ref.key,
        name = parts.name,
        path = parts.path,
        sheetInfo = sheetInfo,
        page = ref.page,
        layers = ref.layer and { ref.layer } or nil,
      }))
    end
    for name, entries in pairs(registry_apply) do
      text = edit(asset.set_entries({ text = text, section = name, entries = entries }))
    end
    local _, werr = kwik.fs.write(model_path, text)
    if werr then
      log.failure(10, "cannot write " .. model_path .. ": " .. tostring(werr))
    end
    report.wrote = { model_path }
  end

  local code = 0
  if #report.broken > 0 and not prune then
    code = 3
  end

  if args.bool(ctx, "json") then
    print(kwik.json_encode(report))
    return code
  end

  log.step("%s %s", dry and "would sync" or "syncing", model_path)
  log.note("%d link(s) already recorded", report.linked)
  for _, item in ipairs(report.missing) do
    log.note("%s %s/%s%s%s", dry and "would add" or "added", item.section, item.key,
      item.layer and ("  (" .. item.page .. "/" .. item.layer .. ")") or ("  (" .. item.page .. ")"),
      "")
  end
  for _, item in ipairs(report.broken) do
    log.fail("broken   %s", item.message)
  end
  for _, item in ipairs(report.stale) do
    log.warn("stale    %s", item.message)
  end
  for name, count in pairs(report.registry) do
    log.note("registry %s: %d file(s)", name, count)
  end
  if prune then
    log.note("pruned %d broken, %d stale entry/ies, %d stale link(s)",
      #broken, #stale_entries, #stale_links)
  elseif #report.stale > 0 then
    log.note("pass --prune to drop what nothing references")
  end
  log.ok("%s model.lua", dry and "planned" or "synced")
  return code
end

-- ---------------------------------------------------------------------------

function M.run(ctx)
  local root = args.value(ctx, "project", ".")
  project.require_project(root)

  local verb, arg1, arg2 = split(ctx)
  if verb == "link" or verb == "unlink" then
    local book, source = scaffold.resolve_book(root, { flag = args.value(ctx, "book") })
    if not book then
      log.failure(3, "cannot tell which book to use: " .. source, "pass --book <book>")
    end
    if not kwik.fs.is_dir(asset.assets_dir(root, book)) then
      log.failure(3, "book " .. book .. " has no assets/ in " .. root,
        "is it a book? `kwik book` lists the project's books")
    end
    if verb == "link" then
      return link_asset(ctx, root, book, arg1, arg2, args.value(ctx, "class"))
    end
    return unlink_asset(ctx, root, book, arg1, arg2, args.value(ctx, "class"))
  end

  -- `--book` displaces the positional book, so the first positional is the
  -- folder then (`kwik asset show --book asset videos`).
  local book_flag = args.value(ctx, "book")
  local book_pos, folder_pos = arg1, arg2
  if book_flag then
    book_pos, folder_pos = nil, arg1
  end

  local book, source = scaffold.resolve_book(root, {
    flag = book_flag,
    positional = book_pos,
  })
  if not book then
    log.failure(3, "cannot tell which book to use: " .. source, "pass --book <book>")
  end
  if not kwik.fs.is_dir(asset.assets_dir(root, book)) then
    log.failure(3, "book " .. book .. " has no assets/ in " .. root,
      "is it a book? `kwik book` lists the project's books")
  end

  local folder = args.value(ctx, "folder") or folder_pos
  if verb == "show" then
    return show_assets(ctx, root, book, folder)
  end
  if verb == "check" then
    return check_assets(ctx, root, book)
  end
  if verb == "sync" then
    return sync_assets(ctx, root, book)
  end
  return list_assets(ctx, root, book, folder)
end

return M
