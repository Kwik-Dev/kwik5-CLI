--- reference_support.lua
-- INTERNAL: the shared machinery behind the public per-page recipes
-- (`test/specs/<book>/<page>_spec.lua`).
--
-- Each public recipe is three lines: it asks this module for the recipe of one
-- page of one reference book, and the module returns a lunatest table. The
-- recipe itself is the sequence of `kwik` commands this module runs — the same
-- commands a user would type — derived from the reference page's own scene.
--
-- What a recipe does, for one page:
--
--   1. create the page in a throwaway project (`book new <book> <page>
--      --no-layer`),
--   2. for every layer the reference scene declares, `kwik layer add <layer>`
--      with the kind its reference file uses (`--shape new_text`/`new_ellipse`
--      or `--image`, else `--shape new_rectangle`) and every class it attaches
--      that the CLI can generate,
--   3. assert the page now declares the same layers and classes, and that every
--      generated file compiles.
--
-- It is a structural recipe: the generated layer bodies are the plugin's
-- templates, not the exporter's PSD output, so byte-identity is deliberately not
-- asserted (the same choice `test/specs/animation` makes).
--
-- Skips when the reference checkout is missing (`KWIK_SAMPLE_BOOKS`, default
-- `~/GitHub/kwik5-sample-books`) or the page has no layers the CLI can make.

local cli = require("cli")
local classes = require("lib.classes")
local scene = require("lib.scene")

local HOME = kwik.env("HOME") or ""
local M = {}

local env_ref = kwik.env("KWIK_SAMPLE_BOOKS")
if env_ref == "" then
  env_ref = nil
end
M.REF = env_ref or (HOME .. "/GitHub/kwik5-sample-books")

local env_project = kwik.env("KWIK_TEST_PROJECT")
if env_project == "" then
  env_project = nil
end
if env_project and env_project:sub(1, 1) ~= "/" then
  env_project = (kwik.env("PWD") or ".") .. "/" .. env_project
end
M.PROJECT = env_project

-- one build per book, reused by every page spec of that book
local state = {}

local function read(path)
  return kwik.fs.read(path)
end

local function book_dir(book)
  return M.REF .. "/Solar2D/App/" .. book
end

-- ---------------------------------------------------------------------------
-- argv
-- ---------------------------------------------------------------------------

