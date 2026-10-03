-- lib.asset_ops — the data-returning core of `kwik asset` (SPEC.md §23).
--
-- `commands/asset.lua` owns argv, presentation and exit codes; this module owns
-- the operations. Every entry point takes `(root, opts)` — `opts` carries the
-- already-parsed values, never a `ctx` — and **returns the report table** the
-- command encodes as `--json` (or raises through `log.failure`). That is what
-- makes the editor controller and the CLI verb the same writer, and the same
-- reader, without either rebuilding argv (docs/EDITOR.md §5).
--
-- `opts` is the parsed flag set: `book` (the `--book` flag) and
-- `book_positional` (the book named on the command line — `--book` displaces
-- it), `folder`, `page`, `orphans`, `asset` (the asset argument), `layer`,
-- `class`, `type`, `pages` (the `--pages` list), `no_attach`, `prune` and
-- `dry_run`.
--
-- Nothing here prints: a dry run reports the files it would write in `wrote` (and
-- writes none), so the command turns that list into `would write <path>`.

local asset = require("lib.asset")
local classes = require("lib.classes")
local log = require("lib.log")
local scaffold = require("lib.scaffold")
local scene = require("lib.scene")

local M = {}

-- The usage line lives here because the operations raise usage errors too.
M.USAGE = "usage: kwik asset [list] [<book>] [<folder>] [--page <p>] [--linked] [--orphans] "
  .. "[--json] | kwik asset show [<book>] [<folder>] [--json] "
  .. "| kwik asset check [<book>] [--json] "
  .. "| kwik asset link <asset> <layer> --class <c> --book <b> [--pages …] [key=value …] "
  .. "| kwik asset unlink <asset> <layer> --class <c> --book <b> [--pages …] "
  .. "| kwik asset sync [<book>] [--prune] [--dry-run] [--json]"

-- The finding kinds `check` counts and the command summarises (SPEC.md §23.3).
M.KINDS = { "bad-entry", "broken", "dangling", "duplicate", "stale", "unlinked" }

-- ---------------------------------------------------------------------------
-- shared resolution
-- ---------------------------------------------------------------------------

-- require_book(root, opts) -> book
--
-- `--book` wins over the positional, then env.book, then the only book
-- (`lib.scaffold`). A book without `assets/` is not a book the asset verbs can
-- work on, so it is refused here rather than deeper in the operation.
local function require_book(root, opts)
  local book, source = scaffold.resolve_book(root, {
    flag = opts.book,
    positional = opts.book_positional,
  })
  if not book then
    log.failure(3, "cannot tell which book to use: " .. source, "pass --book <book>")
  end
  if not kwik.fs.is_dir(asset.assets_dir(root, book)) then
    log.failure(3, "book " .. book .. " has no assets/ in " .. root,
      "is it a book? `kwik book` lists the project's books")
  end
  return book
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

-- list(root, opts) -> { book, folders = { { name, files }, … } }
--
-- The filesystem scan the editor's asset table shows: every file under
-- `assets/`, grouped by heading, marked with whether `model.lua` records it and
-- with the links it carries. `--orphans` keeps only the files no entry records;
-- `--page` and the folder filter narrow it.
function M.list(root, opts)
  local book = require_book(root, opts)
  local model = read_model(root, book)
  local by_key = asset.index(model)
  local folder = opts.folder
  local page = opts.page
  local orphans_only = opts.orphans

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
  return out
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

