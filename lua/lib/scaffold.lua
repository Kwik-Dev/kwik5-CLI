-- lib.scaffold — creating books, pages and class layers inside a project.
--
-- This ports Scripts/create_book.command and Scripts/create_book_class.command
-- (SPEC.md §19) into Lua, so the BSD-sed / PowerShell divergence disappears and
-- the scripts' path-quoting bugs cannot recur. Two things it deliberately does
-- differently from the scripts, both from SPEC.md:
--
--   * §21.5: `book new` creates the editor's book-level skeleton, not just the
--     handful of directories the shell script made, so a book made by the CLI
--     matches one made by the editor.
--   * §19.5: generated files are never blindly overwritten; `index.lua` is
--     merged, and `--force` is the only thing that replaces a page.
--
-- Nothing here reads or writes PSDs, images, audio or video. Assets are the
-- user's or an agent's job; the CLI only lays down the code skeleton.

local args = require("lib.args")
local binding = require("lib.binding")
local layer = require("lib.layer")
local log = require("lib.log")
local template_tree = require("lib.template_tree")

local M = {}

-- The editor's create_book.command.tmplt: the book-level skeleton.
M.BOOK_SKELETON = {
  "assets/audios/long",
  "assets/audios/short",
  "assets/audios/sync/en",
  "assets/audios/sync/jp",
  "assets/fonts",
  "assets/images",
  "assets/particles",
  "assets/sprites",
  "assets/thumbnails",
  "assets/videos",
  "assets/www",
  "commands",
  "components",
  "models",
}

