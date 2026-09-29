--- layer_support.lua
-- INTERNAL: the build/assert machinery behind the public recipes in this
-- directory. The `<page>_spec.lua` files are the copyable part; this module is
-- not a recipe.
--
-- Reference: kwik5-sample-books' `layer` book (`App/layer`), a small CRUD demo.
-- Its pages (`properties`, `addCode`, `lang`) each hold `bg`, `rect_0` and
-- `ellipse_0`. A recipe creates those from scratch (`layer add`), updates one
-- (`layer set $PROPS`, the durable `_properties.lua` override) and removes a
-- scratch layer (`layer remove`), then the suite checks the result against the
-- reference's layer structure.
--
-- `$PROJECT` expands to the recipe's temporary project and `$KWIK_SAMPLE_BOOKS`
-- to the reference checkout; `$PROPS` expands from `M.props` as `key=value`
-- arguments. So the blocks are copyable shell commands too.

local cli = require("cli")
local scene = require("lib.scene")

local HOME = kwik.env("HOME") or ""
local M = {}

local env_ref = kwik.env("KWIK_SAMPLE_BOOKS")
if env_ref == "" then
  env_ref = nil
end
M.REF = env_ref or (HOME .. "/GitHub/kwik5-sample-books")
M.LAYER = M.REF .. "/Solar2D/App/layer"

-- KWIK_TEST_PROJECT names a real project to build into and keep, instead of
-- the throwaway directory under TMPDIR.
local env_project = kwik.env("KWIK_TEST_PROJECT")
if env_project == "" then
  env_project = nil
end
if env_project and env_project:sub(1, 1) ~= "/" then
  env_project = (kwik.env("PWD") or ".") .. "/" .. env_project
end
M.PROJECT = env_project

M.BOOK = "layer"
M.reason = nil
M.ready = false
M.root = nil
M.ref_root = nil

local state = { ref = nil }

-- ---------------------------------------------------------------------------
-- raw command blocks
-- ---------------------------------------------------------------------------

