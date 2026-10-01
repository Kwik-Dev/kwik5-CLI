-- lib.asset — reading a book's asset library (`kwik asset`, SPEC.md §23).
--
-- A book's assets are `<book>/assets/` on disk plus `<book>/assets/model.lua`,
-- the page/layer link map the editor and the CLI share. Two readers:
--
--   * the filesystem scan, the way the editor's `assetHelper.scanAssetFolders`
--     scans it (§23.3, §23.7) — `kwik asset list` is that report;
--   * `model.lua` itself, plus the asset each class names — `show` reads the
--     model, `check` compares it with the code and the files.
--
-- `model.lua` is a data file (`local M = { … } return M`), so it is evaluated in
-- an empty environment, exactly as `lib/classes.lua` loads the plugin's class
-- defaults: a file that reaches for `require`/`os` yields nothing rather than
-- running anything. Class files are different — a class the CLI generated today
-- may not parse at all (ISSUES #24–#26) — so their asset property is read
-- textually and never executed.
--
-- This module reads only. Nothing here writes `model.lua`; the writer (merge
-- textually, preserve unknown sections/fields) belongs to `link`/`unlink`/`sync`
-- (SPEC.md §23.4–§23.5, ROADMAP 2.3+).

local scene = require("lib.scene")
local scaffold = require("lib.scaffold")

local M = {}

-- The linkable sections hold what a class references, and are what `check`/`sync`
-- treat as authoritative; the registry sections are plain file lists
-- (`links = {}`) that `sync` fills and `check` never link-checks (SPEC.md §23.3,
-- §23.5). The order is the one §23.11's reference book uses.
M.LINKABLE = { "audios", "syncs", "videos", "particles", "sprites", "www" }
M.REGISTRY = { "images", "fonts", "thumbnails" }
M.SECTIONS = {
  "audios", "syncs", "videos", "particles", "sprites", "www",
  "images", "thumbnails", "fonts",
}

local LINKABLE = {}
for _, name in ipairs(M.LINKABLE) do
  LINKABLE[name] = true
end

function M.is_linkable(name)
  return LINKABLE[name] == true
end

-- ---------------------------------------------------------------------------
-- the model (`assets/model.lua`)
-- ---------------------------------------------------------------------------

function M.assets_dir(root, book)
  return root .. "/Solar2D/App/" .. book .. "/assets"
end

function M.model_path(root, book)
  return M.assets_dir(root, book) .. "/model.lua"
end

-- parse_file(path) -> model | nil, reason
--
-- Evaluated with no globals: `require`/`os` are undefined, so an unexpected file
-- cannot do anything. `pcall` keeps a malformed literal from escaping as a CLI
-- bug (exit 10); it becomes a diagnosed exit 3 in the caller.
function M.parse_file(path)
  local chunk, err = loadfile(path)
  if not chunk then
    return nil, tostring(err)
  end
  local env = setmetatable({}, {
    __index = function()
      return nil
    end,
  })
  setfenv(chunk, env)
  local ok, mod = pcall(chunk)
  if not ok then
    return nil, tostring(mod)
  end
  if type(mod) ~= "table" then
    return nil, path .. " did not return a table"
  end
  return mod
end

-- read(root, book) -> model | nil, err
--
-- `err` is nil when model.lua parsed, "missing" when there is no file (a book
-- `kwik new` made, or one the editor never opened — SPEC.md §23.1), and the load
-- error when it exists but is not a table literal.
function M.read(root, book)
  local path = M.model_path(root, book)
  if not kwik.fs.is_file(path) then
    return nil, "missing"
  end
  return M.parse_file(path)
end

-- is_folder(entry) -> bool
--
-- A folder asset is a `video_png` sequence: `name` is the folder's own basename,
-- so `{ name = "my_png_seq", path = "videos/my_png_seq" }` is the folder
-- `videos/my_png_seq`, not the file `videos/my_png_seq/my_png_seq`.
-- (SPEC.md §23.10, §23.11.)
function M.is_folder(entry)
  local path = entry.path
  if path == nil or path == "" then
    return false
  end
  return path:match("[^/]+$") == entry.name
end

-- key(entry) -> key | nil
--
-- The canonical key: `path .. "/" .. name` for a file asset, `path` alone for a
-- folder asset (SPEC.md §23.10). An entry with an empty name has no key.
function M.key(entry)
  local name = entry.name
  if name == nil or name == "" then
    return nil
  end
  if M.is_folder(entry) then
    return entry.path
  end
  if entry.path == nil or entry.path == "" then
    return name
  end
  return entry.path .. "/" .. name
end

-- normalize_links(value) -> { { page, layers }, … }
--
-- `layers` is always a list, so a page-level link (audio/sync) reads the same as
-- any other. The absent/empty distinction is restored only on output, where an
-- empty `layers` is left out again (an empty Lua table has no JSON array form).
local function normalize_links(value)
  local out = {}
  for _, link in ipairs(value or {}) do
    local layers = {}
    for _, layer in ipairs(link.layers or {}) do
      layers[#layers + 1] = layer
    end
    out[#out + 1] = { page = link.page or "", layers = layers }
  end
  return out
end

-- sections(model) -> { { name, linkable, entries } }
--
-- Every section the file has, in the canonical order, with the sections this
-- spec does not know appended (in name order) so an unknown one is reported
-- rather than dropped. Each entry is `{ name, path, key, folder, sheetInfo,
-- links }`.
function M.sections(model)
  model = model or {}
  local out, seen = {}, {}

  local function add(name)
    seen[name] = true
    local entries = {}
    for _, entry in ipairs(model[name] or {}) do
      entries[#entries + 1] = {
        name = entry.name or "",
        path = entry.path or "",
        sheetInfo = entry.sheetInfo,
        key = M.key(entry),
        folder = M.is_folder(entry),
        links = normalize_links(entry.links),
      }
    end
    out[#out + 1] = { name = name, linkable = M.is_linkable(name), entries = entries }
  end

  for _, name in ipairs(M.SECTIONS) do
    if model[name] ~= nil then
      add(name)
    end
  end
  local extra = {}
  for name, value in pairs(model) do
    if not seen[name] and type(value) == "table" then
      extra[#extra + 1] = name
    end
  end
  table.sort(extra)
  for _, name in ipairs(extra) do
    add(name)
  end
  return out
end

-- index(model) -> { key = { section, entry } }, section -> { key = entry }
--
-- The second table is what `check` compares the code against: a key belongs to
-- its section (`syncs` and `audios` both live under `assets/audios/`, so a key
-- alone would be ambiguous).
function M.index(model)
  local by_key, by_section = {}, {}
  for _, section in ipairs(M.sections(model)) do
    by_section[section.name] = {}
    for _, entry in ipairs(section.entries) do
      if entry.key then
        by_key[entry.key] = { section = section.name, entry = entry }
        by_section[section.name][entry.key] = entry
      end
    end
  end
  return by_key, by_section
end

-- exists(root, book, entry) -> bool
--
-- A folder asset is a directory under `assets/`, every other entry a file.
function M.exists(root, book, entry)
  local key = entry.key
  if not key then
    return false
  end
  local path = M.assets_dir(root, book) .. "/" .. key
  if entry.folder then
    return kwik.fs.is_dir(path)
  end
  return kwik.fs.is_file(path)
end

-- ---------------------------------------------------------------------------
-- the scan (`assets/`)
-- ---------------------------------------------------------------------------

-- The editor's skip rules (SPEC.md §23.1, §23.7): dotfiles, `*.lua`/`*.json` and
-- the `@2x`/`@4x` variants. `particles/` is the exception — there the `.lua`
-- emitter *is* the asset and `@2x` is not filtered. Dotfiles are skipped in
-- `particles/` too (`.gitkeep` is not an asset).
local function skipped(name, folder)
  if name:sub(1, 1) == "." then
    return true
  end
  if folder == "particles" then
    return false
  end
  local ext = name:match("%.(%w+)$")
  if ext == "lua" or ext == "json" then
    return true
  end
  return name:find("@2x", 1, true) ~= nil or name:find("@4x", 1, true) ~= nil
end

-- A `videos/<dir>/` that holds a real video file is a plain subfolder; one that
-- only holds a frame sequence (`img0001.png`, …) is the asset, and the folder
-- alone is listed (`video_png`, SPEC.md §23.3).
local VIDEO_FILES = { mp4 = true, mov = true, m4v = true, mkv = true, avi = true }

-- group(path) -> the heading `list` prints the file under: `audios/<sub>` and
-- `images/<page>` are split by path, every other folder by its top-level name.
function M.group(path)
  local first = path:match("^([^/]+)") or path
  if first == "audios" or first == "images" then
    return path
  end
  return first
end

-- scan(root, book) -> { { name, path, key, folder, top }, … }
--
-- `path` is the folder under `assets/` with nothing stripped, `key` is the
-- canonical key, `folder` is true for a folder asset and `top` is the `list`
-- grouping. A missing `assets/` scans to an empty list.
function M.scan(root, book)
  local assets = M.assets_dir(root, book)
  local out = {}

  local function relative(dir)
    return dir:sub(#assets + 2)
  end

  local function add(name, path, folder)
    local entry = { name = name, path = path, folder = folder }
    entry.key = folder and path or (path == "" and name or (path .. "/" .. name))
    entry.top = M.group(path)
    out[#out + 1] = entry
  end

  local walk
  walk = function(dir, folder)
    for _, name in ipairs(kwik.fs.list(dir) or {}) do
      local full = dir .. "/" .. name
      if kwik.fs.is_dir(full) then
        walk(full, folder)
      elseif not skipped(name, folder) then
        add(name, relative(dir), false)
      end
    end
  end

  local function holds_video(dir)
    for _, name in ipairs(kwik.fs.list(dir) or {}) do
      local ext = name:match("%.(%w+)$")
      if ext and VIDEO_FILES[ext:lower()] then
        return true
      end
    end
    return false
  end

  for _, top in ipairs(kwik.fs.list(assets) or {}) do
    local top_path = assets .. "/" .. top
    if kwik.fs.is_dir(top_path) then
      if top == "videos" then
        for _, name in ipairs(kwik.fs.list(top_path) or {}) do
          local full = top_path .. "/" .. name
          if kwik.fs.is_dir(full) then
            if holds_video(full) then
              walk(full, "videos")
            else
              add(name, relative(full), true)
            end
          elseif not skipped(name, "videos") then
            add(name, "videos", false)
          end
        end
      else
        walk(top_path, top)
      end
    end
  end

  return out
end

-- ---------------------------------------------------------------------------
-- what the code names (the class files, read textually)
-- ---------------------------------------------------------------------------

-- without_comments(src) -> src with every comment blanked (newlines kept) and
-- string literals intact: a brace inside a comment cannot unbalance a match, and
-- the values stay readable. It appends whole runs, not bytes — gopher-lua's
-- `table.concat` pushes every element, and a per-byte table overflows the
-- 5120-slot registry on a multi-KB class file.
local function blank(text)
  return (text:gsub("[^\n]", " "))
end

local function without_comments(src)
  local out, i, n = {}, 1, #src
  while i <= n do
    local c = src:sub(i, i)
    if c == "-" and src:sub(i + 1, i + 1) == "-" then
      local eqs = src:sub(i + 2):match("^(=*)%[")
      if eqs then
        local close = "]" .. eqs .. "]"
        local found = src:find(close, i + 4 + #eqs, true)
        local stop = found and (found + #close - 1) or n
        out[#out + 1] = blank(src:sub(i, stop))
        i = stop + 1
      else
        local nl = src:find("\n", i, true)
        local stop = nl and (nl - 1) or n
        out[#out + 1] = blank(src:sub(i, stop))
        i = nl or (n + 1)
      end
    elseif c == '"' or c == "'" then
      local quote, j = c, i + 1
      while j <= n do
        local d = src:sub(j, j)
        if d == "\\" then
          j = j + 2
        elseif d == quote then
          j = j + 1
          break
        else
          j = j + 1
        end
      end
      out[#out + 1] = src:sub(i, j - 1)
      i = j
    else
      -- an ordinary run up to (but not including) the next `-` or quote
      local stop = src:find("[-'\"]", i + 1)
      if not stop then
        out[#out + 1] = src:sub(i)
        i = n + 1
      else
        out[#out + 1] = src:sub(i, stop - 1)
        i = stop
      end
    end
  end
  return table.concat(out)
end

-- match_brace(src, open) -> the offset of the `}` closing the `{` at `open`.
local function match_brace(src, open)
  local depth, i = 0, open
  while i <= #src do
    local c = src:sub(i, i)
    if c == "{" then
      depth = depth + 1
    elseif c == "}" then
      depth = depth - 1
      if depth == 0 then
        return i
      end
    end
    i = i + 1
  end
  return nil
end

-- table_body(src, table_name) -> the text between the table's braces | nil
local function table_body(src, table_name)
  local text = without_comments(src or "")
  local _, open = text:find(table_name:gsub("%W", "%%%1") .. "%s*=%s*{")
  if not open then
    return nil
  end
  local close = match_brace(text, open)
  if not close then
    return nil
  end
  return text:sub(open + 1, close - 1)
end

-- property(src, table_name, key) -> value | nil
--
-- The string value of `key = "…"` inside `table_name = { … }`, read textually.
-- A class the CLI generated may not parse (ISSUES #24–#26), so nothing here
-- evaluates a class file: the property is what the file *says*, which is also
-- what `layer set` edits.
function M.property(src, table_name, key)
  local body = table_body(src, table_name)
  if not body then
    return nil
  end
  local kpat = key:gsub("%W", "%%%1")
  local value = body:match(kpat .. '%s*=%s*"([^"]*)"')
  if value == nil then
    value = body:match(kpat .. "%s*=%s*'([^']*)'")
  end
  return value
end

-- scene_audios(src) -> { { folder, name }, … }
--
-- The `components.audios = { short = { "Thunder" }, … }` list a page's audio
-- classes are recorded in (SPEC.md §23.4). A page audio class is page-level: it
-- has no layer, so the scene list is the only place its name is written.
function M.scene_audios(src)
  local body = table_body(src or "", "audios")
  if not body then
    return {}
  end
  local out = {}
  for folder, list in body:gmatch("([%w_]+)%s*=%s*{([^}]*)}") do
    for name in list:gmatch('"([^"]+)"') do
      out[#out + 1] = { folder = folder, name = name }
    end
  end
  return out
end

-- Which property per class names the asset, and the model section it belongs to
-- (SPEC.md §23.1). `prefix` is the section's folder when the property does not
-- carry it: `web.url` is `pages/app/index.html` but the key is
-- `www/pages/app/index.html`; `sync.audioProps.filename` is `sync/alphabet.mp3`
-- but the key is `audios/sync/alphabet.mp3`. `audio` is page-level (no layer).
M.CLASS_BINDING = {
  video     = { table = "properties", key = "url",      section = "videos" },
  video_png = { table = "properties", key = "url",      section = "videos" },
  particles = { table = "properties", key = "filename", section = "particles" },
  sprite    = { table = "properties", key = "filename", section = "sprites" },
  web       = { table = "properties", key = "url",      section = "www",   prefix = "www/" },
  sync      = { table = "audioProps", key = "filename", section = "syncs", prefix = "audios/" },
  audio     = { table = "properties", key = "filename", section = "audios", page_level = true, folder = "folder" },
}

local SECTION_PREFIX = { www = "www/", syncs = "audios/" }

-- asset_key(section, value) -> the canonical key of a class property value.
function M.asset_key(section, value)
  local prefix = SECTION_PREFIX[section]
  if prefix and value:sub(1, #prefix) ~= prefix then
    return prefix .. value
  end
  return value
end

-- pages(root, book) -> { page, … }, in index.lua order with disk-only pages
-- appended (the resolution §19.3 uses).
function M.pages(root, book)
  local out, seen = {}, {}
  for _, name in ipairs(scaffold.index_names(root, book) or {}) do
    if not seen[name] then
      seen[name] = true
      out[#out + 1] = name
    end
  end
  for _, name in ipairs(scaffold.pages_on_disk(root, book)) do
    if not seen[name] then
      seen[name] = true
      out[#out + 1] = name
    end
  end
  return out
end

-- referenced(root, book) -> { { section, key, page, layer, class, source,
--   property, value }, … }
--
-- Every asset a class names, read from the page scenes and the class files. This
-- is the code half of `check`/`sync`; it executes nothing.
function M.referenced(root, book)
  local out = {}
  local book_dir = root .. "/Solar2D/App/" .. book

  for _, page in ipairs(M.pages(root, book)) do
    local src = kwik.fs.read(book_dir .. "/" .. page .. ".lua")
    if src then
      for _, entry in ipairs(scene.parse(src) or {}) do
        for _, class in ipairs(entry.classes) do
          local binding = M.CLASS_BINDING[class]
          if binding and not binding.page_level then
            local path = book_dir .. "/components/" .. page .. "/layers/"
              .. entry.name .. "_" .. class .. ".lua"
            local class_src = kwik.fs.read(path)
            local value = class_src and M.property(class_src, binding.table, binding.key)
            if value and value ~= "" then
              out[#out + 1] = {
                section = binding.section,
                key = M.asset_key(binding.section, value),
                page = page,
                layer = entry.name,
                class = class,
                source = path,
                property = binding.table .. "." .. binding.key,
                value = value,
              }
            end
          end
        end
      end

      for _, audio in ipairs(M.scene_audios(src)) do
        local path = book_dir .. "/components/" .. page .. "/audios/"
          .. audio.folder .. "/" .. audio.name .. ".lua"
        local class_src = kwik.fs.read(path)
        local filename = class_src and M.property(class_src, "properties", "filename")
        if filename and filename ~= "" then
          local folder = class_src and M.property(class_src, "properties", "folder")
          folder = (folder and folder ~= "") and folder or audio.folder
          out[#out + 1] = {
            section = "audios",
            key = "audios/" .. folder .. "/" .. filename,
            page = page,
            layer = nil,
            class = "audio",
            source = path,
            property = "properties.filename",
            value = filename,
          }
        end
      end
    end
  end

  return out
end

-- editor_can_write_model(root) -> bool
--
-- The editor re-renders `model.lua` whole from a template that carries only
-- `videos` (SPEC.md §23.1.2), so while it writes the file a CLI edit can be lost
-- (§23.7). `env.props.assetModelWrite = false` is the agreed opt-out (§23.10); a
-- `main.lua` without it is reported by `check`.
function M.editor_can_write_model(root)
  local main = kwik.fs.read(root .. "/Solar2D/main.lua")
  if not main then
    return false
  end
  return main:find("assetModelWrite%s*=%s*false") == nil
end

return M