-- Directories inside components/<page>/ (both scripts' per-page skeleton).
M.PAGE_COMPONENT_DIRS = {
  "audios/long",
  "audios/short",
  "audios/sync",
  "groups",
  "layers",
  "page",
  "timers",
  "variables",
  "joints",
}

-- The class-name rewrite both scripts hardcode. `{page}` expands to the page
-- name, so this is the same as --replace emitter_gemini.lua={page}.json.
M.DEFAULT_REPLACEMENTS = { { "emitter_gemini.lua", "{page}.json" } }

M.MODEL_LUA = [[local M = {
  audios = {}, sprites = {}, videos = {}
}
return M
]]

-- ---------------------------------------------------------------------------
-- paths
-- ---------------------------------------------------------------------------

function M.solar2d(root)
  return root .. "/Solar2D"
end

function M.app(root)
  return root .. "/Solar2D/App"
end

function M.book_dir(root, book)
  return M.app(root) .. "/" .. book
end

function M.main_lua(root)
  return M.solar2d(root) .. "/main.lua"
end

-- A command (an action) is a name in the scene's `commands` list plus these two
-- files (SPEC.md §19.10); the two shapes live here so the CLI derives them once.
function M.command_module_path(root, book, page, name)
  return M.book_dir(root, book) .. "/commands/" .. page .. "/" .. name .. ".lua"
end

function M.command_model_path(root, book, page, name)
  return M.book_dir(root, book) .. "/models/" .. page .. "/commands/" .. name .. ".json"
end

-- The editor's default layer template, shipped inside the plugin (§19.2.1).
function M.plugin_layer(root)
  return template_tree.resolve(root, "components/pageX/layer/bg.lua")
end

-- The create_book.command default layer, for callers who want it explicitly.
function M.script_layer(root)
  return root .. "/Scripts/background.lua"
end

-- ---------------------------------------------------------------------------
-- discovery
-- ---------------------------------------------------------------------------

function M.books(root)
  local names = {}
  local entries = kwik.fs.list(M.app(root))
  if entries then
    for _, e in ipairs(entries) do
      if kwik.fs.is_dir(M.app(root) .. "/" .. e) then
        names[#names + 1] = e
      end
    end
  end
  table.sort(names)
  return names
end

-- parse_index(text) -> {names} | nil
--
-- Accepts both quote styles and any whitespace, because projects contain both
-- the shell script's output (`'page1', 'page2',`) and the editor's (`"page1",`).
-- Returns nil when the file is not the scenes list at all, so the caller can
-- refuse rather than guess (SPEC.md §19.5).
function M.parse_index(text)
  if not text then
    return nil
  end
  local body = text:match("local%s+scenes%s*=%s*{(.-)}")
  if not body then
    return nil
  end
  local names = {}
  for name in body:gmatch("['\"]([^'\"]+)['\"]") do
    names[#names + 1] = name
  end
  return names
end

-- index_names(root, book) -> {names} | nil
function M.index_names(root, book)
  return M.parse_index(kwik.fs.read(M.book_dir(root, book) .. "/index.lua"))
end

-- pages_on_disk(root, book) -> {names}
--
-- The component directories that name a page. Used by the list form so a page
-- that exists on disk but not in index.lua is still reported.
function M.pages_on_disk(root, book)
  local dir = M.book_dir(root, book) .. "/components"
  local names = {}
  local entries = kwik.fs.list(dir)
  if entries then
    for _, e in ipairs(entries) do
      if kwik.fs.is_dir(dir .. "/" .. e) then
        names[#names + 1] = e
      end
    end
  end
  table.sort(names)
  return names
end

-- list_pages(root, book) -> { {name=, index=bool, disk=bool} }, in index order,
-- with any disk-only pages appended.
function M.list_pages(root, book)
  local out, seen = {}, {}
  for _, name in ipairs(M.index_names(root, book) or {}) do
    if not seen[name] then
      seen[name] = true
      out[#out + 1] = { name = name, index = true, disk = false }
    end
  end
  for _, name in ipairs(M.pages_on_disk(root, book)) do
    if not seen[name] then
      seen[name] = true
      out[#out + 1] = { name = name, index = false, disk = true }
    end
  end
  for _, entry in ipairs(out) do
    if entry.index and M.page_exists(root, book, entry.name) then
      entry.disk = true
    end
  end
  return out
end

function M.page_exists(root, book, page)
  return kwik.fs.is_file(M.book_dir(root, book) .. "/" .. page .. ".lua")
end

-- ---------------------------------------------------------------------------
-- resolution
-- ---------------------------------------------------------------------------

-- env_value(root, key) -> string | nil. Reads the first *active*
-- `env.<key> = "…"` in main.lua. Commented-out assignments (`-- env.book = …`,
-- which real books are full of) are skipped.
function M.env_value(root, key)
  local data = kwik.fs.read(M.main_lua(root))
  if not data then
    return nil
  end
  for line in (data .. "\n"):gmatch("([^\n]*)\n") do
    local value = line:match("^%s*env%." .. key .. "%s*=%s*\"([^\"]*)\"")
    if value and value ~= "" then
      return value
    end
  end
  return nil
end

-- set_env(root, key, value) -> changed | nil, err
--
-- Patches the first active assignment, line by line, so a commented one is
-- never touched. Idempotent: returns false without writing when the assignment
-- already holds the value, so `--select` can be re-run safely (SPEC.md Q14).
function M.set_env(root, key, value)
  local path = M.main_lua(root)
  local data = kwik.fs.read(path)
  if not data then
    return nil, "cannot read " .. path
  end

  local offset = 0
  for line in (data .. "\n"):gmatch("([^\n]*)\n") do
    local current = line:match("^%s*env%." .. key .. "%s*=%s*\"([^\"]*)\"")
    if current then
      if current == value then
        return false
      end
      local replacement = ('"' .. value .. '"'):gsub("%%", "%%%%")
      local patched_line = line:gsub('"[^"]*"', replacement, 1)
      local patched = data:sub(1, offset) .. patched_line .. data:sub(offset + #line + 1)
      local _, err = kwik.fs.write(path, patched)
      if err then
        return nil, tostring(err)
      end
      return true
    end
    offset = offset + #line + 1
  end

  return nil, string.format("%s has no active `env.%s = \"…\"` assignment", path, key)
end

-- resolve_book(root, opts) -> name, source | nil, reason
--
-- opts.flag       value of --book
-- opts.positional a book named on the command line
--
-- Order: --book, then the positional, then env.book in main.lua, then the only
-- directory under Solar2D/App/. The scripts hardcode MyBook; this does not.
function M.resolve_book(root, opts)
  opts = opts or {}

  if opts.flag and opts.flag ~= "" then
    return opts.flag, "--book"
  end
  if opts.positional and opts.positional ~= "" then
    return opts.positional, "argument"
  end

  local env = M.env_value(root, "book")
  if env then
    return env, "env.book"
  end

  local books = M.books(root)
  if #books == 1 then
    return books[1], "the only book"
  end
  if #books == 0 then
    return nil, "no books under " .. M.app(root)
  end
  return nil, "several books under " .. M.app(root) .. ": " .. table.concat(books, ", ")
end

-- resolve_layer(root, spec) -> path, label | nil, reason
--
-- An absolute path is used as-is; otherwise the spec is tried against the
-- project root, then Solar2D (the scripts' cwd). Whichever matched is returned
-- as a label, so the caller can print it and leave no ambiguity (Q15).
function M.resolve_layer(root, spec)
  if spec == nil or spec == "" then
    return nil, "no layer given"
  end
  if spec:sub(1, 1) == "/" then
    if kwik.fs.is_file(spec) then
      return spec, spec
    end
    return nil, "no such file: " .. spec
  end

  local candidates = {
    { root .. "/" .. spec, "project root" },
    { M.solar2d(root) .. "/" .. spec, "Solar2D" },
  }
  for _, c in ipairs(candidates) do
    if kwik.fs.is_file(c[1]) then
      return c[1], c[2]
    end
  end
  return nil, string.format("no such layer: %s (tried %s and %s)", spec, candidates[1][1], candidates[2][1])
end

-- valid_name(name) -> bool. Book and page names become directory names under
-- Solar2D/App/, so a separator or a `..` would escape it.
function M.valid_name(name)
  if name == nil or name == "" or name == "." or name == ".." then
    return false
  end
  return name:find("[/\\]") == nil
end

-- split_pages(value) -> {names}. Commas and whitespace both separate.
function M.split_pages(value)
  local names = {}
  if type(value) ~= "string" then
    return names
  end
  for name in value:gmatch("[^,%s]+") do
    names[#names + 1] = name
  end
  return names
end

-- collect_pages(value_list, positionals) -> {names}, duplicates dropped,
-- order preserved: positionals first, then the flag values.
function M.collect_pages(value_list, positionals)
  local out, seen = {}, {}
  local function add(name)
    if name and name ~= "" and not seen[name] then
      seen[name] = true
      out[#out + 1] = name
    end
  end
  for _, name in ipairs(positionals or {}) do
    add(name)
  end
  for _, value in ipairs(value_list or {}) do
    for _, name in ipairs(M.split_pages(value)) do
      add(name)
    end
  end
  return out
end

-- parse_layer_spec(text) -> {path=, classes={}} | nil, err
--
-- `--layer <file.lua>` is one layer; `<file.lua>@blink,button` carries its
-- classes inline, so a page's layers can be listed as repeated --layer flags
-- without relying on flag ordering. Paths do not normally contain `@`.
function M.parse_layer_spec(text)
  if text == true then
    return nil, "--layer needs a file path"
  end
  local path, classes = text:match("^(.-)@(.*)$")
  if not path then
    return { path = text, classes = {} }
  end
  return { path = path, classes = M.split_pages(classes) }
end

-- parse_assignments(list) -> {{from, to}}. Each entry is `from=to`.
function M.parse_assignments(list)
  local out = {}
  for _, item in ipairs(list or {}) do
    local from, to = item:match("^([^=]+)=(.*)$")
    if not from then
      return nil, string.format("%q is not a from=to assignment", item)
    end
    out[#out + 1] = { from, to }
  end
  return out
end

-- ---------------------------------------------------------------------------
-- rendering
-- ---------------------------------------------------------------------------

-- render_scene(layers, commands) -> Lua source for <page>.lua.
--
-- `layers` is a list of { name =, classes = {…} }. One layer renders
-- byte-for-byte what Scripts/create_book*.command emit (SPEC.md §19.5); more
-- than one is the natural superset, one `{ name = … }` entry per layer, in
-- order.
function M.render_scene(layers, commands)
  local entries = {}
  for _, layer in ipairs(layers or {}) do
    local entry = layer.name .. "={}"
    if layer.classes and #layer.classes > 0 then
      local quoted = {}
      for _, c in ipairs(layer.classes) do
        quoted[#quoted + 1] = '"' .. c .. '"'
      end
      entry = layer.name .. " = { class= { " .. table.concat(quoted, ", ") .. " } }"
    end
    entries[#entries + 1] = "{ " .. entry .. " }"
  end

  local layers_str = "{ }"
  if #entries > 0 then
    layers_str = "{ " .. table.concat(entries, ", ") .. " }"
  end

  local commands_str = "{ }"
  if commands and #commands > 0 then
    local quoted = {}
    for _, c in ipairs(commands) do
      quoted[#quoted + 1] = '"' .. c .. '"'
    end
    commands_str = "{ " .. table.concat(quoted, ", ") .. " }"
  end

  return string.format([[
local sceneName = ...
--
local scene = require('controller.scene').new(sceneName, {
    components = {
      layers = %s,
      audios = { },
      groups = { },
      timers = { },
      variables = { },
      page = { }
    },
    commands = %s,
    onInit = function(scene) print("onInit") end
})
--
return scene
]], layers_str, commands_str)
end

-- render_index(pages) -> canonical index.lua source for a missing file.
function M.render_index(pages)
  local lines = { "local scenes = {" }
  for _, p in ipairs(pages) do
    lines[#lines + 1] = '  "' .. p .. '",'
  end
  lines[#lines + 1] = "}"
  lines[#lines + 1] = "return scenes"
  return table.concat(lines, "\n") .. "\n"
end

-- merge_index(existing, pages) -> source, added | nil, reason
--
-- `existing` nil or empty means "create". An existing file keeps its header and
-- comments; the new names are appended before the closing brace, in order, with
-- duplicates skipped (SPEC.md §19.5).
function M.merge_index(existing, pages)
  local names = M.parse_index(existing)
  if existing ~= nil and existing ~= "" and names == nil then
    return nil, "unrecognised"
  end

  local present = {}
  for _, n in ipairs(names or {}) do
    present[n] = true
  end

  local added = {}
  for _, p in ipairs(pages) do
    if not present[p] then
      present[p] = true
      added[#added + 1] = p
    end
  end

  if existing == nil or existing == "" then
    return M.render_index(pages), added
  end
  if #added == 0 then
    return existing, added
  end

  local _, open_end = existing:find("local%s+scenes%s*=%s*{")
  local close = existing:find("}", open_end, true)
  if not close then
    return nil, "unrecognised"
  end

  local before = existing:sub(1, close - 1)
  if before:sub(-1) ~= "\n" then
    before = before .. "\n"
  end
  local lines = {}
  for _, p in ipairs(added) do
    lines[#lines + 1] = '  "' .. p .. '",'
  end
  return before .. table.concat(lines, "\n") .. "\n" .. existing:sub(close), added
end

-- remove_index_name(body, name) -> body' | nil
--
-- Drops one quoted name and one neighbouring comma from the scenes list's body,
-- taking the whole line with it when the name was alone on one. nil when the name
-- is not there (so the caller can leave the body alone). Comments and the file's
-- formatting survive; the quote style stays whatever was there.
local function remove_index_name(body, name)
  local lines, start = {}, 1
  while true do
    local nl = body:find("\n", start, true)
    if not nl then
      lines[#lines + 1] = body:sub(start)
      break
    end
    lines[#lines + 1] = body:sub(start, nl - 1)
    start = nl + 1
    if start > #body then
      lines[#lines + 1] = ""
      break
    end
  end

  for i, line in ipairs(lines) do
    for _, quote in ipairs({ '"', "'" }) do
      local needle = quote .. name .. quote
      local s, e = line:find(needle, 1, true)
      if s then
        local head, tail = line:sub(1, s - 1), line:sub(e + 1)
        if tail:match("^%s*,") then
          tail = tail:gsub("^%s*,", "", 1)
        elseif head:match(",%s*$") then
          head = head:gsub(",%s*$", "", 1)
        end
        local updated = head .. tail
        if updated:match("^%s*$") then
          table.remove(lines, i)
        else
          lines[i] = updated
        end
        return table.concat(lines, "\n")
      end
    end
  end
  return nil
end

-- remove_index(existing, pages) -> source, removed | nil, reason
--
-- The inverse of merge_index: the named pages leave the `local scenes = { … }`
-- list, one entry (and one comma) at a time. A page that is not named is simply
-- not in `removed`; the source is returned unchanged then. `reason` is
-- "unrecognised" for a file that is not a scenes list at all and "no index.lua"
-- for a missing one, so the caller can refuse rather than guess (SPEC.md §19.5,
-- §20.3: all-or-nothing means a page remove refuses before it deletes).
function M.remove_index(existing, pages)
  if existing == nil or existing == "" then
    return nil, "no index.lua"
  end
  local names = M.parse_index(existing)
  if names == nil then
    return nil, "unrecognised"
  end

  local _, open_end = existing:find("local%s+scenes%s*=%s*{")
  local close = existing:find("}", open_end, true)
  if not close then
    return nil, "unrecognised"
  end

  local drop = {}
  for _, p in ipairs(pages) do
    drop[p] = true
  end

  local removed = {}
  local body = existing:sub(open_end + 1, close - 1)
  for _, name in ipairs(names) do
    if drop[name] then
      local updated = remove_index_name(body, name)
      if updated then
        body = updated
        removed[#removed + 1] = name
      end
    end
  end

  return existing:sub(1, open_end) .. body .. existing:sub(close), removed
end

-- rename_index(existing, old_name, new_name) -> source, changed | nil, reason
--
-- The page's name in the `local scenes = { … }` list, changed in place: only the
-- quoted name is touched, so comments, order and the quote style survive, and
-- the file's formatting stays reviewable. `changed` is false when the name was
-- not listed (a page on disk but not in index.lua has nothing to rename).
-- "no index.lua" and "unrecognised" are the reasons `remove_index` returns, so
-- the caller can refuse rather than guess (SPEC.md §19.5, §21.4).
function M.rename_index(existing, old_name, new_name)
  if existing == nil or existing == "" then
    return nil, "no index.lua"
  end
  if M.parse_index(existing) == nil then
    return nil, "unrecognised"
  end

  local _, open_end = existing:find("local%s+scenes%s*=%s*{")
  local close = existing:find("}", open_end, true)
  if not close then
    return nil, "unrecognised"
  end

  local body = existing:sub(open_end + 1, close - 1)
  for _, quote in ipairs({ '"', "'" }) do
    local needle = quote .. old_name .. quote
    local s, e = body:find(needle, 1, true)
    if s then
      return existing:sub(1, open_end) .. body:sub(1, s - 1) .. quote .. new_name .. quote
        .. body:sub(e + 1) .. existing:sub(close), true
    end
  end
  return existing, false
end

-- substitute(text, replacements, page) -> text, hits (count)
--
-- `{page}` in a replacement expands to the page name. A plain-string replace,
-- so a filename with Lua or sed magic cannot break it.
function M.substitute(text, replacements, page)
  local out = text
  local hits = 0
  for _, pair in ipairs(replacements or {}) do
    local to = pair[2]:gsub("{page}", page)
    local pattern = pair[1]:gsub("([^%w])", "%%%1")
    local replacement = to:gsub("%%", "%%%%")
    local count = 0
    out, count = out:gsub(pattern, replacement)
    hits = hits + count
  end
  return out, hits
end

-- ---------------------------------------------------------------------------
-- writing
-- ---------------------------------------------------------------------------

function M.ensure_dirs(paths)
  local created = {}
  for _, path in ipairs(paths) do
    if not kwik.fs.is_dir(path) then
      kwik.fs.mkdir(path)
      created[#created + 1] = path
    end
  end
  return created
end

-- layer_source(root, spec) -> path, label | nil, reason
--
-- spec nil means the default layer; the editor's bg.lua is preferred and
-- Scripts/background.lua is the fallback for projects older than the plugin
-- re-upload (SPEC.md Q11).
function M.layer_source(root, spec)
  if spec then
    return M.resolve_layer(root, spec)
  end
  local bg = M.plugin_layer(root)
  if kwik.fs.is_file(bg) then
    return bg, "plugin template"
  end
  local script = M.script_layer(root)
  if kwik.fs.is_file(script) then
    return script, "Scripts/background.lua (plugin template missing)"
  end
  return nil, string.format("no default layer: neither %s nor %s exists", bg, script)
end

-- basename(path) -> file name without the .lua extension.
function M.basename(path)
  local name = path:match("([^/]+)$") or path
  return (name:gsub("%.lua$", ""))
end

function M.dirname(path)
  return path:match("^(.*)/[^/]*$") or "."
end

-- class_sources(layer_src, classes) -> { {name, src, dst} } | nil, reason
function M.class_sources(layer_src, layer_name, classes)
  local dir = M.dirname(layer_src)
  local out = {}
  for _, c in ipairs(classes) do
    local sibling = dir .. "/" .. layer_name .. "_" .. c .. ".lua"
    if not kwik.fs.is_file(sibling) then
      return nil, string.format("class %q needs %s, which does not exist", c, sibling)
    end
    out[#out + 1] = { name = c, src = sibling }
  end
  return out
end

-- resolve_layers(root, specs) -> { {name, src, label, classes, class_files} }
--
-- Every path and every class sibling is resolved, and duplicate layer names are
-- rejected, before anything is written. A spec with path = nil means the
-- default layer.
function M.resolve_layers(root, specs)
  local out, seen = {}, {}
  for _, spec in ipairs(specs) do
    local src, label
    if spec.path == nil then
      src, label = M.layer_source(root, nil)
    else
      src, label = M.resolve_layer(root, spec.path)
    end
    if not src then
      log.failure(3, label, "pass --layer <file.lua>, or --no-layer for a bare skeleton")
    end

    local name = M.basename(src)
    if seen[name] then
      log.failure(3, "layer " .. name .. " is listed twice", "each --layer must name a different file")
    end
    seen[name] = true

    local class_files = {}
    if spec.classes and #spec.classes > 0 then
      local resolved, reason = M.class_sources(src, name, spec.classes)
      if not resolved then
        log.failure(3, reason, "a class file must be a sibling of --layer, named <layer>_<class>.lua")
      end
      class_files = resolved
    end

    -- Report an explicit import the way `layer add` does: an exporter file
    -- carries its `-- $weight=…` marker and the next export rewrites it
    -- (SPEC.md §19.8.1). The default layer is generated from the plugin
    -- template, not imported.
    local source = "generated"
    if spec.path ~= nil then
      local content = kwik.fs.read(src)
      source = content and layer.is_exporter_file(content) and "exporter" or "file"
    end

    out[#out + 1] = {
      name = name,
      src = src,
      label = label,
      source = source,
      classes = spec.classes or {},
      class_files = class_files,
    }
  end
  return out
end

-- read_options(ctx) -> opts | nil, err. The flags shared by book new and
-- page add. `--src` is accepted as the scripts' spelling of `--layer`.
function M.read_options(ctx)
  local opts = {
    no_layer = args.bool(ctx, "no-layer"),
    no_replace = args.bool(ctx, "no-replace"),
    force = args.bool(ctx, "force"),
    force_index = args.bool(ctx, "force-index"),
    dry_run = args.bool(ctx, "dry-run"),
  }

  -- `--layer` is repeatable; `--src` is the scripts' spelling of the same flag.
  local specs = {}
  for _, value in ipairs(args.list(ctx, "layer")) do
    local spec, err = M.parse_layer_spec(value)
    if not spec then
      return nil, err
    end
    specs[#specs + 1] = spec
  end
  for _, value in ipairs(args.list(ctx, "src")) do
    local spec, err = M.parse_layer_spec(value)
    if not spec then
      return nil, err
    end
    specs[#specs + 1] = spec
  end

  -- A bare --class (not attached with `@`) belongs to the last --layer.
  local bare = M.collect_pages(args.list(ctx, "class"), {})
  if #bare > 0 then
    if #specs == 0 then
      return nil, "--class needs an explicit --layer, because <layer>_<class>.lua must sit next to it"
    end
    local last = specs[#specs]
    for _, c in ipairs(bare) do
      last.classes[#last.classes + 1] = c
    end
  end

  if opts.no_layer and #specs > 0 then
    return nil, "--no-layer cannot be combined with --layer"
  end

  opts.layers = specs
  opts.commands = M.collect_pages(args.list(ctx, "command"), {})

  local replacements, err = M.parse_assignments(args.list(ctx, "replace"))
  if not replacements then
    return nil, err
  end
  opts.replacements = replacements
  return opts
end

-- log_report(root, report) prints what was (or would be) done.
function M.log_report(root, report)
  local prefix = root .. "/Solar2D/"
  local function rel(path)
    if path:sub(1, #prefix) == prefix then
      return path:sub(#prefix + 1)
    end
    return path
  end

  if report.book_created then
    log.ok("created book %s", report.book)
  else
    log.ok("book %s already exists", report.book)
  end

  for _, p in ipairs(report.pages) do
    if p.action == "skipped" then
      log.note("%s: already exists (skipped; --force replaces its files)", p.page)
    else
      log.note("%s: %s", p.page, p.action)
      if p.layers and #p.layers > 0 then
        local names = {}
        for _, layer in ipairs(p.layers) do
          local suffix = ""
          if layer.classes and #layer.classes > 0 then
            suffix = "(" .. table.concat(layer.classes, ",") .. ")"
          end
          names[#names + 1] = layer.name .. suffix
        end
        log.note("  layers: %s", table.concat(names, ", "))
        for _, layer_entry in ipairs(p.layers) do
          if layer_entry.source == "exporter" then
            log.warn(
              "%s is imported from the exporter's output: the next export rewrites that file",
              layer_entry.name
            )
          end
        end
      end
      if p.commands and #p.commands > 0 then
        log.note("  commands: %s", table.concat(p.commands, ", "))
      end
      for _, file in ipairs(p.files) do
        log.note("  %s", rel(file.path))
      end
    end
  end

  local added = ""
  if report.index.added and #report.index.added > 0 then
    added = " (" .. table.concat(report.index.added, ", ") .. ")"
  end
  log.note("index.lua: %s%s", report.index.action, added)
  log.note("assets/model.lua: %s", report.model.action)
end

-- ---------------------------------------------------------------------------
-- the whole operation
-- ---------------------------------------------------------------------------

-- scaffold(root, book, pages, opts) -> report
--
-- Creates the book skeleton (when missing), the given pages, merges index.lua
-- and writes assets/model.lua when it is missing. Raises a diagnosed failure
-- (exit 3 or 1) rather than leaving a half-built book: every source and every
-- class sibling is resolved before anything is written.
--
-- opts.layer          --layer value (nil = the default layer)
-- opts.no_layer       true for --no-layer (a bare skeleton)
-- opts.classes        list of class names
-- opts.replacements   list of {from, to}
-- opts.no_replace     true to copy class files verbatim
-- opts.force          overwrite an existing page's files
-- opts.force_index    regenerate index.lua instead of merging
-- opts.dry_run        plan only, write nothing
function M.scaffold(root, book, pages, opts)
  opts = opts or {}

  local report = {
    book = book,
    dry_run = opts.dry_run or false,
    pages = {},
  }

  -- Resolve every input before writing anything (all-or-nothing). -----------
  local layers = {}

  if not opts.no_layer then
    local specs = opts.layers
    if specs == nil then
      -- legacy callers pass a single --layer / --class pair
      specs = { { path = opts.layer, classes = opts.classes or {} } }
    end
    if #specs == 0 then
      specs = { { path = nil, classes = opts.classes or {} } }
    end
    layers = M.resolve_layers(root, specs)
  end

  local commands = opts.commands or {}

  local book_dir = M.book_dir(root, book)
  local index_path = book_dir .. "/index.lua"
  local model_path = book_dir .. "/assets/model.lua"

  -- Which pages this call writes: an existing scene is reported and skipped
  -- unless --force says otherwise (the loop below).
  local function writes_page(page)
    return opts.force or not kwik.fs.is_file(book_dir .. "/" .. page .. ".lua")
  end

  -- A copied class brings its own `M.actions`; resolve them against the command
  -- names the page's scene will carry, before a directory or a file is created
  -- (lib.binding, SPEC.md §19.9). An action naming a command the page does not
  -- list is exit 3; a listed command whose module and model `kwik command add`
  -- has not written yet is a warning.
  for _, page in ipairs(pages) do
    if writes_page(page) then
      local copied = {}
      for _, layer in ipairs(layers) do
        for _, class in ipairs(layer.class_files) do
          copied[#copied + 1] = class
        end
      end
      binding.check_copied(root, book, page, commands, copied)
    end
  end

  -- Work out the index result up front, so an unrecognised file refuses before
  -- a single page directory is created.
  local existing_index = kwik.fs.read(index_path)
  local index_source, index_added
  if opts.force_index then
    index_source = M.render_index(pages)
    index_added = pages
  else
    index_source, index_added = M.merge_index(existing_index, pages)
    if not index_source then
      log.failure(
        3,
        index_path .. " is not a scenes list",
        "add the pages by hand, or pass --force-index to regenerate it "
          .. "(this drops anything it cannot parse)"
      )
    end
  end

  local replacements
  if opts.no_replace then
    replacements = {}
  elseif opts.replacements and #opts.replacements > 0 then
    replacements = opts.replacements
  else
    replacements = M.DEFAULT_REPLACEMENTS
  end

  -- Plan and write the pages. ------------------------------------------------
  local dirs = { book_dir }
  for _, sub in ipairs(M.BOOK_SKELETON) do
    dirs[#dirs + 1] = book_dir .. "/" .. sub
  end

  report.book_created = not kwik.fs.is_dir(book_dir)
  if not report.dry_run then
    M.ensure_dirs(dirs)
  end

  for _, page in ipairs(pages) do
    local page_dir = book_dir .. "/" .. page
    local scene_path = page_dir .. ".lua"
    local scene_exists = kwik.fs.is_file(scene_path)
    local entry = { page = page, dirs = {}, files = {} }

    local page_dirs = {
      book_dir .. "/assets/images/" .. page,
      book_dir .. "/commands/" .. page,
      book_dir .. "/models/" .. page,
    }
    for _, sub in ipairs(M.PAGE_COMPONENT_DIRS) do
      page_dirs[#page_dirs + 1] = book_dir .. "/components/" .. page .. "/" .. sub
    end
    entry.dirs = page_dirs

    if not writes_page(page) then
      entry.action = "skipped"
      report.pages[#report.pages + 1] = entry
    else
      entry.action = scene_exists and "overwritten" or "created"
      entry.layers = layers
      entry.commands = commands

      local files = {}
      local layers_dir = book_dir .. "/components/" .. page .. "/layers"
      for _, layer in ipairs(layers) do
        files[#files + 1] = {
          path = layers_dir .. "/" .. layer.name .. ".lua",
          src = layer.src,
          label = layer.label,
          replacements = nil,
        }
        for _, class in ipairs(layer.class_files) do
          files[#files + 1] = {
            path = layers_dir .. "/" .. layer.name .. "_" .. class.name .. ".lua",
            src = class.src,
            label = class.name .. " class",
            replacements = replacements,
          }
        end
      end
      files[#files + 1] = { path = scene_path, text = M.render_scene(layers, commands) }

      if not opts.dry_run then
        M.ensure_dirs(page_dirs)
        for _, file in ipairs(files) do
          local content
          if file.text then
            content = file.text
          else
            content = kwik.fs.read(file.src)
            if content == nil then
              log.failure(3, "cannot read " .. file.src)
            end
            if file.replacements and #file.replacements > 0 then
              content = M.substitute(content, file.replacements, page)
            end
          end
          kwik.fs.write(file.path, content)
        end
      end

      entry.files = files
      report.pages[#report.pages + 1] = entry
    end
  end

  -- index.lua ---------------------------------------------------------------
  local index_action
  if existing_index == nil or existing_index == "" then
    index_action = "create"
  elseif index_source == existing_index then
    index_action = "unchanged"
  elseif opts.force_index then
    index_action = "regenerated"
  else
    index_action = "merged"
  end
  report.index = { path = index_path, action = index_action, added = index_added }
  if index_action ~= "unchanged" and not report.dry_run then
    kwik.fs.write(index_path, index_source)
  end

  -- assets/model.lua --------------------------------------------------------
  if kwik.fs.is_file(model_path) then
    report.model = { path = model_path, action = "exists" }
  else
    report.model = { path = model_path, action = "create" }
    if not report.dry_run then
      kwik.fs.write(model_path, M.MODEL_LUA)
    end
  end

  return report
end

return M