local function split_commands(text)
  local joined = {}
  local pending = nil
  for line in (text or ""):gmatch("[^\n]+") do
    line = line:gsub("%s+$", "")
    if line:match("^%s*#") then
      -- comment
    else
      local continued = line:match("^(.-)\\$")
      if continued then
        pending = (pending and (pending .. " ") or "") .. continued
      else
        if pending then
          line = pending .. " " .. line
          pending = nil
        end
        if line:match("%S") then
          joined[#joined + 1] = line
        end
      end
    end
  end
  if pending then
    joined[#joined + 1] = pending
  end
  return joined
end

local function tokenize(text)
  local tokens = {}
  local i, n = 1, #text
  while i <= n do
    if text:sub(i, i):match("%s") then
      i = i + 1
    else
      local buf = {}
      while i <= n do
        local c = text:sub(i, i)
        if c:match("%s") then
          break
        elseif c == "'" then
          local j = text:find("'", i + 1, true)
          if not j then
            break
          end
          buf[#buf + 1] = text:sub(i + 1, j - 1)
          i = j + 1
        elseif c == '"' then
          local j, out = i + 1, {}
          while j <= n do
            local d = text:sub(j, j)
            if d == '"' then
              break
            elseif d == "\\" then
              out[#out + 1] = text:sub(j + 1, j + 1)
              j = j + 2
            else
              out[#out + 1] = d
              j = j + 1
            end
          end
          buf[#buf + 1] = table.concat(out)
          i = j + 1
        elseif c == "\\" then
          buf[#buf + 1] = text:sub(i + 1, i + 1)
          i = i + 2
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

local function expand(token, root)
  local out = token:gsub("%$PROJECT", function()
    return root
  end)
  out = out:gsub("%$KWIK_SAMPLE_BOOKS", function()
    return M.REF
  end)
  return out
end

-- `$PROPS` is expanded from the spec's `M.props`, a `key=value` map
local function prop_value(value)
  local ty = type(value)
  if ty == "number" then
    return tostring(value)
  end
  if ty == "boolean" then
    return value and "true" or "false"
  end
  if value == nil then
    return "nil"
  end
  local s = tostring(value)
  if s:match("^[%w_%.%-/]+$") then
    return s
  end
  return '"' .. s:gsub('"', '\\"') .. '"'
end

local function flatten_props(props, prefix, out)
  out = out or {}
  local keys = {}
  for k in pairs(props or {}) do
    keys[#keys + 1] = k
  end
  table.sort(keys)
  for _, k in ipairs(keys) do
    local value = props[k]
    local key = prefix and (prefix .. "." .. k) or k
    if type(value) == "table" then
      flatten_props(value, key, out)
    else
      out[#out + 1] = key .. "=" .. prop_value(value)
    end
  end
  return out
end

local function expand_props(commands, props)
  if not props then
    return commands
  end
  local text = table.concat(flatten_props(props), " ")
  local out = {}
  for _, command in ipairs(commands) do
    out[#out + 1] = command:gsub("%$PROPS", function()
      return text
    end)
  end
  return out
end

local function run_command(text, root)
  local tokens = tokenize(text)
  if tokens[1] ~= "kwik" then
    error("a recipe command must start with `kwik`: " .. text, 0)
  end
  local argv = {}
  for i = 2, #tokens do
    argv[#argv + 1] = expand(tokens[i], root)
  end
  local code = cli.main(argv)
  if code ~= 0 then
    error(string.format("command exited %d: %s", code, text), 0)
  end
end

-- names_from_block(commands) -> the `layer add <name>` names, in order
local function names_from_block(commands)
  local out = {}
  for _, line in ipairs(commands) do
    local name = line:match("layer add%s+([%w_]+)")
    if name then
      out[#out + 1] = name
    end
  end
  return out
end

-- set_from_block(commands) -> { name, pairs = { {key, raw}, … } } | nil
local function set_from_block(commands)
  for _, line in ipairs(commands) do
    local name = line:match("layer set%s+([%w_]+)")
    if name then
      local pairs_list = {}
      for _, token in ipairs(tokenize(line)) do
        local k, v = token:match("^([%w_%.]+)=(.*)$")
        if k then
          pairs_list[#pairs_list + 1] = { key = k, raw = v }
        end
      end
      return { name = name, pairs = pairs_list }
    end
  end
  return nil
end

-- remove_from_block(commands) -> the `layer remove <name>` name | nil
local function remove_from_block(commands)
  for _, line in ipairs(commands) do
    local name = line:match("layer remove%s+([%w_]+)")
    if name then
      return name
    end
  end
  return nil
end

-- ---------------------------------------------------------------------------
-- paths
-- ---------------------------------------------------------------------------

local function read(path)
  return kwik.fs.read(path)
end

function M.root_dir()
  return M.root
end

function M.book_dir()
  return M.root .. "/Solar2D/App/" .. M.BOOK
end

function M.layers_dir(page)
  return M.book_dir() .. "/components/" .. page .. "/layers"
end

function M.layer_path(page, name)
  return M.layers_dir(page) .. "/" .. name .. ".lua"
end

function M.properties_path(page, name)
  return M.layers_dir(page) .. "/" .. name .. "_properties.lua"
end

function M.reference_scene(page)
  return M.LAYER .. "/" .. page .. ".lua"
end

function M.pages()
  return state.ref and state.ref.pages or {}
end

function M.reference_layers(page)
  return state.ref and state.ref.layers[page] or {}
end

-- ---------------------------------------------------------------------------
-- reference parsing
-- ---------------------------------------------------------------------------

local function parse_index(text)
  local names = {}
  for name in (text or ""):gmatch("['\"]([^'\"]+)['\"]") do
    names[#names + 1] = name
  end
  return names
end

local function load_reference()
  if not kwik.fs.is_dir(M.LAYER) then
    return nil, "reference not found: " .. M.LAYER .. " (set KWIK_SAMPLE_BOOKS)"
  end
  local pages = parse_index(read(M.LAYER .. "/index.lua"))
  if #pages == 0 then
    return nil, "no pages in " .. M.LAYER .. "/index.lua"
  end
  local ref = { pages = pages, layers = {} }
  for _, page in ipairs(pages) do
    local src = read(M.reference_scene(page))
    if not src then
      return nil, "missing scene: " .. page .. ".lua"
    end
    local layers = {}
    for _, entry in ipairs(scene.parse(src) or {}) do
      layers[#layers + 1] = { name = entry.name, classes = entry.classes }
    end
    ref.layers[page] = layers
  end
  return ref
end

-- ---------------------------------------------------------------------------
-- the project
-- ---------------------------------------------------------------------------

local function make_project(root)
  if not kwik.fs.is_file(root .. "/.kwik/project.json") then
    kwik.fs.write(root .. "/.kwik/project.json",
      '{"manifestVersion":1,"project":"layer"}\n')
  end
  if not kwik.fs.is_file(root .. "/Solar2D/main.lua") then
    kwik.fs.write(root .. "/Solar2D/main.lua", table.concat({
      'local env = require("env")',
      '--env.book = "commented-out"',
      'env.book   = ""',
      'env.page = ""',
      '',
    }, "\n"))
  end

  -- the plugin's shape templates: `layer add` renders a real layer. An existing
  -- project already has them.
  local tpl = root .. "/Solar2D/lua_modules/kwiksher/resources/template/components/pageX"
  if not kwik.fs.is_dir(tpl) then
    kwik.fs.copy_tree(
      M.REF .. "/Solar2D/lua_modules/kwiksher/resources/template/components/pageX", tpl)
  end

  local argv = { "book", "new", M.BOOK }
  for _, page in ipairs(state.ref.pages) do
    argv[#argv + 1] = page
  end
  argv[#argv + 1] = "--no-layer"
  argv[#argv + 1] = "--select"
  argv[#argv + 1] = "--project"
  argv[#argv + 1] = root
  local code = cli.main(argv)
  if code ~= 0 then
    error("book new exited " .. tostring(code), 0)
  end
end

-- a minimal project that holds only the reference scenes, so `kwik layer list`
-- can read the reference page with the CLI's own parser
local function make_reference_project(root)
  kwik.fs.write(root .. "/.kwik/project.json",
    '{"manifestVersion":1,"project":"layer"}\n')
  local book = root .. "/Solar2D/App/" .. M.BOOK
  for _, page in ipairs(state.ref.pages) do
    kwik.fs.write(book .. "/" .. page .. ".lua", read(M.reference_scene(page)))
  end
end

local recipes = {}
local mods = {}
local removals = {}

local function build()
  local root = M.root
  make_project(root)
  make_reference_project(M.ref_root)

  for _, page in ipairs(state.ref.pages) do
    for _, command in ipairs(recipes[page] or {}) do
      run_command(command, root)
    end
  end
end

function M.prepare()
  if M.ready or M.reason then
    return
  end
  local ref, err = load_reference()
  if not ref then
    M.reason = err
    return
  end
  state.ref = ref

  local tmp = kwik.env("TMPDIR") or "/tmp"
  M.ref_root = tmp .. "/kwik-lunatest-layer-ref"
  if M.PROJECT then
    M.root = M.PROJECT
  else
    M.root = tmp .. "/kwik-lunatest-layer"
    kwik.fs.rm_rf(M.root)
  end
  kwik.fs.rm_rf(M.ref_root)

  local ok, build_err = pcall(build)
  if not ok then
    if not M.PROJECT then
      kwik.fs.rm_rf(M.root)
    end
    kwik.fs.rm_rf(M.ref_root)
    M.root, M.ref_root = nil, nil
    error("could not reproduce the layer pages: " .. tostring(build_err), 0)
  end

  M.ready = true
  _G.KWIK_TEST_CLEANUP = M.cleanup
end

function M.cleanup()
  if kwik.env("KWIK_E2E_KEEP") ~= "1" then
    if M.root and not M.PROJECT then
      kwik.fs.rm_rf(M.root)
    end
    if M.ref_root then
      kwik.fs.rm_rf(M.ref_root)
    end
  end
  M.root, M.ref_root = nil, nil
end

function M.need()
  if not M.ready then
    lunatest.skip(M.reason or "the layer reference is not available")
  end
end

-- ---------------------------------------------------------------------------
-- the CLI's own reader
-- ---------------------------------------------------------------------------

local function json_run(argv)
  local out = {}
  local real_print = print
  print = function(line)
    out[#out + 1] = line
  end
  local code = cli.main(argv)
  print = real_print
  if code ~= 0 then
    return nil
  end
  return kwik.json_decode(table.concat(out, "\n"))
end

-- "name:class,class;…" from `kwik layer list`, for the reference comparison
local function layers_key(root, page)
  local payload = json_run({
    "layer", "list", "--book", M.BOOK, "--pages", page,
    "--project", root, "--json",
  })
  if not payload then
    return nil
  end
  for _, p in ipairs(payload.pages or {}) do
    if p.page == page then
      local parts = {}
      for _, l in ipairs(p.layers or {}) do
        parts[#parts + 1] = l.name .. ":" .. table.concat(l.classes or {}, ",")
      end
      return table.concat(parts, ";")
    end
  end
  return nil
end

function M.reference_layers_key(page)
  return layers_key(M.ref_root, page)
end

function M.built_layers_key(page)
  return layers_key(M.root, page)
end

function M.built_layer_names(page)
  local payload = json_run({
    "layer", "list", "--book", M.BOOK, "--pages", page,
    "--project", M.root, "--json",
  })
  local out = {}
  if payload then
    for _, p in ipairs(payload.pages or {}) do
      if p.page == page then
        for _, l in ipairs(p.layers or {}) do
          out[#out + 1] = l.name
        end
      end
    end
  end
  return out
end

-- ---------------------------------------------------------------------------
-- test factories
-- ---------------------------------------------------------------------------

local function only_skip(suite)
  suite.test_reference_project_is_available = function()
    lunatest.skip("reference not found: " .. M.LAYER .. " (set KWIK_SAMPLE_BOOKS)")
  end
end

local function run(argv)
  return cli.main(argv)
end

local function set_source(raw)
  if raw:match('^".*"$') then
    return raw
  end
  if raw == "true" or raw == "false" or raw == "nil" or tonumber(raw) then
    return raw
  end
  return '"' .. raw .. '"'
end

local function pattern_escape(s)
  return (s:gsub("([^%w_])", "%%%1"))
end

local function has_property(src, key, source)
  return src ~= nil
    and src:find(pattern_escape(key) .. "%s*=%s*" .. pattern_escape(source)) ~= nil
end

-- page_tests(suite, page, commands, modifications, removal) defines a page's
-- assertions. `commands` creates the page (add), `modifications` updates it
-- (set `$PROPS`), `removal` adds a scratch layer and removes it (delete).
function M.page_tests(suite, page, commands, modifications, removal)
  if not kwik.fs.is_dir(M.LAYER) then
    only_skip(suite)
    return
  end
  local props = suite.props
  recipes[page] = expand_props(split_commands(commands), props)
  mods[page] = expand_props(split_commands(modifications), props)
  removals[page] = split_commands(removal)
  suite.suite_setup = M.prepare

  local function guard()
    M.need()
    if #M.reference_layers(page) == 0 then
      lunatest.skip("page " .. page .. " has no reference layers")
    end
  end

  -- create: the raw `t1` block, printed so it can be copied, and checked to name
  -- exactly the reference scene's layers
  suite.test_reproducing_commands = function()
    guard()
    print("")
    for _, line in ipairs(recipes[page]) do
      print(line)
    end
    local expected = {}
    for _, l in ipairs(M.reference_layers(page)) do
      expected[#expected + 1] = l.name
    end
    lunatest.assert_equal(
      table.concat(expected, ","),
      table.concat(names_from_block(recipes[page]), ","))
  end

  -- create: the page's layer structure is the reference's, in order
  suite.test_page_is_the_reference_layers = function()
    guard()
    lunatest.assert_equal(M.reference_layers_key(page), M.built_layers_key(page))
  end

  -- create: every layer file was generated and compiles
  suite.test_layer_files_compile = function()
    guard()
    for _, l in ipairs(M.reference_layers(page)) do
      local path = M.layer_path(page, l.name)
      lunatest.assert_true(kwik.fs.is_file(path), l.name .. ".lua was not created")
      lunatest.assert_true(loadfile(path) ~= nil, l.name .. ".lua does not compile")
    end
  end

  -- update: `t2`'s `layer set` writes the durable `_properties.lua` override
  suite.test_update_landed = function()
    guard()
    local edit = set_from_block(mods[page])
    lunatest.assert_true(edit ~= nil, "t2 must run `kwik layer set`")
    print("")
    for _, line in ipairs(mods[page]) do
      print(line)
    end
    for _, command in ipairs(mods[page]) do
      run_command(command, M.root)
    end
    local src = read(M.properties_path(page, edit.name))
    lunatest.assert_true(src ~= nil, edit.name .. "_properties.lua was not written")
    for _, pair in ipairs(edit.pairs) do
      lunatest.assert_true(has_property(src, pair.key, set_source(pair.raw)),
        edit.name .. "_properties.lua does not have " .. pair.key)
    end
  end

  -- delete: `t3` adds a scratch layer and removes it again
  suite.test_a_layer_can_be_removed = function()
    guard()
    local name = remove_from_block(removals[page])
    lunatest.assert_true(name ~= nil, "t3 must run `kwik layer remove`")
    print("")
    for _, line in ipairs(removals[page]) do
      print(line)
    end
    for _, command in ipairs(removals[page]) do
      run_command(command, M.root)
    end
    lunatest.assert_false(kwik.fs.exists(M.layer_path(page, name)),
      name .. ".lua was not deleted")
    lunatest.assert_false(kwik.fs.exists(M.properties_path(page, name)),
      name .. "_properties.lua was not deleted")
    for _, existing in ipairs(M.built_layer_names(page)) do
      lunatest.assert_true(existing ~= name, name .. " is still in the scene")
    end
  end
end

-- book_tests(suite) defines the book-level assertions.
function M.book_tests(suite)
  if not kwik.fs.is_dir(M.LAYER) then
    only_skip(suite)
    return
  end
  suite.suite_setup = M.prepare

  local function guard()
    M.need()
  end

  suite.test_index_lists_the_reference_pages = function()
    guard()
    local names = parse_index(read(M.book_dir() .. "/index.lua"))
    lunatest.assert_equal(table.concat(M.pages(), ","), table.concat(names, ","))
  end

  suite.test_every_page_was_created = function()
    guard()
    for _, page in ipairs(M.pages()) do
      lunatest.assert_true(kwik.fs.is_file(M.book_dir() .. "/" .. page .. ".lua"),
        page .. ".lua")
      lunatest.assert_true(kwik.fs.is_dir(M.layers_dir(page)), "components/" .. page .. "/layers")
    end
  end
end

return M