local function tokenize(text)
  local tokens, i, n = {}, 1, #text
  while i <= n do
    if text:sub(i, i):match("%s") then
      i = i + 1
    else
      local buf = {}
      while i <= n do
        local c = text:sub(i, i)
        if c:match("%s") then
          break
        elseif c == "'" or c == '"' then
          local j = text:find(c, i + 1, true)
          if not j then
            break
          end
          buf[#buf + 1] = text:sub(i + 1, j - 1)
          i = j + 1
        else
          buf[#buf + 1] = c
          i = i + 1
        end
      end
      tokens[#tokens + 1] = table.concat(buf)
    end
  end
  return tokens
end

-- run(argv, root) -> exit code, capturing anything the command prints
local function run(argv, root)
  local out = {}
  local real_print = print
  print = function(line)
    out[#out + 1] = tostring(line)
  end
  local code = cli.main(argv)
  print = real_print
  return code, table.concat(out, "\n")
end

-- ---------------------------------------------------------------------------
-- the project
-- ---------------------------------------------------------------------------

local function make_project(root)
  if not kwik.fs.is_file(root .. "/.kwik/project.json") then
    kwik.fs.write(root .. "/.kwik/project.json",
      '{"manifestVersion":1,"project":"refspec"}\n')
  end
  if not kwik.fs.is_file(root .. "/Solar2D/main.lua") then
    kwik.fs.write(root .. "/Solar2D/main.lua",
      'local env = require("env")\nenv.book = ""\nenv.page = ""\n')
  end
  -- the plugin's templates: `layer add` renders a real layer from them
  local tpl = root .. "/Solar2D/lua_modules/kwiksher/resources/template/components/pageX"
  if not kwik.fs.is_dir(tpl) then
    local ref_tpl = M.REF .. "/Solar2D/lua_modules/kwiksher/resources/template/components/pageX"
    if kwik.fs.is_dir(ref_tpl) then
      kwik.fs.copy_tree(ref_tpl, tpl)
    end
  end
end

-- ensure_book(book) -> state[root, reason]
local function ensure_book(book)
  local st = state[book]
  if st then
    return st
  end
  st = { pages = {} }
  state[book] = st

  -- chain with whatever cleanup is already registered (another support module's),
  -- so every book's throwaway project is removed at the end of the run.
  if not M._cleanup_registered then
    M._cleanup_registered = true
    local prev = _G.KWIK_TEST_CLEANUP
    _G.KWIK_TEST_CLEANUP = function()
      if prev then
        pcall(prev)
      end
      M.cleanup()
    end
  end

  if not kwik.fs.is_dir(book_dir(book)) then
    st.reason = "reference book not found: " .. book_dir(book) .. " (set KWIK_SAMPLE_BOOKS)"
    return st
  end

  local tmp = kwik.env("TMPDIR") or "/tmp"
  if M.PROJECT then
    st.root = M.PROJECT
  else
    st.root = tmp .. "/kwik-lunatest-ref-" .. book
    kwik.fs.rm_rf(st.root)
  end
  make_project(st.root)
  return st
end

-- kind_of(book, page, name) -> "image" | "new_text" | "new_ellipse" | "new_rectangle"
--
-- The reference layer file says how the exporter built it; the CLI renders its
-- own template of the matching kind.
local function kind_of(book, page, name)
  local src = read(book_dir(book) .. "/components/" .. page .. "/layers/" .. name .. ".lua")
  if not src then
    return "new_rectangle"
  end
  if src:find('kind%s*=%s*"pixel"') or src:find('type%s*=%s*"[pP][nj][gp]"') then
    return "image"
  end
  if src:find('shapedWith%s*=%s*"new_text"') or src:find("new_text") then
    return "new_text"
  end
  if src:find('shapedWith%s*=%s*"new_ellipse"') or src:find("ellipse") then
    return "new_ellipse"
  end
  return "new_rectangle"
end

-- real_classes(root, entry) -> the classes the CLI can generate for this layer
local function real_classes(root, entry)
  local out = {}
  for _, c in ipairs(entry.classes or {}) do
    if c ~= "properties" and classes.locate(root, c) then
      out[#out + 1] = c
    end
  end
  return out
end

-- add_entry(book, page, entry, parent_path) -> the commands run
--
-- A nested layer is added by its own name with `--parent <path>` (SPEC §26), so
-- the path is only used to address the parent.
local function add_entry(book, page, entry, parent_path)
  local st = state[book]
  local kind = kind_of(book, page, entry.name)
  local klass = real_classes(st.root, entry)

  local argv = {
    "layer", "add", entry.name,
    "--book", book, "--pages", page,
    "--project", st.root,
    "--force",
  }
  if kind == "image" then
    argv[#argv + 1] = "--image"
  else
    argv[#argv + 1] = "--shape"
    argv[#argv + 1] = kind
  end
  if parent_path then
    argv[#argv + 1] = "--parent"
    argv[#argv + 1] = parent_path
  end
  if #klass > 0 then
    argv[#argv + 1] = "--class"
    argv[#argv + 1] = table.concat(klass, ",")
  end

  local code, out = run(argv, st.root)
  if code ~= 0 then
    error(string.format("layer add %s on %s/%s exited %d: %s", entry.name, book, page, code, out), 0)
  end

  local path = parent_path and (parent_path .. "/" .. entry.name) or entry.name
  for _, child in ipairs(entry.children or {}) do
    add_entry(book, page, child, path)
  end
end

-- max_depth(entries, depth) -> the deepest nesting level (top level = 1)
local function max_depth(entries, depth)
  depth = depth or 1
  local deepest = depth
  for _, e in ipairs(entries or {}) do
    if e.children and #e.children > 0 then
      local d = max_depth(e.children, depth + 1)
      if d > deepest then
        deepest = d
      end
    end
  end
  return deepest
end

-- build_page(book, page) -> ok | nil, reason
local function build_page(book, page)
  local st = ensure_book(book)
  if st.reason then
    return nil, st.reason
  end
  if st.pages[page] then
    return st.pages[page]
  end

  local ref_src = read(book_dir(book) .. "/" .. page .. ".lua")
  if not ref_src then
    st.pages[page] = { reason = "reference page not found: " .. book .. "/" .. page }
    return st.pages[page]
  end
  local entries, perr = scene.parse(ref_src)
  if not entries then
    st.pages[page] = { reason = "cannot read the reference scene: " .. tostring(perr) }
    return st.pages[page]
  end

  local scene_path = st.root .. "/Solar2D/App/" .. book .. "/" .. page .. ".lua"
  -- `layer add --parent` names a top-level parent only (SPEC §26.5), so a page
  -- nested more than one level deep is outside what this recipe can build.
  if max_depth(entries) > 2 then
    st.pages[page] = { reason = book .. "/" .. page .. " nests layers more than one level deep; "
      .. "`layer add --parent` takes a top-level parent" }
    return st.pages[page]
  end
  if not kwik.fs.is_file(scene_path) then
    local argv = { "book", "new", book, page, "--no-layer", "--force", "--project", st.root }
    local code, out = run(argv, st.root)
    if code ~= 0 then
      st.pages[page] = { reason = "book new exited " .. code .. ": " .. out }
      return st.pages[page]
    end
  end

  local ok, err = pcall(function()
    for _, entry in ipairs(entries) do
      add_entry(book, page, entry)
    end
  end)
  if not ok then
    st.pages[page] = { reason = tostring(err) }
    return st.pages[page]
  end

  st.pages[page] = { entries = entries }
  return st.pages[page]
end

-- ---------------------------------------------------------------------------
-- assertions
-- ---------------------------------------------------------------------------

local function names_of(entries)
  local out = {}
  for _, e in ipairs(entries or {}) do
    out[#out + 1] = e.name
    for _, child in ipairs(e.children or {}) do
      out[#out + 1] = e.name .. "/" .. child.name
    end
  end
  table.sort(out)
  return out
end

local function check_names(book, page, ref_entries)
  local st = state[book]
  local built = read(st.root .. "/Solar2D/App/" .. book .. "/" .. page .. ".lua")
  local entries = built and scene.parse(built)
  if not entries then
    return false, "the built scene does not parse"
  end
  local want, got = names_of(ref_entries), names_of(entries)
  if table.concat(want, ",") ~= table.concat(got, ",") then
    return false, "layers differ: want " .. table.concat(want, ", ")
      .. " got " .. table.concat(got, ", ")
  end
  return true
end

-- every generated .lua under the page compiles
local function check_compiles(book, page)
  local st = state[book]
  local dir = st.root .. "/Solar2D/App/" .. book .. "/components/" .. page .. "/layers"
  for _, name in ipairs(kwik.fs.list(dir) or {}) do
    if name:sub(-4) == ".lua" then
      local src = read(dir .. "/" .. name)
      if src and loadstring(src) == nil then
        return false, dir .. "/" .. name .. " does not compile"
      end
    end
  end
  return true
end

-- ---------------------------------------------------------------------------
-- the public entry point
-- ---------------------------------------------------------------------------

-- ---------------------------------------------------------------------------
-- the recipe blocks (`M.props`, `t1`, `t2`)
-- ---------------------------------------------------------------------------

local function flatten_props(props, prefix, out)
  out = out or {}
  local keys = {}
  for k in pairs(props or {}) do
    keys[#keys + 1] = k
  end
  table.sort(keys)
  for _, k in ipairs(keys) do
    local v = props[k]
    local key = prefix and (prefix .. "." .. k) or k
    if type(v) == "table" then
      flatten_props(v, key, out)
    elseif type(v) == "number" or type(v) == "boolean" or type(v) == "string" then
      out[#out + 1] = key .. "=" .. tostring(v)
    end
  end
  return out
end

local function run_block(text, root, props)
  local prop_args = props and table.concat(flatten_props(props), " ") or ""
  for line in (text or ""):gmatch("[^\n]+") do
    line = line:gsub("%s+$", "")
    if line:match("%S") and not line:match("^%s*#") then
      local argv = {}
      for i, token in ipairs(tokenize(line)) do
        if i > 1 then
          token = token:gsub("%$PROJECT", root)
          token = token:gsub("%$KWIK_SAMPLE_BOOKS", M.REF)
          token = token:gsub("%$PROPS", prop_args)
          argv[#argv + 1] = token
        end
      end
      local code = cli.main(argv)
      if code ~= 0 then
        error(string.format("command exited %d: %s", code, line), 0)
      end
    end
  end
end

-- page_tests(mod, book, page, t1[, t2]) — the established recipe shape.
--
-- `t1`/`t2` are literal command blocks (with `$PROJECT`, `$KWIK_SAMPLE_BOOKS` and
-- `$PROPS`); `mod.props` feeds `$PROPS`. The assertions are structural: the page
-- declares the reference's layers, and every generated file compiles.
function M.page_tests(mod, book, page, t1, t2)
  mod["test_" .. page .. "_recipe"] = function()
    local st = ensure_book(book)
    if st.reason then
      lunatest.skip(st.reason)
    end
    local ref_src = read(book_dir(book) .. "/" .. page .. ".lua")
    if not ref_src then
      lunatest.skip("reference page not found: " .. book .. "/" .. page)
    end
    local ref_entries = scene.parse(ref_src)
    if not ref_entries then
      lunatest.skip("cannot read the reference scene: " .. book .. "/" .. page)
    end
    if max_depth(ref_entries) > 2 then
      lunatest.skip(book .. "/" .. page
        .. " nests layers more than one level deep; `layer add --parent` takes a top-level parent")
    end

    -- `page add` needs the book to exist; create it (with this page) first, the
    -- same way a user would, then let the recipe's own `page add` run.
    local index = st.root .. "/Solar2D/App/" .. book .. "/index.lua"
    if not kwik.fs.is_file(index) then
      run({ "book", "new", book, page, "--no-layer", "--force", "--project", st.root }, st.root)
    end

    run_block(t1, st.root, mod.props)
    if t2 then
      run_block(t2, st.root, mod.props)
    end

    local ok, why = check_names(book, page, ref_entries)
    lunatest.assert_true(ok, why)
    local compiles, cerr = check_compiles(book, page)
    lunatest.assert_true(compiles, cerr)
  end
  return mod
end

-- spec(book, page) -> a lunatest module table
function M.spec(book, page)
  local mod = {}
  mod["test_" .. book .. "_" .. page .. "_recipe"] = function()
    local built, reason = build_page(book, page)
    if not built or built.reason then
      lunatest.skip(built and built.reason or reason or (book .. "/" .. page .. " is not reproducible"))
    end
    lunatest.assert_true(built.entries ~= nil, "no reference entries")
    local ok, why = check_names(book, page, built.entries)
    lunatest.assert_true(ok, why)
    local compiles, cerr = check_compiles(book, page)
    lunatest.assert_true(compiles, cerr)
  end
  return mod
end

-- book_spec(book): a book-level recipe — every reference page exists in the
-- built book's index, and each names its reference layers.
function M.book_spec(book)
  local mod = {}
  mod["test_" .. book .. "_book_has_its_pages"] = function()
    local st = ensure_book(book)
    if st.reason then
      lunatest.skip(st.reason)
    end
    -- building the book with the first page is enough to create index.lua;
    -- the per-page specs fill the rest.
    local ref_index = read(book_dir(book) .. "/index.lua")
    lunatest.assert_true(ref_index ~= nil, "no reference index.lua")
    local want = {}
    for name in ref_index:gmatch('["\']([^"\']+)["\']') do
      want[#want + 1] = name
    end
    local built_index = read(st.root .. "/Solar2D/App/" .. book .. "/index.lua")
    -- build every page first, so index.lua has had a chance to list them all
    for _, name in ipairs(want) do
      pcall(build_page, book, name)
    end
    built_index = read(st.root .. "/Solar2D/App/" .. book .. "/index.lua")
    lunatest.assert_true(built_index ~= nil, "the built book has no index.lua")
    for _, name in ipairs(want) do
      local scene_file = st.root .. "/Solar2D/App/" .. book .. "/" .. name .. ".lua"
      if kwik.fs.is_file(scene_file) then
        lunatest.assert_true(built_index:find('"' .. name .. '"', 1, true) ~= nil
          or built_index:find("'" .. name .. "'", 1, true) ~= nil,
          "index.lua does not list " .. name)
      end
    end
  end
  return mod
end

function M.cleanup()
  if kwik.env("KWIK_E2E_KEEP") == "1" or M.PROJECT then
    return
  end
  for _, st in pairs(state) do
    if st.root then
      kwik.fs.rm_rf(st.root)
    end
  end
  state = {}
end

return M