-- show(root, opts) -> { book, model, sections = { { name, linkable, entries } } }
--
-- `model.lua` section by section, each entry with the file's presence and its
-- links. `model` is `"missing"` when the book has no file yet, which is an
-- ordinary answer rather than an error (SPEC.md §23.1).
function M.show(root, opts)
  local book = require_book(root, opts)
  local model, missing = read_model(root, book)

  local sections = {}
  for _, section in ipairs(asset.sections(model)) do
    if section_matches(section.name, opts.folder) then
      sections[#sections + 1] = section
    end
  end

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
  return payload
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

-- check(root, opts) -> { book, clean, counts, findings, editorCanWriteModel }
--
-- The read-only report: the model against the code and the filesystem. The
-- caller owns the exit code (`clean`), so the report is the same whether the
-- book is consistent or not.
function M.check(root, opts)
  local book = require_book(root, opts)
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
  for _, kind in ipairs(M.KINDS) do
    counts[kind] = 0
  end
  for _, f in ipairs(findings) do
    counts[f.kind] = counts[f.kind] + 1
  end

  return {
    book = book,
    clean = #findings == 0,
    counts = counts,
    findings = findings,
    editorCanWriteModel = asset.editor_can_write_model(root),
  }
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
    log.failure(1, "which asset?", M.USAGE)
  end
  return asset.resolve(root, book, arg, folder)
end

-- resolve_link_pages(root, book, layer, opts) -> { page, … }
--
-- `--pages`/`--page` win; otherwise the pages that declare `<layer>`. A
-- page-level link has no layer, so it needs an explicit page.
local function resolve_link_pages(root, book, layer, opts)
  local named = scaffold.collect_pages(opts.pages or {}, {})
  local page = opts.page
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

-- write_all(writes) — write the built files. The operations never print, so a
-- dry run skips this call and reports `wrote` instead.
local function write_all(writes)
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

-- link_audio(root, book, opts) -> the audio report
--
-- The page-level audio component (SPEC.md §23.4): `components/<page>/audios/
-- <type>/<name>.lua` from the plugin's `audio/audio.lua`, the name in the
-- scene's `components.audios.<type>`, and a `{ page = … }` link in `model.lua`'s
-- `audios` — no layer.
local function link_audio(root, book, opts)
  local layer = opts.layer
  local class = opts.class
  if layer and layer ~= "" then
    log.failure(1, "asset link --class audio takes no <layer>",
      "audio is a page component: pass --page <page>")
  end

  local named = scaffold.collect_pages(opts.pages or {}, {})
  local page = opts.page or (#named == 1 and named[1] or nil)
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

  local entry, message, candidates = resolve_asset(root, book, opts.asset, opts.folder)
  if not entry then
    if candidates then
      log.failure(3, message .. ":\n  " .. table.concat(candidates, "\n  "),
        "add --folder <folder> or pass the full path")
    end
    log.failure(3, message, "`kwik asset list` shows what is there")
  end
  local kind = opts.type
  if kind and not AUDIO_TYPES[kind] then
    log.failure(1, "--type must be short, long or sync", M.USAGE)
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

  if not opts.dry_run then
    write_all(writes)
  end
  report[#report + 1] = {
    page = page, class = class, type = parts.kind, name = parts.name,
    file = component, component = true, generated = existing == nil,
  }

  return {
    book = book,
    asset = entry.key,
    class = class,
    section = "audios",
    value = entry.name,
    dryRun = opts.dry_run or false,
    model = model_path,
    modelMissing = missing or false,
    pages = report,
    wrote = write_paths(writes),
  }
end

-- link(root, opts) -> the link report
--
-- `--class audio` is the page-level component (link_audio above); every other
-- class is a layer binding: the class file, the scene's class list and one
-- `model.lua` link per page. Every write is built before any is made, so the
-- link is all-or-nothing across the pages and the model (SPEC.md §23.7).
function M.link(root, opts)
  local book = require_book(root, opts)
  local class = opts.class
  if not class or class == "" then
    log.failure(1, "kwik asset link needs --class", M.USAGE)
  end
  if class == "audio" then
    return link_audio(root, book, opts)
  end

  local layer = opts.layer
  local entry, message, candidates = resolve_asset(root, book, opts.asset, opts.folder)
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
    log.failure(1, "kwik asset link needs <layer> for --class " .. class, M.USAGE)
  end

  local pages = resolve_link_pages(root, book, layer, opts)
  if #pages == 0 then
    log.failure(3, "no page declares the layer " .. layer,
      "pass --pages <page> or add the layer first")
  end

  local dry = opts.dry_run
  local no_attach = opts.no_attach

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
      local rendered, err = classes.render(root, class, layer, {
        tables = binding.tables,
        -- pin the layer module when the class name has an underscore (ISSUES #29)
        layer_mod = "App." .. book .. ".components." .. page .. ".layers."
          .. (layer:gsub("/", ".")),
      })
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

  if not dry then
    write_all(writes)
  end

  return {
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
  }
end

-- unlink(root, opts) -> the unlink report
--
-- The inverse of `link`: the `model.lua` link goes, the class file's properties
-- are cleared (the file itself stays — a class is the user's, SPEC.md §23.5).
-- A page-level audio link clears the component's `properties.filename` and
-- `folder` instead, and takes no layer.
function M.unlink(root, opts)
  local book = require_book(root, opts)
  local class = opts.class
  local layer = opts.layer
  if not class or class == "" then
    log.failure(1, "kwik asset unlink needs --class", M.USAGE)
  end
  local entry, message = resolve_asset(root, book, opts.asset, opts.folder)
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
    parts = audio_parts(entry.key, opts.type)
    if not parts then
      log.failure(3, entry.key .. " is not a page audio asset",
        "audio files live under assets/audios/short|long|sync/")
    end
  end

  local pages = resolve_link_pages(root, book, layer, opts)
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

  local dry = opts.dry_run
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
  if not dry then
    write_all(writes)
  end

  return {
    book = book,
    asset = entry.key,
    class = class,
    section = binding.section,
    dryRun = dry or false,
    model = model_path,
    pages = report,
    wrote = write_paths(writes),
  }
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

-- sync(root, opts) -> the sync report
--
-- Reconcile `model.lua` with the code and the files: add what the code names,
-- report what it does not back, and (re)populate the registry sections from
-- disk. `--prune` drops the broken and stale entries and links instead of only
-- reporting them; `--dry-run` reports without writing. The caller owns the exit
-- code, which is 3 while anything is broken and `--prune` is not asked for.
function M.sync(root, opts)
  local book = require_book(root, opts)
  local text, missing, model_path = asset.read_text(root, book)
  local model, reason = asset.parse_text(text)
  if not model then
    log.failure(3, model_path .. " cannot be read: " .. tostring(reason),
      "fix the line it names, or delete the file so the scan starts from the code")
  end

  local prune = opts.prune
  local dry = opts.dry_run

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

  return report
end

return M
