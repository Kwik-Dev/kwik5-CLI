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
-- This module reads, and edits `model.lua` and a class file textually: `add_link`
-- / `drop_link` splice one section of the model (the rest of the file survives
-- byte-for-byte) and `set_property` edits a class file's property the way
-- `layer set` does. `sync` (ROADMAP 2.4) reuses the same writer.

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

-- locate_table(src, table_name) -> open, close | nil
--
-- The braces of a top-level `table_name = { … }`, on the original source.
local function locate_table(src, table_name)
  local clean = without_comments(src or "")
  local _, found = clean:find(table_name:gsub("%W", "%%%1") .. "%s*=%s*{")
  if not found or clean:sub(found, found) ~= "{" then
    return nil
  end
  local close = match_brace(clean, found)
  if not close then
    return nil
  end
  return found, close
end

-- set_property(src, table_name, key, value_source) -> new src | nil, reason
--
-- Replaces `key = "…"` inside `table_name = { … }`, or appends it — the
-- textual rule `layer set` uses, so comments and ordering elsewhere survive.
-- `value_source` is already Lua source (a quoted string). Read textually, never
-- by executing the class file (ISSUES #24–#26).
function M.set_property(src, table_name, key, value_source)
  local open, close = locate_table(src, table_name)
  if not open then
    return nil, "no `" .. table_name .. " = {` table"
  end

  local body = src:sub(open + 1, close - 1)
  local kpat = key:gsub("%W", "%%%1")
  local value = value_source:gsub("%%", "%%%%")

  -- a synthetic leading comma lets one pattern handle the first entry and the
  -- ones after it; the masked copy is the same length, so offsets line up
  local padded = "," .. body
  local masked = "," .. without_comments(body)
  local s, e, mpre = masked:find("([,][%s]*" .. kpat .. "%s*=%s*)([^,}]+)")
  if s then
    local pre = padded:sub(s, s + #mpre - 1)
    local replaced = padded:sub(1, s - 1) .. pre .. value .. padded:sub(e + 1)
    return src:sub(1, open) .. replaced:sub(2) .. src:sub(close)
  end

  -- append: keep the closing brace where it was and comma-terminate the last
  local tail = body:match("([ \t\r\n]*)$") or ""
  local trimmed = body:sub(1, #body - #tail):gsub("[ \t\r\n]+$", "")
  if not trimmed:match("{$") and not trimmed:match(",$") then
    trimmed = trimmed .. ","
  end
  local indent = body:match("\n([ \t]*)%S") or "  "
  return src:sub(1, open) .. trimmed .. "\n" .. indent .. key .. " = " .. value_source .. ","
    .. tail .. src:sub(close)
end

-- set_property_string(src, table_name, key, value) -> new src | nil, reason
-- The quoted-string convenience wrapper.
function M.set_property_string(src, table_name, key, value)
  local quoted = '"' .. tostring(value):gsub("\\", "\\\\"):gsub('"', '\\"') .. '"'
  return M.set_property(src, table_name, key, quoted)
end

-- table_pairs(src, table_name) -> { { key, source }, … }
--
-- The top-level `key = value` pairs of `table_name = { … }`, read textually —
-- nothing is executed, because a class the CLI generated may not parse
-- (ISSUES #24–#26). `source` is the value's Lua source, trimmed; a quoted string
-- comes back unquoted, a nested table keeps its braces. Used by
-- `layer … --summary` (ROADMAP 4.2).
function M.table_pairs(src, table_name)
  local open, close = locate_table(src, table_name)
  if not open then
    return {}
  end
  local body = src:sub(open + 1, close - 1)
  -- the clean copy is the same length, so offsets stay valid on `body`
  local clean = without_comments(body)
  local out = {}
  local i = 1
  while i <= #clean do
    local s, e, key = clean:find("([%a_][%w_%.]*)%s*=", i)
    if not s then
      break
    end
    local v = e + 1
    while v <= #clean and clean:sub(v, v):match("%s") do
      v = v + 1
    end
    local first = clean:sub(v, v)
    local stop
    if first == "{" then
      stop = match_brace(clean, v) or #clean
    elseif first == '"' or first == "'" then
      local j = v + 1
      while j <= #clean do
        local ch = clean:sub(j, j)
        if ch == "\\" then
          j = j + 2
        elseif ch == first then
          break
        else
          j = j + 1
        end
      end
      stop = j
    else
      local j = v
      while j <= #clean and clean:sub(j, j) ~= "," and clean:sub(j, j) ~= "}" do
        j = j + 1
      end
      stop = j - 1
    end
    local raw = body:sub(v, stop):gsub("%s+$", "")
    local quoted = raw:match('^"(.*)"$') or raw:match("^'(.*)'$")
    out[#out + 1] = { key = key, source = quoted or raw }
    i = stop + 1
    if clean:sub(i, i) == "," then
      i = i + 1
    end
  end
  return out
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

-- property_value(section, key) -> the value the class file carries for a
-- canonical key: the inverse of `asset_key` (`www/pages/app/index.html` →
-- `pages/app/index.html`, `audios/sync/alphabet.mp3` → `sync/alphabet.mp3`).
function M.property_value(section, key)
  local prefix = SECTION_PREFIX[section]
  if prefix and key:sub(1, #prefix) == prefix then
    return key:sub(#prefix + 1)
  end
  return key
end

-- class_tables(class, key) -> { section, value, tables, writes } | nil
--
-- The class's asset binding (SPEC.md §23.1, §23.4): the model section, the
-- class-file tables `classes.render` fills, and the textual writes `unlink`
-- reverses. `audio` is page-level and has its own shape, so it returns nil.
-- One definition, shared by `asset link` and `layer add/set --asset` (SPEC.md
-- §23.6).
function M.class_tables(class, key)
  local binding = M.CLASS_BINDING[class]
  if not binding or binding.page_level then
    return nil
  end
  local section = binding.section
  local value = M.property_value(section, key)

  if class == "video" or class == "video_png" or class == "web" then
    -- the plugin's video_png template renders the folder as `elURL` while the
    -- class file stores it as `properties.url` (ISSUES #24/#27)
    local render_key = class == "video_png" and "elURL" or "url"
    return {
      section = section,
      value = value,
      tables = { properties = { [render_key] = value } },
      writes = { { "properties", "url", value } },
    }
  end
  if class == "particles" then
    return {
      section = section,
      value = value,
      tables = { properties = { filename = value } },
      writes = { { "properties", "filename", value } },
    }
  end
  if class == "sprite" then
    local sheet = key:gsub("%.[^%.]+$", "") .. ".lua"
    return {
      section = section,
      value = value,
      tables = { properties = { filename = value, sheetInfo = sheet } },
      writes = {
        { "properties", "filename", value },
        { "properties", "sheetInfo", sheet },
      },
    }
  end
  if class == "sync" then
    local sentence = value:gsub("%.[^%.]+$", "")
    return {
      section = section,
      value = value,
      tables = {
        audioProps = { filename = value },
        textProps = { sentenceDir = sentence },
      },
      writes = {
        { "audioProps", "filename", value },
        { "textProps", "sentenceDir", sentence },
      },
    }
  end
  return nil
end

-- folder_matches(path, folder) -> bool
--
-- `<folder>` is one of the editor's own or any directory the book has
-- (SPEC.md §23.2). An exact path, a path prefix and the folder's last segment
-- all match, so `sync` reaches `audios/sync` and `videos` reaches
-- `videos/my_png_seq`.
function M.folder_matches(path, folder)
  if not folder or folder == "" then
    return true
  end
  if path == folder or path:sub(1, #folder + 1) == folder .. "/" then
    return true
  end
  return path:match("[^/]+$") == folder
end

-- resolve(root, book, arg, folder) -> entry | nil, message, candidates
--
-- An absolute path under the project, a path relative to the book's `assets/`,
-- or a bare filename across the folders (SPEC.md §23.2). An ambiguous bare name
-- returns the candidate keys. The caller owns the exit code and the message.
function M.resolve(root, book, arg, folder)
  local assets = M.assets_dir(root, book)
  local scan = M.scan(root, book)

  local abs = arg
  if arg:sub(1, 1) ~= "/" then
    abs = assets .. "/" .. arg
  end
  if kwik.fs.is_file(abs) or kwik.fs.is_dir(abs) then
    local rel = abs:sub(#assets + 2)
    for _, entry in ipairs(scan) do
      if entry.key == rel then
        return entry
      end
    end
  end

  local matches = {}
  for _, entry in ipairs(scan) do
    if M.folder_matches(entry.path, folder) then
      if entry.key == arg or entry.name == arg
        or entry.key:sub(-(#arg + 1)) == "/" .. arg then
        matches[#matches + 1] = entry
      end
    end
  end
  if #matches == 1 then
    return matches[1]
  end
  if #matches > 1 then
    local candidates = {}
    for _, entry in ipairs(matches) do
      candidates[#candidates + 1] = entry.key
    end
    return nil, "the asset " .. arg .. " is ambiguous", candidates
  end
  return nil, "no asset matches " .. arg .. " under " .. assets, nil
end

-- split_key(key, folder) -> { name, path }
--
-- The inverse of `key`: a folder asset's `path` is the key itself, a file's is
-- the key's directory (`videos/kwikplanet.mp4` → path `videos`, name
-- `kwikplanet.mp4`). `sync` uses it to create a missing entry.
function M.split_key(key, folder)
  if folder then
    return { name = key:match("[^/]+$") or key, path = key }
  end
  local path, name = key:match("^(.*)/([^/]+)$")
  if not path then
    return { name = key, path = "" }
  end
  return { name = name, path = path }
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
      local function scan_layers(entries, prefix)
        for _, entry in ipairs(entries or {}) do
          local name = prefix and (prefix .. "/" .. entry.name) or entry.name
          for _, class in ipairs(entry.classes) do
            local binding = M.CLASS_BINDING[class]
            if binding and not binding.page_level then
              local path = book_dir .. "/components/" .. page .. "/layers/"
                .. name .. "_" .. class .. ".lua"
              local class_src = kwik.fs.read(path)
              local value = class_src and M.property(class_src, binding.table, binding.key)
              if value and value ~= "" then
                out[#out + 1] = {
                  section = binding.section,
                  key = M.asset_key(binding.section, value),
                  page = page,
                  layer = name,
                  class = class,
                  source = path,
                  property = binding.table .. "." .. binding.key,
                  value = value,
                }
              end
            end
          end
          -- a parent can hold nested layers; their class files live under it
          -- (SPEC.md §26.4)
          scan_layers(entry.children, name)
        end
      end
      scan_layers(scene.parse(src), nil)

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

-- ---------------------------------------------------------------------------
-- writing the model (`link` / `unlink` — SPEC.md §23.4–§23.5)
-- ---------------------------------------------------------------------------
--
-- The writer is textual at the **section** granularity: it re-renders only the
-- section it edits and splices it back, so every other section — and every
-- comment outside the edited one — survives byte-for-byte. Entries keep their
-- order; only the edited section is reformatted into the file's canonical
-- shape. A `model.lua` that does not parse is refused (exit 3) rather than
-- rewritten, exactly like `index.lua` (SPEC.md §19.5).

-- parse_text(text) -> model | nil, reason
--
-- `M.parse_file` reads a path; this reads the source, so an edit can validate
-- before it writes. `loadstring` can panic in gopher-lua on a bad chunk, hence
-- the `pcall` around the load itself.
function M.parse_text(text)
  local loader = loadstring or load
  local ok, chunk = pcall(loader, text)
  if not ok or not chunk then
    return nil, "not valid Lua"
  end
  local env = setmetatable({}, {
    __index = function()
      return nil
    end,
  })
  setfenv(chunk, env)
  local ran, mod = pcall(chunk)
  if not ran then
    return nil, tostring(mod)
  end
  if type(mod) ~= "table" then
    return nil, "did not return a table"
  end
  return mod
end

-- read_text(root, book) -> text, missing, path
function M.read_text(root, book)
  local path = M.model_path(root, book)
  local text = kwik.fs.read(path)
  if not text then
    return "local M = {\n}\nreturn M\n", true, path
  end
  return text, false, path
end

-- The keys `render_entry` knows; anything else on an entry is rendered after
-- them, so a field this spec does not model is not dropped by an edit.
local KNOWN_ENTRY_KEYS = { name = true, path = true, sheetInfo = true, links = true }

-- render_value(value) -> Lua source for a scalar or a list of scalars. Only the
-- shapes a `model.lua` entry carries are rendered; a table the writer does not
-- understand is skipped rather than emitted wrongly.
local function render_value(value)
  local t = type(value)
  if t == "string" then
    return '"' .. value:gsub("\\", "\\\\"):gsub('"', '\\"') .. '"'
  end
  if t == "number" or t == "boolean" then
    return tostring(value)
  end
  if t == "table" then
    local quoted = {}
    for _, item in ipairs(value) do
      local source = render_value(item)
      if source then
        quoted[#quoted + 1] = source
      end
    end
    return "{ " .. table.concat(quoted, ", ") .. " }"
  end
  return nil
end

-- extra_entry_keys(entry) -> the entry's keys this writer does not model
local function extra_entry_keys(entry)
  local extra = {}
  for key in pairs(entry) do
    if not KNOWN_ENTRY_KEYS[key] then
      extra[#extra + 1] = key
    end
  end
  table.sort(extra)
  return extra
end

-- render_entry(entry, indent) -> the entry's source, trailing comma included.
-- `indent` is the entry's own indentation (the fixture uses four spaces).
local function render_entry(entry, indent)
  local pad = indent .. "  "
  local lines = { indent .. "{" }

  local function field(name, source)
    lines[#lines + 1] = pad .. name .. " = " .. source .. ","
  end

  field("name", render_value(entry.name or ""))
  field("path", render_value(entry.path or ""))
  if entry.sheetInfo ~= nil then
    field("sheetInfo", render_value(entry.sheetInfo))
  end

  local links = entry.links or {}
  if #links == 0 then
    field("links", "{}")
  else
    lines[#lines + 1] = pad .. "links = {"
    for _, link in ipairs(links) do
      local body = "page = " .. render_value(link.page or "")
      if link.layers and #link.layers > 0 then
        local quoted = {}
        for _, name in ipairs(link.layers) do
          quoted[#quoted + 1] = render_value(name)
        end
        body = body .. ", layers = { " .. table.concat(quoted, ", ") .. " }"
      end
      lines[#lines + 1] = pad .. "  { " .. body .. " },"
    end
    lines[#lines + 1] = pad .. "},"
  end

  for _, key in ipairs(extra_entry_keys(entry)) do
    local source = render_value(entry[key])
    if source then
      field(key, source)
    end
  end

  lines[#lines + 1] = indent .. "},"
  return table.concat(lines, "\n")
end

-- render_section(entries) -> `{ … }` including the braces.
local function render_section(entries)
  if #entries == 0 then
    return "{}"
  end
  local lines = { "{" }
  for _, entry in ipairs(entries) do
    lines[#lines + 1] = render_entry(entry, "    ")
  end
  lines[#lines + 1] = "  }"
  return table.concat(lines, "\n")
end

-- section_span(text, name) -> open, close | nil
--
-- `open`/`close` are the offsets of the section table's braces. Comments are
-- blanked first (the blanking preserves length), so an offset found on the
-- clean text is valid on the original.
local function section_span(text, name)
  local clean = without_comments(text)
  -- gopher-lua chokes on `{%s*` (a `{` followed by a quantifier), so the anchor
  -- ends on the `{`; `find` returns its offset directly.
  local _, found = clean:find("[%s,{]" .. name .. "%s*=%s*{")
  if not found or clean:sub(found, found) ~= "{" then
    return nil
  end
  local close = match_brace(clean, found)
  if not close then
    return nil
  end
  return found, close
end

-- section_span is useful to tests, which assert a splice leaves the rest of
-- the file alone.
M.section_span = section_span

-- section_line_start(text, name) -> offset of the section line's indent | nil
--
-- Only the one-section-per-line shape matters here; a section written inline
-- (`audios = {}, videos = {}`) has no line of its own and is handled by the
-- append path.
local function section_line_start(text, name)
  local clean = without_comments(text)
  local s = clean:find("\n[ \t]*" .. name .. "%s*=%s*{")
  if not s then
    return nil
  end
  return s + 1
end

-- splice_section(text, name, entries) -> new text | nil, reason
--
-- Replace the section's table with the re-rendered entries, or create the
-- section. A created section goes at its canonical position (`M.SECTIONS`
-- order) when a later section is there, so `sync` restores the reference
-- book's shape rather than appending at the end.
local function splice_section(text, name, entries)
  local open, close = section_span(text, name)
  if open then
    return text:sub(1, open - 1) .. render_section(entries) .. text:sub(close + 1)
  end

  local clean = without_comments(text)
  local _, mopen = clean:find("local%s+M%s*=%s*{")
  if not mopen then
    return nil, "no `local M = {` table"
  end
  local mclose = match_brace(clean, mopen)
  if not mclose then
    return nil, "the model table is not closed"
  end

  local body = render_section(entries)
  local order = {}
  for i, section in ipairs(M.SECTIONS) do
    order[section] = i
  end
  local mine = order[name]
  if mine then
    for i = mine + 1, #M.SECTIONS do
      local at = section_line_start(text, M.SECTIONS[i])
      if at then
        local indent = clean:match("\n([ \t]*)" .. M.SECTIONS[i] .. "%s*=%s*{") or "  "
        local line = indent .. name .. " = " .. body .. ",\n"
        return text:sub(1, at - 1) .. line .. text:sub(at)
      end
    end
  end

  local head = text:sub(1, mclose - 1):gsub("[ \t\r\n]+$", "")
  return head .. "\n  " .. name .. " = " .. body .. ",\n" .. text:sub(mclose)
end

-- find_entry(entries, key) -> entry | nil
local function find_entry(entries, key)
  for _, entry in ipairs(entries or {}) do
    if M.key(entry) == key then
      return entry
    end
  end
  return nil
end

-- without_layers(link, layers) -> the link with `layers` dropped, or nil when
-- it was a layer link and no layer is left.
local function without_layers(link, layers)
  if not link.layers or #link.layers == 0 then
    return link
  end
  local kept = {}
  for _, name in ipairs(link.layers) do
    local drop = false
    for _, victim in ipairs(layers or {}) do
      if name == victim then
        drop = true
      end
    end
    if not drop then
      kept[#kept + 1] = name
    end
  end
  if #kept == 0 then
    return nil
  end
  link.layers = kept
  return link
end

-- add_link(spec) -> new text | nil, reason
--
-- spec = { text, section, key, name, path, sheetInfo, page, layers }
--
-- Adds `spec.page`/`spec.layers` to the section's entry for `spec.key`,
-- creating the entry (and, when the file lacks it, the section), and removes
-- those layers from every other entry of that section on that page — the
-- one-asset-per-layer rule (SPEC.md §23.4). `spec.layers` is nil/empty for a
-- page-level link (audio/sync).
function M.add_link(spec)
  local model, reason = M.parse_text(spec.text)
  if not model then
    return nil, "assets/model.lua is not a Lua table: " .. tostring(reason)
  end

  local entries = model[spec.section]
  if entries == nil then
    entries = {}
    model[spec.section] = entries
  elseif type(entries) ~= "table" then
    return nil, "model." .. spec.section .. " is not a list of entries"
  end

  local target = find_entry(entries, spec.key)
  if not target then
    target = { name = spec.name, path = spec.path, links = {} }
    entries[#entries + 1] = target
  end
  target.name = spec.name
  target.path = spec.path
  if spec.sheetInfo ~= nil then
    target.sheetInfo = spec.sheetInfo
  end
  target.links = target.links or {}

  for _, entry in ipairs(entries) do
    if entry ~= target then
      local kept = {}
      for _, link in ipairs(entry.links or {}) do
        if link.page == spec.page and spec.layers and #spec.layers > 0 then
          local next_link = without_layers(link, spec.layers)
          if next_link then
            kept[#kept + 1] = next_link
          end
        else
          kept[#kept + 1] = link
        end
      end
      entry.links = kept
    end
  end

  local found
  for _, link in ipairs(target.links) do
    if link.page == spec.page then
      found = link
      break
    end
  end
  if not found then
    found = { page = spec.page }
    target.links[#target.links + 1] = found
  end
  if spec.layers and #spec.layers > 0 then
    found.layers = found.layers or {}
    for _, name in ipairs(spec.layers) do
      local seen = false
      for _, existing in ipairs(found.layers) do
        if existing == name then
          seen = true
        end
      end
      if not seen then
        found.layers[#found.layers + 1] = name
      end
    end
  end

  return splice_section(spec.text, spec.section, entries)
end

-- drop_link(spec) -> new text | nil, reason
--
-- The inverse of `add_link`: remove the page/layer link, and drop the entry
-- once no link remains. A page with no `spec.layers` drops its whole link.
function M.drop_link(spec)
  local model, reason = M.parse_text(spec.text)
  if not model then
    return nil, "assets/model.lua is not a Lua table: " .. tostring(reason)
  end

  local entries = model[spec.section]
  if type(entries) ~= "table" then
    return nil, "model.lua has no " .. spec.section .. " section"
  end
  local target = find_entry(entries, spec.key)
  if not target then
    return nil, "model.lua has no " .. spec.key .. " entry in " .. spec.section
  end

  local kept = {}
  for _, link in ipairs(target.links or {}) do
    if link.page ~= spec.page then
      kept[#kept + 1] = link
    elseif spec.layers and #spec.layers > 0 then
      local next_link = without_layers(link, spec.layers)
      if next_link then
        kept[#kept + 1] = next_link
      end
    end
  end

  if #kept == 0 then
    local out = {}
    for _, entry in ipairs(entries) do
      if entry ~= target then
        out[#out + 1] = entry
      end
    end
    entries = out
  else
    target.links = kept
  end

  return splice_section(spec.text, spec.section, entries)
end

-- drop_entry(spec) -> new text | nil, reason
--
-- spec = { text, section, key }
--
-- Remove a whole entry from a section (sync's `--prune` for a broken or stale
-- entry). The section itself stays, even when it empties.
function M.drop_entry(spec)
  local model, reason = M.parse_text(spec.text)
  if not model then
    return nil, "assets/model.lua is not a Lua table: " .. tostring(reason)
  end
  local entries = model[spec.section]
  if type(entries) ~= "table" then
    return nil, "model.lua has no " .. spec.section .. " section"
  end

  local kept, found = {}, false
  for _, entry in ipairs(entries) do
    if M.key(entry) == spec.key then
      found = true
    else
      kept[#kept + 1] = entry
    end
  end
  if not found then
    return nil, "model.lua has no " .. spec.key .. " entry in " .. spec.section
  end
  return splice_section(spec.text, spec.section, kept)
end

-- set_entries(spec) -> new text | nil, reason
--
-- spec = { text, section, entries }
--
-- Replace a section's entry list (sync's registry sections: `images`, `fonts`,
-- `thumbnails` are plain file lists with `links = {}`).
function M.set_entries(spec)
  local model, reason = M.parse_text(spec.text)
  if not model then
    return nil, "assets/model.lua is not a Lua table: " .. tostring(reason)
  end
  return splice_section(spec.text, spec.section, spec.entries)
end

return M
