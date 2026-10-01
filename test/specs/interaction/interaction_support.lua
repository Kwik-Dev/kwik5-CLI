--- interaction_support.lua
-- INTERNAL: the build/assert machinery behind the public recipes in this
-- directory. The `<page>_spec.lua` files are the copyable part; this module is
-- not a recipe.
--
-- Structure mirrors test/specs/animation: the book directory holds one
-- `<page>_spec.lua` per page plus this support module, and each spec passes the
-- raw CLI commands it runs:
--
--     M.props = {
--       { command = "animation.play", params = { target = "kwkwitch" } },
--     }
--
--     local t1 = [[
--     kwik page add interaction button --force --no-layer --project $PROJECT
--     kwik layer add kwkwitch --book interaction --pages button --project $PROJECT \
--       --image $GEOM --dummy-color '#ffffffff' --class button
--     kwik command add actEn --book interaction --pages button --project $PROJECT \
--       --from $KWIK_SAMPLE_BOOKS/Solar2D/App/interaction/commands/button/actEn.lua
--     ]]
--     local t2 = [[
--     kwik command set actEn ... --actions '$PROPS'
--     ]]
--     S.page_tests(M, "button", t1, t2)
--
-- `t1` creates the page **from scratch** — the layers come from the plugin's
-- `shape/<kind>.lua` templates (the `button` page's reference layers are PSD
-- images, so it uses `--image`), each class from the plugin's `<group>/defaults`,
-- and each command from the opt-in `--from` import — and is run once by the
-- shared build. `$GEOM` expands to `--dummy-size WxH --x=… --y=…` read from the
-- reference layer file, so an image stand-in keeps the reference's own size and
-- position (`M.image_flags`). `t2` edits a command with `kwik command set`; the
-- suite runs it, checks it, and restores the reference module so the page ends as
-- `t1` built it.
-- The reference is used for the target (the scene's layers, classes and commands)
-- and its command modules, never its layer files.
--
-- `$PROJECT` expands to the spec's temporary project and `$KWIK_SAMPLE_BOOKS` to
-- the reference checkout; `$PROPS` expands from `M.props`, as `key=value` args
-- for a map or as the JSON `--actions` list for a list of action tables. So the
-- blocks are copyable shell commands too.

local cli = require("cli")
local scene = require("lib.scene")

local HOME = kwik.env("HOME") or ""
local M = {}

local env_ref = kwik.env("KWIK_SAMPLE_BOOKS")
if env_ref == "" then
  env_ref = nil
end
M.REF = env_ref or (HOME .. "/GitHub/kwik5-sample-books")
M.INT = M.REF .. "/Solar2D/App/interaction"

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

M.BOOK = "interaction"
M.reason = nil
M.ready = false
M.root = nil
M.ref_root = nil

-- names a page spec adds on top of the reference, filtered out of the
-- scene-order comparison so tests do not depend on lunatest's order
local EXTRA = { renderedCommand = true }

local state = { ref = nil }

-- ---------------------------------------------------------------------------
-- raw command blocks
-- ---------------------------------------------------------------------------

-- split_commands(text) -> { command, … }: one per line, `#` comments and blanks
-- dropped, a trailing `\` continuing the line.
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

-- a small shell-like tokenizer: whitespace separates, '…' and "…" quote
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

-- Exposed so a suite that drives the built project (dispatch_spec) can run the
-- same raw `kwik …` command blocks a recipe uses, with its own substitutions.
M.split_commands = split_commands
M.tokenize = tokenize
M.expand = expand

-- `$PROPS` is expanded from the spec's `M.props`. A plain map renders as
-- `key=value` arguments (the animation specs' shape); a list of action tables
-- renders as the JSON `--actions` list takes.
local function is_props_list(t)
  return type(t) == "table" and #t > 0 and type(t[1]) == "table"
end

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

local function render_props(props)
  if is_props_list(props) then
    return kwik.json_encode(props)
  end
  return table.concat(flatten_props(props), " ")
end

local function expand_props(commands, props)
  if not props then
    return commands
  end
  local text = render_props(props)
  local out = {}
  for _, command in ipairs(commands) do
    out[#out + 1] = command:gsub("%$PROPS", function()
      return text
    end)
  end
  return out
end

-- expand_geometry(commands, page) replaces `$GEOM` with the reference geometry
-- for that line's layer (`--image --dummy-size WxH --x=… --y=…`), so a recipe
-- can reproduce an image layer's own size and position without carrying the
-- numbers by hand. M.image_flags reads the reference files, which exist once
-- the `M.INT` guard in page_tests has passed.
local function expand_geometry(commands, page)
  local out = {}
  for _, command in ipairs(commands) do
    local name = command:match("layer add%s+([%w_]+)")
    local parent = command:match("%-%-parent%s+([%w_]+)")
    local target = name and (parent and (parent .. "/" .. name) or name)
    out[#out + 1] = command:gsub("%$GEOM", function()
      return target and M.image_flags(page, target) or ""
    end)
  end
  return out
end

-- run_command(text, root) runs one raw command through the real CLI dispatch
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

-- names_from_block(commands) -> the `command add <name>` names, in order
local function names_from_block(commands)
  local out = {}
  for _, line in ipairs(commands) do
    local name = line:match("command add%s+([%w_]+)")
    if name then
      out[#out + 1] = name
    end
  end
  return out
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

function M.reference_module(page, name)
  return M.INT .. "/commands/" .. page .. "/" .. name .. ".lua"
end

function M.module_path(page, name)
  return M.book_dir() .. "/commands/" .. page .. "/" .. name .. ".lua"
end

function M.model_path(page, name)
  return M.book_dir() .. "/models/" .. page .. "/commands/" .. name .. ".json"
end

function M.reference_scene(page)
  return M.INT .. "/" .. page .. ".lua"
end

function M.pages()
  return state.ref and state.ref.pages or {}
end

function M.reference_commands(page)
  return state.ref and state.ref.commands[page] or {}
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

-- the scene's `commands` list, deduped and in scene order. The reference's
-- `shake` page names `shakeAction` twice; the CLI's list is a set.
local function parse_commands(src)
  local out, seen = {}, {}
  for _, name in ipairs(scene.parse_commands(src) or {}) do
    if not seen[name] then
      seen[name] = true
      out[#out + 1] = name
    end
  end
  return out
end

local function load_reference()
  if not kwik.fs.is_dir(M.INT) then
    return nil, "reference not found: " .. M.INT .. " (set KWIK_SAMPLE_BOOKS)"
  end
  local all = parse_index(read(M.INT .. "/index.lua"))
  if #all == 0 then
    return nil, "no pages in " .. M.INT .. "/index.lua"
  end
  local ref = { all = all, pages = {}, commands = {} }
  for _, page in ipairs(all) do
    local src = read(M.INT .. "/" .. page .. ".lua")
    if not src then
      return nil, "missing scene: " .. page .. ".lua"
    end
    ref.commands[page] = parse_commands(src)
    if #ref.commands[page] > 0 then
      ref.pages[#ref.pages + 1] = page
    end
  end
  if #ref.pages == 0 then
    return nil, "no page in " .. M.INT .. " uses a command"
  end
  return ref
end

-- model_from_module(source) -> json | nil
function M.model_from_module(source)
  local body = (source or ""):match("ActionCommand%.model%s*=%s*%[%[(.-)%]%]")
  if not body then
    return nil
  end
  return body:gsub("^%s+", ""):gsub("%s+$", "")
end

-- reference_layer_specs(page) -> { { name, classes }, … } from the scene's
-- `layers` list, nested layers included as `parent/child` (lib.scene reads both
-- scene shapes and the nesting, SPEC.md §26)
function M.reference_layer_specs(page)
  local entries = scene.parse(read(M.reference_scene(page))) or {}
  local out = {}
  local function visit(list, prefix)
    for _, e in ipairs(list) do
      local name = prefix and (prefix .. "/" .. e.name) or e.name
      out[#out + 1] = { name = name, classes = e.classes }
      if e.children then
        visit(e.children, name)
      end
    end
  end
  visit(entries, nil)
  return out
end

-- reference_number(text) -> number | nil
--
-- The exporter writes width/height/x/y as small arithmetic (`741 - 437`,
-- `1450 + (1239 -1450)/2`, `1920/4`, `-1411`). gopher-lua's loadstring can
-- panic on a bad chunk, so evaluate it with a tiny expression parser instead.
function M.reference_number(text)
  local e = (text or ""):gsub("%-%-.*$", "")
  local i, n = 1, #e

  local parse_expr
  local function skip()
    while i <= n and e:sub(i, i):match("%s") do
      i = i + 1
    end
  end
  local function primary()
    skip()
    local c = e:sub(i, i)
    if c == "(" then
      i = i + 1
      local v = parse_expr()
      skip()
      if e:sub(i, i) == ")" then i = i + 1 end
      return v
    end
    if c == "-" or c == "+" then
      i = i + 1
      local v = primary()
      return v and (c == "-" and -v or v) or nil
    end
    local digits, next_i = e:match("^(%d+%.?%d*)()", i)
    if not digits then
      return nil
    end
    i = next_i
    return tonumber(digits)
  end
  local function term()
    local v = primary()
    if not v then return nil end
    while true do
      skip()
      local op = e:sub(i, i)
      if op ~= "*" and op ~= "/" then return v end
      i = i + 1
      local r = primary()
      if not r then return v end
      v = op == "*" and v * r or v / r
    end
  end
  parse_expr = function()
    local v = term()
    if not v then return nil end
    while true do
      skip()
      local op = e:sub(i, i)
      if op ~= "+" and op ~= "-" then return v end
      i = i + 1
      local r = term()
      if not r then return v end
      v = op == "+" and v + r or v - r
    end
  end
  return parse_expr()
end

-- reference_layer_file(page, name) -> path
--
-- A nested reference layer (`readMe`) has no `<name>.lua`; its rows live under
-- `<name>/`. The first child supplies the geometry for the flat CLI stand-in,
-- because the CLI's scene cannot express nesting.
function M.reference_layer_file(page, name)
  local dir = M.INT .. "/components/" .. page .. "/layers/"
  local direct = dir .. name .. ".lua"
  if kwik.fs.is_file(direct) then
    return direct
  end
  for _, child in ipairs(kwik.fs.list(dir .. name) or {}) do
    if child:match("%.lua$") and not child:match("_button%.lua$") and child ~= "index.lua" then
      return dir .. name .. "/" .. child
    end
  end
  return direct
end

-- reference_geometry(page, name) -> width, height, x, y (design units)
function M.reference_geometry(page, name)
  local src = read(M.reference_layer_file(page, name))
  if not src then
    return nil
  end
  local function field(key)
    return M.reference_number(src:match("\n%s*" .. key .. "%s*=%s*([^\n]+)"))
  end
  return field("width"), field("height"), field("x"), field("y")
end

-- image_flags(page, name) -> "--dummy-size WxH --x=<x> --y=<y>"
--
-- The reference-derived size and position for an image layer; the recipe keeps
-- the explicit `--image`. `--x=`/`--y=` use the `=` form because a negative y
-- (`kwkcover` is y=-65.5) would otherwise be read as a flag by args.parse. The
-- dummy PNG is generated at the design size; the runtime scales it to content.
function M.image_flags(page, name)
  local w, h, x, y = M.reference_geometry(page, name)
  if not w or not h or not x or not y then
    return ""
  end
  return string.format("--dummy-size %dx%d --x=%s --y=%s",
    math.floor(w + 0.5), math.floor(h + 0.5),
    string.format("%g", x), string.format("%g", y))
end

-- first_model(page) -> name, model | nil: the first reference command whose
-- model carries a non-empty action list (only `shake` has one)
local function first_model(page)
  for _, name in ipairs(M.reference_commands(page)) do
    local model = M.model_from_module(read(M.reference_module(page, name)))
    if model then
      local decoded = kwik.json_decode(model)
      if decoded and decoded.actions and #decoded.actions > 0 then
        return name, model
      end
    end
  end
  return nil
end

-- ---------------------------------------------------------------------------
-- the project
-- ---------------------------------------------------------------------------

-- copy the reference page's layer tree and scene verbatim, so the reproduced
-- page is an exact copy of the reference. The scene keeps its `commands` list;
-- the page spec's `kwik command add --force … --from …` is idempotent on it, so
-- the scene stays byte-identical.
local function make_project(root)
  if not kwik.fs.is_file(root .. "/.kwik/project.json") then
    kwik.fs.write(root .. "/.kwik/project.json",
      '{"manifestVersion":1,"project":"interaction"}\n')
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

  -- the plugin's component templates (shape/ for a layer, <group>/ for a class)
  -- and command template: `layer add`, `command set` and the render path all
  -- need them. An existing project already has them.
  local dirs = {
    { M.REF .. "/Solar2D/lua_modules/kwiksher/resources/template/components/pageX",
      root .. "/Solar2D/lua_modules/kwiksher/resources/template/components/pageX" },
    { M.REF .. "/Solar2D/lua_modules/kwiksher/resources/template/commands/pageX",
      root .. "/Solar2D/lua_modules/kwiksher/resources/template/commands/pageX" },
  }
  for _, d in ipairs(dirs) do
    if not kwik.fs.is_dir(d[2]) then
      kwik.fs.copy_tree(d[1], d[2])
    end
  end

  -- `resources/template/commands/model.lua` is the CLI's verb catalog and must
  -- be readable Lua. A released plugin ships it (like the rest of the plugin) as
  -- Lua 5.1 bytecode, which the CLI's reader cannot load, so always take the
  -- reference's source.
  kwik.fs.copy_tree(
    M.REF .. "/Solar2D/lua_modules/kwiksher/resources/template/commands/model.lua",
    root .. "/Solar2D/lua_modules/kwiksher/resources/template/commands/model.lua")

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
-- can read the reference pages with the CLI's own parser
local function make_reference_project(root)
  kwik.fs.write(root .. "/.kwik/project.json",
    '{"manifestVersion":1,"project":"interaction"}\n')
  local book = root .. "/Solar2D/App/" .. M.BOOK
  for _, page in ipairs(state.ref.pages) do
    kwik.fs.write(book .. "/" .. page .. ".lua", read(M.reference_scene(page)))
  end
end

-- recipes[page] = the spec's `t1` block; they are filled at load time, because
-- `kwik test` loads every spec before it runs any suite.
local recipes = {}
local extras = {}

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
  M.ref_root = tmp .. "/kwik-lunatest-interaction-ref"
  if M.PROJECT then
    M.root = M.PROJECT
  else
    M.root = tmp .. "/kwik-lunatest-interaction"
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
    error("could not reproduce the interaction pages: " .. tostring(build_err), 0)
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
    lunatest.skip(M.reason or "the interaction reference is not available")
  end
end

-- ---------------------------------------------------------------------------
-- the CLI's own reader, for comparing against the reference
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

function M.listed_commands(page)
  local payload = json_run({
    "command", "list", "--book", M.BOOK, "--pages", page,
    "--project", M.root, "--json",
  })
  if not payload then
    return nil
  end
  for _, p in ipairs(payload.pages or {}) do
    if p.page == page then
      local names = {}
      for _, c in ipairs(p.commands or {}) do
        names[#names + 1] = c.name
      end
      return names, p.commands
    end
  end
  return nil
end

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

-- ---------------------------------------------------------------------------
-- test factories
-- ---------------------------------------------------------------------------

local function without_extras(names)
  local out = {}
  for _, n in ipairs(names or {}) do
    if not EXTRA[n] then
      out[#out + 1] = n
    end
  end
  return out
end

-- the reference scene may name a command twice (`shake`'s `shakeAction`); the
-- CLI's list is a set, so compare unique names
local function dedup(names)
  local out, seen = {}, {}
  for _, n in ipairs(names or {}) do
    if not seen[n] then
      seen[n] = true
      out[#out + 1] = n
    end
  end
  return out
end

local function only_skip(suite)
  suite.test_reference_project_is_available = function()
    lunatest.skip("reference not found: " .. M.INT .. " (set KWIK_SAMPLE_BOOKS)")
  end
end

-- edit_from_block(block) -> { { name, actions }, … } for each `command set`
local function edit_from_block(block)
  local out = {}
  for _, line in ipairs(block or {}) do
    local name = line:match("command set%s+([%w_]+)")
    if name then
      local actions
      local tokens = tokenize(line)
      for i = 1, #tokens do
        if tokens[i] == "--actions" then
          local decoded = kwik.json_decode(tokens[i + 1])
          actions = decoded and (decoded.actions or decoded)
        end
      end
      out[#out + 1] = { name = name, actions = actions }
    end
  end
  return out
end

local function run(argv)
  return cli.main(argv)
end

-- page_tests(suite, page, commands, extra) defines the assertions for one page.
--
-- `commands` is the raw block that adds the page's action commands (the build
-- runs it with `--force`, and its names are checked against the reference — the
-- scene already carries them, so the page stays byte-identical); `extra` is the
-- raw `command set` block that edits a command, which the suite runs, checks and
-- restores.
--
-- `opts.asserts = false` registers the page with the shared build (and sets the
-- suite's setup) without defining the page's own assertions. button_spec owns
-- those; dispatch_spec drives the same page and only adds its own tests.
function M.page_tests(suite, page, commands, extra, opts)
  if not kwik.fs.is_dir(M.INT) then
    only_skip(suite)
    return
  end
  local props = suite.props
  local geometry = expand_geometry(expand_props(split_commands(commands), props), page)
  recipes[page] = geometry
  extras[page] = expand_props(split_commands(extra), props)
  suite.suite_setup = M.prepare

  if opts and opts.asserts == false then
    return
  end

  local function guard()
    M.need()
    if #M.reference_commands(page) == 0 then
      lunatest.skip("page " .. page .. " has no reference commands")
    end
  end

  -- A recipe that uses `$GEOM` reproduces the reference's image layers; check
  -- that each generated file carries the reference's own width/height/x/y.
  if commands:find("$GEOM", 1, true) then
    suite.test_image_layers_reproduce_the_reference_geometry = function()
      guard()
      for _, spec in ipairs(M.reference_layer_specs(page)) do
        local w, h, x, y = M.reference_geometry(page, spec.name)
        if w then
          local src = read(M.book_dir() .. "/components/" .. page .. "/layers/"
            .. spec.name .. ".lua") or ""
          lunatest.assert_true(src:match("kind%s*=%s*\"pixel\"") ~= nil,
            spec.name .. " should be an image layer")
          lunatest.assert_equal(w, tonumber(src:match("\n%s*width%s*=%s*([%-%d%.]+)")),
            spec.name .. " width")
          lunatest.assert_equal(h, tonumber(src:match("\n%s*height%s*=%s*([%-%d%.]+)")),
            spec.name .. " height")
          lunatest.assert_equal(x, tonumber(src:match("\n%s*x%s*=%s*([%-%d%.]+)")),
            spec.name .. " x")
          lunatest.assert_equal(y, tonumber(src:match("\n%s*y%s*=%s*([%-%d%.]+)")),
            spec.name .. " y")
        end
      end
    end
  end

  -- A recipe that binds `--action onTap=actWitch` must land it in the class's
  -- M.actions: the plugin's defaults leave `onTap = ""`, so without it a
  -- generated button dispatches a nameless scene event and the endpoint reports
  -- `sceneEvents = [""]`.
  if commands:find("--action", 1, true) then
    suite.test_generated_classes_carry_their_actions = function()
      guard()
      for _, line in ipairs(recipes[page]) do
        local name = line:match("layer add%s+([%w_]+)")
        local parent = line:match("%-%-parent%s+([%w_]+)")
        local class = line:match("%-%-class%s+([%w_]+)")
        local action = line:match("%-%-action%s+([^%s]+)")
        if name and class and action then
          local key, value = action:match("^([^=]+)=(.*)$")
          local layer_path = parent and (parent .. "/" .. name) or name
          local src = read(M.book_dir() .. "/components/" .. page .. "/layers/"
            .. layer_path .. "_" .. class .. ".lua") or ""
          lunatest.assert_true(src:find(key .. '%s*=%s*"' .. value .. '"') ~= nil,
            layer_path .. "_" .. class .. " should bind " .. key .. "=" .. value)
        end
      end
    end

    -- ... and the action names a command the page actually has. A generated
    -- button whose `onTap = ""` sat next to a valid command was undetected until
    -- the live endpoint harness ran (`sceneEvents = [""]`); SPEC.md §19.9 now
    -- makes the CLI refuse a non-empty binding that names no page command.
    suite.test_generated_classes_actions_name_page_commands = function()
      guard()
      local page_commands = M.reference_commands(page)
      for _, line in ipairs(recipes[page]) do
        local value = line:match("%-%-action%s+[^%s=]+=(%S+)")
        if value then
          local known = false
          for _, n in ipairs(page_commands) do
            if n == value then
              known = true
            end
          end
          lunatest.assert_true(known, value .. " is not a command on " .. page)
        end
      end
    end

    -- A non-empty binding that names no page command (and whose module/model
    -- are therefore absent) is refused at generation time, not left for the
    -- endpoint to discover (`--dry-run` reports the same failure).
    suite.test_an_action_that_is_not_a_page_command_is_refused = function()
      guard()
      lunatest.assert_equal(3, run({
        "layer", "add", "actionProbe", "--book", M.BOOK, "--pages", page,
        "--project", M.root, "--class", "button", "--action", "onTap=nope", "--dry-run",
      }))
    end
  end

  -- the raw `t1` block, printed so it can be copied, and checked to name exactly
  -- the reference scene's commands
  suite.test_reproducing_commands = function()
    guard()
    local commands = recipes[page]
    print("")
    for _, line in ipairs(commands) do
      print(line)
    end
    lunatest.assert_equal(
      table.concat(M.reference_commands(page), ","),
      table.concat(names_from_block(commands), ","))
  end

  suite.test_page_is_the_reference_layers = function()
    guard()
    lunatest.assert_equal(M.reference_layers_key(page), M.built_layers_key(page))
  end

  suite.test_commands_are_in_the_scene_in_order = function()
    guard()
    local listed = M.listed_commands(page)
    lunatest.assert_true(listed ~= nil, "no command list for " .. page)
    lunatest.assert_equal(
      table.concat(M.reference_commands(page), ","),
      table.concat(dedup(without_extras(listed)), ","))
  end

  suite.test_commands_have_modules_and_models = function()
    guard()
    for _, name in ipairs(M.reference_commands(page)) do
      lunatest.assert_true(kwik.fs.is_file(M.module_path(page, name)),
        page .. "/" .. name .. ".lua")
      lunatest.assert_true(kwik.fs.is_file(M.model_path(page, name)),
        page .. "/commands/" .. name .. ".json")
    end
  end

  suite.test_imported_modules_are_byte_identical = function()
    guard()
    for _, name in ipairs(M.reference_commands(page)) do
      lunatest.assert_equal(
        read(M.reference_module(page, name)),
        read(M.module_path(page, name)))
    end
  end

  suite.test_modules_compile = function()
    guard()
    for _, name in ipairs(M.reference_commands(page)) do
      local path = M.module_path(page, name)
      lunatest.assert_true(loadfile(path) ~= nil, path .. " does not compile")
    end
  end

  suite.test_models_round_trip = function()
    guard()
    for _, name in ipairs(M.reference_commands(page)) do
      local reference = M.model_from_module(read(M.reference_module(page, name)))
      local written = read(M.model_path(page, name))
      lunatest.assert_true(reference ~= nil,
        "reference " .. name .. ".lua has no ActionCommand.model")
      lunatest.assert_true(written ~= nil, name .. ".json was not written")
      -- both sides go through Go's sorted-key encoder, so the strings are stable
      lunatest.assert_equal(
        kwik.json_encode(kwik.json_decode(reference)),
        kwik.json_encode(kwik.json_decode(written)))
    end
  end

  -- every layer and class the page's scene names was generated from scratch and
  -- compiles
  suite.test_layer_and_class_files_compile = function()
    guard()
    local dir = M.book_dir() .. "/components/" .. page .. "/layers"
    for _, l in ipairs(M.reference_layer_specs(page)) do
      local file = dir .. "/" .. l.name .. ".lua"
      lunatest.assert_true(kwik.fs.is_file(file), l.name .. ".lua was not created")
      lunatest.assert_true(loadfile(file) ~= nil, l.name .. ".lua does not compile")
      for _, c in ipairs(l.classes) do
        local class_file = dir .. "/" .. l.name .. "_" .. c .. ".lua"
        lunatest.assert_true(kwik.fs.is_file(class_file),
          l.name .. "_" .. c .. ".lua was not created")
        lunatest.assert_true(loadfile(class_file) ~= nil,
          l.name .. "_" .. c .. ".lua does not compile")
      end
    end
  end

  -- the raw `t2` block: edit a command's action list, check the edit landed, and
  -- restore the reference module so the page ends exact
  suite.test_editing_a_command = function()
    guard()
    local edits = edit_from_block(extras[page])
    lunatest.assert_true(#edits > 0, "the page spec's t2 must edit a command")
    print("")
    for _, line in ipairs(extras[page]) do
      print(line)
    end

    for _, e in ipairs(edits) do
      lunatest.assert_true(e.actions ~= nil, "t2 needs an --actions list")
      lunatest.assert_equal(read(M.reference_module(page, e.name)),
        read(M.module_path(page, e.name)))
    end

    for _, command in ipairs(extras[page]) do
      run_command(command, M.root)
    end

    for _, e in ipairs(edits) do
      local src = read(M.module_path(page, e.name))
      lunatest.assert_true(src ~= read(M.reference_module(page, e.name)),
        "command set did not change " .. e.name)
      local model = M.model_from_module(src)
      lunatest.assert_true(model ~= nil, e.name .. ".lua has no ActionCommand.model")
      lunatest.assert_equal(
        kwik.json_encode(e.actions),
        kwik.json_encode(kwik.json_decode(model).actions))
    end

    for _, e in ipairs(edits) do
      lunatest.assert_equal(0, run({
        "command", "add", e.name, "--force",
        "--book", M.BOOK, "--pages", page, "--project", M.root,
        "--from", M.reference_module(page, e.name),
      }))
      lunatest.assert_equal(read(M.reference_module(page, e.name)),
        read(M.module_path(page, e.name)))
    end
  end

  -- a page whose reference module carries a real action list also exercises the
  -- rendered path (`shake`'s `animation.play`); the others skip this one test
  suite.test_a_rendered_command_carries_the_action_list = function()
    guard()
    local ref_name, model = first_model(page)
    if not model then
      lunatest.skip("page " .. page .. " has no action-bearing command")
    end
    local actions = kwik.json_decode(model).actions
    local json_file = M.root .. "/" .. page .. "-model.json"
    kwik.fs.write(json_file, model)

    lunatest.assert_equal(0, run({
      "command", "add", "renderedCommand", "--book", M.BOOK, "--pages", page,
      "--project", M.root, "--actions-file", json_file,
    }))

    local path = M.module_path(page, "renderedCommand")
    local src = read(path)
    lunatest.assert_true(src ~= nil, "renderedCommand.lua was not written")
    lunatest.assert_true(loadfile(path) ~= nil, "renderedCommand.lua does not compile")
    -- the action was rendered into code ...
    lunatest.assert_true(src:find("AC.", 1, true) ~= nil,
      "renderedCommand.lua does not call the action")
    -- ... and the declarative half is the same action list
    local generated = M.model_from_module(src)
    lunatest.assert_true(generated ~= nil, "renderedCommand.lua has no ActionCommand.model")
    lunatest.assert_equal(
      kwik.json_encode(actions),
      kwik.json_encode(kwik.json_decode(generated).actions))
    lunatest.assert_true(ref_name ~= nil)

    -- take the temporary command back out, so the scene stays what the spec
    -- created
    lunatest.assert_equal(0, run({
      "command", "remove", "renderedCommand",
      "--book", M.BOOK, "--pages", page, "--project", M.root,
    }))
  end
end

-- book_tests(suite) defines the book-level assertions.
function M.book_tests(suite)
  if not kwik.fs.is_dir(M.INT) then
    only_skip(suite)
    return
  end
  suite.suite_setup = M.prepare

  local function guard()
    M.need()
  end

  suite.test_index_lists_the_action_pages = function()
    guard()
    local names = parse_index(read(M.book_dir() .. "/index.lua"))
    lunatest.assert_equal(table.concat(M.pages(), ","), table.concat(names, ","))
  end

  suite.test_every_action_page_was_created = function()
    guard()
    for _, page in ipairs(M.pages()) do
      lunatest.assert_true(kwik.fs.is_file(M.book_dir() .. "/" .. page .. ".lua"),
        page .. ".lua")
      lunatest.assert_true(kwik.fs.is_dir(M.book_dir() .. "/components/" .. page),
        "components/" .. page)
    end
  end
end

return M
