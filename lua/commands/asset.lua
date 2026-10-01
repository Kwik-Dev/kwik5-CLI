-- commands/asset — the asset library (`kwik asset`, SPEC.md §23).
--
-- The console half of the editor's asset panel. This revision ships the
-- **read-only** verbs the ROADMAP stages first (2.1–2.2):
--
--   * `show`  — read `<book>/assets/model.lua` and print its sections, entries
--               and links (`lib.asset` parses the literal in an empty env);
--   * `list`  — scan `<book>/assets/` the way the editor's asset table does,
--               marking the linked and the unreferenced files;
--   * `check` — the read-only report: compare the model with the code and the
--               filesystem, exit 3 when anything is found.
--
-- `link` / `unlink` / `sync` (the writers) and the `--asset` shortcut on `layer
-- add`/`layer set` are later tasks (ROADMAP 2.3–2.4). Nothing here writes: no
-- scene, index or model edit, no network, no cache.
--
-- Exit codes follow SPEC.md §23.7/§13: 9 not a project, 3 conflicts (`check`
-- findings included) and 1 usage.

local args = require("lib.args")
local asset = require("lib.asset")
local log = require("lib.log")
local project = require("lib.project")
local scaffold = require("lib.scaffold")
local scene = require("lib.scene")

local M = {}

local USAGE = "usage: kwik asset [list] [<book>] [<folder>] [--page <p>] [--linked] [--orphans] "
  .. "[--json] | kwik asset show [<book>] [<folder>] [--json] "
  .. "| kwik asset check [<book>] [--json]"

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

function M.run(ctx)
  local root = args.value(ctx, "project", ".")
  project.require_project(root)

  local verb, arg1, arg2 = split(ctx)
  if verb == "link" or verb == "unlink" or verb == "sync" then
    log.failure(1, "kwik asset " .. verb .. " is not implemented yet",
      "this revision ships the read-only verbs: list, show, check (ROADMAP 2.1–2.2)")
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
  return list_assets(ctx, root, book, folder)
end

return M
