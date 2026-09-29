--- animation_support.lua
-- INTERNAL: the build/assert machinery behind the public recipes in this
-- directory. The `<page>_spec.lua` files are the copyable part; this module is
-- not a recipe.
--
-- Each page spec file carries the **raw kwik CLI commands** that create its page
-- (a `[[ … ]]` block passed to `page_tests`), so a human can copy them into a
-- shell with `PROJECT` pointing at a kwik project. The suite runs exactly those
-- commands — nothing is generated from Lua — and then validates the result
-- against the reference project **with the CLI's own reader**:
--
--     kwik layer        --book animation --project <reference>   --json
--     kwik layer list   --book animation --pages <page> --project <built> --json
--
-- The two outputs must be identical, so the exact layer and class structure of
-- the reference is what the tests assert. (`kwik layer list` reports the scene's
-- structure — layer names and their classes, in order — not geometry; a layer
-- built from scratch is deliberately not the exporter's rectangle, so size,
-- position and colour are not compared.) The reference is read from the
-- checkout at `$KWIK_SAMPLE_BOOKS` (default `$HOME/GitHub/kwik5-sample-books`);
-- without one, every spec skips with a message.
--
-- A page spec is therefore:
--
--     local S = require("animation_support")
--     local M = {}
--     S.page_tests(M, "blink", [[
--     kwik page add animation blink --force --no-layer --project $PROJECT
--     kwik layer add bg --book animation --pages blink --project $PROJECT --shape new_rectangle
--     ]], [[
--     kwik layer set rect_0 --book animation --pages blink --class blink --project $PROJECT duration=250
--     ]])
--     return M
--
-- The optional second block is the modification case: the suite prints every
-- class's `M.properties`/`M.layerOptions` (so a reader learns them), runs the
-- `kwik layer set --class` commands, and checks each key landed and still
-- compiles.
--
-- A spec can also name the properties once, as a table, and refer to it from a
-- raw command with `$PROPS`:
--
--     M.props = { duration = 1500, loop = 2, layerOptions = { deltaX = 40 } }
--     -- kwik layer set rect_0 … $PROPS
--
-- Nested keys flatten with dots, and the command the suite prints and runs has
-- the concrete arguments. Pass the table as the fifth argument to `page_tests`,
-- or set it as `suite.props`.
--
-- `kwik test` puts this directory on `package.path`, so `require` finds it.

local cli = require("cli")

local HOME = kwik.env("HOME") or ""
local M = {}

-- an empty KWIK_SAMPLE_BOOKS means "unset", not "the project at /"
local env_ref = kwik.env("KWIK_SAMPLE_BOOKS")
if env_ref == "" then
  env_ref = nil
end
M.REF = env_ref or (HOME .. "/GitHub/kwik5-sample-books")
M.ANIM = M.REF .. "/Solar2D/App/animation"

-- ---------------------------------------------------------------------------
-- reference parsing
-- ---------------------------------------------------------------------------

local function read(path)
  return kwik.fs.read(path)
end

-- page names out of an index.lua (`local scenes = { "a", 'b', }`).
local function parse_index(text)
  local names = {}
  for name in (text or ""):gmatch("['\"]([^'\"]+)['\"]") do
    names[#names + 1] = name
  end
  return names
end

-- The reference's editor-style <page>.lua: layer names are indented 8 spaces,
-- and their classes appear on a later `class={ "x", }` line.
local function parse_reference_layers(scene)
  local layers = {}
  for line in scene:gmatch("[^\n]+") do
    -- commented-out entries (`-- class={ "linear4test" }`) are not in the scene
    if not line:match("^%s*%-%-") then
      local indent, name = line:match("^(%s*)([%w_]+)%s*=%s*{")
      if name and #indent == 8 then
        layers[#layers + 1] = { name = name, classes = {} }
      elseif #layers > 0 then
        local body = line:match("class%s*=%s*{([^}]*)}")
        if body then
          local layer = layers[#layers]
          for c in body:gmatch('"([^"]+)"') do
            layer.classes[#layer.classes + 1] = c
          end
        end
      end
    end
  end
  return layers
end

local function parse_commands(scene)
  local out = {}
  local body = scene:match("commands%s*=%s*{([^}]*)}")
  if body then
    for c in body:gmatch('"([^"]+)"') do
      out[#out + 1] = c
    end
  end
  return out
end

-- The CLI's generated scene is one line:
--   layers = { { bg={} }, { rect_0 = { class= { "blink" } } }, { ellipse_0={} } },
local function parse_generated_layers(scene)
  local layers = {}
  local body = scene:match("layers = %{(.-)%},%s*\n%s*audios")
  if not body then
    return layers
  end

  local pos = 1
  while true do
    local s = body:find("{", pos, true)
    if not s then
      break
    end
    local name = body:sub(s):match("^%s*{%s*([%w_]+)")
    if not name then
      break
    end

    local depth, j = 0, s
    repeat
      local c = body:sub(j, j)
      if c == "{" then
        depth = depth + 1
      elseif c == "}" then
        depth = depth - 1
      end
      j = j + 1
    until depth == 0

    local entry = body:sub(s, j - 1)
    local classes = {}
    local cbody = entry:match("class%s*=%s*{([^}]*)}")
    if cbody then
      for c in cbody:gmatch('"([^"]+)"') do
        classes[#classes + 1] = c
      end
    end
    layers[#layers + 1] = { name = name, classes = classes }
    pos = j
  end
  return layers
end

-- canonical "name:class,class;name2" for comparison
local function layers_key(layers)
  local parts = {}
  for _, layer in ipairs(layers) do
    parts[#parts + 1] = layer.name .. ":" .. table.concat(layer.classes or {}, ",")
  end
  return table.concat(parts, ";")
end

local function generated_commands(scene)
  local out = {}
  local body = (scene or ""):match("commands = {([^}]*)}")
  if body then
    for c in body:gmatch('"([^"]+)"') do
      out[#out + 1] = c
    end
  end
  return out
end

-- ---------------------------------------------------------------------------
-- raw commands: parsing and running
-- ---------------------------------------------------------------------------

-- split_commands(text) -> { command, … }
--
-- One command per line; a trailing `\` continues the line. Blank lines and
-- comments (`#`) are dropped, so a raw block can be annotated and still copied.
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

-- A small shell-like tokenizer: whitespace separates, '…' and "…" quote, and a
-- backslash escapes the next character. Enough to read the commands the specs
-- carry, without pulling in a shell.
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

-- run_command(text, root) runs one raw command through the real CLI dispatch.
-- `kwik` is the command name; `$PROJECT`/`$KWIK_SAMPLE_BOOKS` are substituted.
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

-- layer_list(root, page) -> raw stdout, decoded | nil, reason
--
-- Runs the CLI's own reader — `kwik layer list` — against a project. The raw
-- text is what the specs compare, so the assertion is literally "the output of
-- the layer command is the same".
local function layer_list(root, page)
  local out = {}
  local real_print = print
  print = function(line)
    out[#out + 1] = line
  end
  local code = cli.main({
    "layer", "list", "--book", "animation", "--pages", page,
    "--project", root, "--json",
  })
  print = real_print

  local text = table.concat(out, "\n")
  if code ~= 0 then
    return nil, "`kwik layer list` exited " .. tostring(code)
  end
  return text, kwik.json_decode(text)
end

-- ---------------------------------------------------------------------------
-- small helpers
-- ---------------------------------------------------------------------------

local function sorted_names(names)
  local copy = {}
  for _, n in ipairs(names) do
    copy[#copy + 1] = n
  end
  table.sort(copy)
  return table.concat(copy, ",")
end

-- ---------------------------------------------------------------------------
-- class properties: reading them, and checking a `layer set` landed
-- ---------------------------------------------------------------------------

local function class_path(page, layer, class)
  return M.page_dir(page) .. "/layers/" .. layer .. "_" .. class .. ".lua"
end

-- block_after(src, pattern) -> "{ … }" | nil
--
-- The `{ … }` table that assigns the label the pattern matched (the pattern
-- must end at the opening brace, e.g. `M%.properties%s*=%s*{`). Braces are
-- counted naively; a class file's comments and strings contain none.
local function block_after(src, pattern)
  local _, open = src:find(pattern)
  if not open then
    return nil
  end
  local depth, i = 0, open
  while i <= #src do
    local c = src:sub(i, i)
    if c == "{" then
      depth = depth + 1
    elseif c == "}" then
      depth = depth - 1
      if depth == 0 then
        return src:sub(open, i)
      end
    end
    i = i + 1
  end
  return nil
end

local function class_blocks(src)
  -- animation templates write `M.properties = {`; the filter template nests it
  -- in the module table (`local M = { properties = { … } }`)
  return {
    properties = src and (block_after(src, "M%.properties%s*=%s*{")
      or block_after(src, "properties%s*=%s*{")),
    layerOptions = src and (block_after(src, "M%.layerOptions%s*=%s*{")
      or block_after(src, "layerOptions%s*=%s*{")),
  }
end

-- prop_lines(block) -> { "key = value", … }, comments dropped, so the printed
-- list is exactly what a user can `kwik layer set --class`.
local function prop_lines(block)
  local out = {}
  for line in (block or ""):gmatch("[^\n]+") do
    line = line:gsub("%s*%-%-.*$", "")
    local k, v = line:match("^%s*([%w_]+)%s*=%s*(.-),?%s*$")
    if k then
      out[#out + 1] = k .. " = " .. v
    end
  end
  return out
end

local function print_block(label, block)
  if not block then
    return
  end
  print(label)
  for _, line in ipairs(prop_lines(block)) do
    print("  " .. line)
  end
end

-- parse_set(command) -> { layer, class, keys = { {key, raw} }, unsets = { key } }
local function parse_set(command)
  local tokens = tokenize(command)
  local info = { keys = {}, unsets = {} }
  for i = 1, #tokens do
    local t = tokens[i]
    if t == "set" then
      info.layer = tokens[i + 1]
    elseif t == "--class" then
      info.class = tokens[i + 1]
    elseif t == "--unset" then
      info.unsets[#info.unsets + 1] = tokens[i + 1]
    elseif t:sub(1, 2) ~= "--" then
      local k, v = t:match("^([%w_%.]+)=(.*)$")
      if k then
        info.keys[#info.keys + 1] = { key = k, raw = v }
      end
    end
  end
  return info
end

-- the Lua source `layer set` writes for a raw value (lib/commands/layer.lua)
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

-- has_property(block, key, source) -> bool. Whitespace before the `=` varies in
-- a hand-formatted class file, so match `key\s*=\s*source`.
local function has_property(block, key, source)
  if not block then
    return false
  end
  return block:find(pattern_escape(key) .. "%s*=%s*" .. pattern_escape(source)) ~= nil
end

-- property_count(block, key) -> how many `key = …` assignments the block holds.
-- A replace that missed (and appended instead) would leave the key twice.
local function property_count(block, key)
  local n = 0
  for _, line in ipairs(prop_lines(block)) do
    if line:match("^" .. pattern_escape(key) .. "%s*=") then
      n = n + 1
    end
  end
  return n
end

-- assert_modified(src, info) checks the class file now holds exactly what the
-- raw `layer set` asked for. `layerOptions.x` lives in `M.layerOptions`.
local function assert_modified(src, info)
  local blocks = class_blocks(src)
  local function block_for(key)
    local nested = key:match("^layerOptions%.(.+)$")
    if nested then
      return blocks.layerOptions, nested
    end
    return blocks.properties, key
  end

  for _, kv in ipairs(info.keys) do
    local block, key = block_for(kv.key)
    local source = set_source(kv.raw)
    lunatest.assert_true(has_property(block, key, source),
      string.format("%s.%s did not become %s", info.class or "?", key, source))
    lunatest.assert_equal(1, property_count(block, key),
      string.format("%s.%s appears more than once", info.class or "?", key))
  end
  for _, key in ipairs(info.unsets) do
    local block, k = block_for(key)
    lunatest.assert_true(has_property(block, k, "nil"),
      string.format("%s.%s was not unset", info.class or "?", k))
  end
end

-- ---------------------------------------------------------------------------
-- `$PROPS`: a props table expanded into `key=value` arguments
-- ---------------------------------------------------------------------------
--
-- A spec can name the properties it sets once, as a Lua table, and refer to it
-- from the raw command block:
--
--     M.props = { duration = 1500, loop = 2, layerOptions = { deltaX = 40 } }
--     t2 = [[kwik layer set rect_0 … $PROPS]]
--
-- Nested keys flatten with dots (`layerOptions.deltaX=40`), and the block the
-- suite prints and runs has the concrete values, so it stays copy-pasteable.

local function prop_value(value)
  local t = type(value)
  if t == "number" then
    return tostring(value)
  end
  if t == "boolean" then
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

function M.render_props(props)
  return table.concat(flatten_props(props), " ")
end

-- expand_props(commands, props) replaces `$PROPS` with the rendered table.
local function expand_props(commands, props)
  if not props then
    return commands
  end
  local text = M.render_props(props)
  local out = {}
  for _, command in ipairs(commands) do
    out[#out + 1] = command:gsub("%$PROPS", function()
      return text
    end)
  end
  return out
end

-- ---------------------------------------------------------------------------
-- the reproduction (built once, shared by every spec)
-- ---------------------------------------------------------------------------

M.ref = nil
M.reason = nil
M.ready = false

local state = { root = nil, ref_root = nil, scenes = {} }

-- recipes[page] = split_commands of the raw block the spec passed; book_recipe
-- is the `kwik book new` block. They are filled at load time, because `kwik
-- test` loads every spec before it runs any suite.
local recipes = {}
local mods = {}
local book_recipe = nil

function M.root_dir()
  return state.root
end

function M.book_dir()
  return state.root .. "/Solar2D/App/animation"
end

function M.page_dir(page)
  return M.book_dir() .. "/components/" .. page
end

function M.scene(page)
  return state.scenes[page]
end

function M.layers(page)
  return M.ref and M.ref.layers[page]
end

function M.commands(page)
  return M.ref and M.ref.commands[page]
end

-- page_command(page) -> the raw commands as text (what a human copies)
function M.page_command(page)
  return table.concat(recipes[page] or {}, "\n")
end

function M.book_command()
  return table.concat(book_recipe or {}, "\n")
end

-- ---------------------------------------------------------------------------
-- the reference's layer/class facts
-- ---------------------------------------------------------------------------

-- layer_specs(page) -> { { name, classes, shape } } from the reference scene.
--
-- The shape kind comes from the reference layer file's `shapedWith` (the
-- exporter's mark of which kind the layer is); everything else is generated by
-- the CLI, so nothing else is read out of it.
function M.layer_specs(page)
  local out = {}
  local dir = M.ANIM .. "/components/" .. page .. "/layers"
  for _, l in ipairs(M.layers(page) or {}) do
    local src = read(dir .. "/" .. l.name .. ".lua") or ""
    local shape = src:match('shapedWith%s*=%s*"([%w_]+)"') or "new_rectangle"
    out[#out + 1] = {
      name = l.name,
      classes = l.classes,
      shape = shape,
      src = dir .. "/" .. l.name .. ".lua",
    }
  end
  return out
end

-- layers_from_command(text) -> { { name, classes } } read back out of the
-- printed command, so the documentation cannot drift from the reference.
function M.layers_from_command(text)
  local out = {}
  -- join the wrapped lines first, so `--class` stays with its `layer add`
  text = text:gsub("\\\n", " ")
  for line in text:gmatch("[^\n]+") do
    local name = line:match("layer add%s+([%w_]+)")
    if name then
      local classes = {}
      local list = line:match("%-%-class%s+([%w_,]+)")
      if list then
        for c in list:gmatch("[^,]+") do
          classes[#classes + 1] = c
        end
      end
      out[#out + 1] = { name = name, classes = classes }
    end
  end
  return out
end

local function load_reference()
  if not kwik.fs.is_dir(M.ANIM) then
    return nil, "reference not found: " .. M.ANIM .. " (set KWIK_SAMPLE_BOOKS)"
  end
  local pages = parse_index(read(M.ANIM .. "/index.lua"))
  if #pages == 0 then
    return nil, "no pages in " .. M.ANIM .. "/index.lua"
  end

  local ref = { pages = pages, layers = {}, commands = {} }
  for _, page in ipairs(pages) do
    local scene = read(M.ANIM .. "/" .. page .. ".lua")
    if not scene then
      return nil, "missing scene: " .. page .. ".lua"
    end
    ref.layers[page] = parse_reference_layers(scene)
    ref.commands[page] = parse_commands(scene)
  end
  return ref
end

-- ---------------------------------------------------------------------------
-- the project the specs build into, and the reference project the CLI reads
-- ---------------------------------------------------------------------------

local function make_project(root)
  kwik.fs.write(root .. "/.kwik/project.json",
    '{"manifestVersion":1,"project":"sample-books"}\n')
  kwik.fs.write(root .. "/Solar2D/main.lua", table.concat({
    'local env = require("env")',
    '--env.book = "commented-out"',
    'env.book   = ""',
    'env.page = ""',
    '',
    'if env.setPlugin(env.mode) then',
    '  require("kwiksher.kwik").bootstrap({ name = env.book, gotoPage = env.page })',
    'end',
    '',
  }, "\n"))

  -- the plugin's own templates: `shape/` for the layer body, `<group>/` for a
  -- generated class. Copied from the reference so `layer add` renders the real
  -- thing rather than a fixture.
  kwik.fs.copy_tree(
    M.REF .. "/Solar2D/lua_modules/kwiksher/resources/template/components/pageX",
    root .. "/Solar2D/lua_modules/kwiksher/resources/template/components/pageX")
end

-- make_reference_project(root) writes a kwik manifest next to the reference's
-- own scenes, so `kwik layer` can read them without the reference checkout
-- gaining a manifest of its own. Nothing else of the reference is needed: the
-- layer command only reads a scene.
local function make_reference_project(root)
  local book = root .. "/Solar2D/App/animation"
  kwik.fs.write(root .. "/.kwik/project.json",
    '{"manifestVersion":1,"project":"animation"}\n')
  kwik.fs.write(book .. "/index.lua", read(M.ANIM .. "/index.lua"))
  for _, page in ipairs(M.ref.pages) do
    kwik.fs.write(book .. "/" .. page .. ".lua", read(M.ANIM .. "/" .. page .. ".lua"))
  end
end

-- default recipes, for a dev running one spec file on its own: the whole book
-- is still built (so the shared `prepare()` is reusable), with the commands the
-- reference implies. The full suite never uses these; every spec carries its own
-- raw block, which is what `test_reproducing_command` checks.
local function default_book_recipe()
  return { "kwik book new animation " .. table.concat(M.ref.pages, " ")
    .. " --no-layer --select --project $PROJECT" }
end

local function default_page_recipe(page)
  local commands = {}
  local create = "kwik page add animation " .. page
    .. " --force --no-layer --project $PROJECT"
  local page_commands = M.commands(page) or {}
  if #page_commands > 0 then
    create = create .. " --command " .. table.concat(page_commands, ",")
  end
  commands[#commands + 1] = create

  for _, spec in ipairs(M.layer_specs(page)) do
    local add = "kwik layer add " .. spec.name .. " --book animation --pages " .. page
      .. " --project $PROJECT --shape " .. spec.shape
    if #spec.classes > 0 then
      add = add .. " --class " .. table.concat(spec.classes, ",")
    end
    commands[#commands + 1] = add
  end
  return commands
end

local function build()
  local root = state.root
  make_project(root)
  make_reference_project(state.ref_root)

  local book = book_recipe
  if not book or #book == 0 then
    book = default_book_recipe()
  end
  for _, command in ipairs(book) do
    run_command(command, root)
  end

  for _, page in ipairs(M.ref.pages) do
    local commands = recipes[page]
    if not commands or #commands == 0 then
      commands = default_page_recipe(page)
    end
    for _, command in ipairs(commands) do
      run_command(command, root)
    end
    state.scenes[page] = read(root .. "/Solar2D/App/animation/" .. page .. ".lua")
  end

  kwik.fs.copy_tree(M.ANIM .. "/assets", root .. "/Solar2D/App/animation/assets")
  kwik.fs.copy_tree(M.ANIM .. "/commands", root .. "/Solar2D/App/animation/commands")
end

-- prepare() is the suites' suite_setup: it resolves the reference and builds the
-- book on first call, and is a no-op afterwards. A missing reference is not an
-- error — the specs skip instead.
function M.prepare()
  if M.ready or M.reason then
    return
  end

  local ref, err = load_reference()
  if not ref then
    M.reason = err
    return
  end
  M.ref = ref

  local tmp = kwik.env("TMPDIR") or "/tmp"
  state.root = tmp .. "/kwik-lunatest-animation"
  state.ref_root = tmp .. "/kwik-lunatest-animation-ref"
  kwik.fs.rm_rf(state.root)
  kwik.fs.rm_rf(state.ref_root)

  local ok, build_err = pcall(build)
  if not ok then
    kwik.fs.rm_rf(state.root)
    kwik.fs.rm_rf(state.ref_root)
    state.root, state.ref_root = nil, nil
    error("could not reproduce the animation book: " .. tostring(build_err), 0)
  end

  M.ready = true
  _G.KWIK_TEST_CLEANUP = M.cleanup
end

function M.cleanup()
  if kwik.env("KWIK_E2E_KEEP") ~= "1" then
    if state.root then
      kwik.fs.rm_rf(state.root)
    end
    if state.ref_root then
      kwik.fs.rm_rf(state.ref_root)
    end
  end
  state.root, state.ref_root = nil, nil
end

-- used at the top of every test: no reference means skip, not fail
function M.need_reference()
  if not M.ready then
    lunatest.skip(M.reason or "the animation reference is not available")
  end
end

-- ---------------------------------------------------------------------------
-- test factories
-- ---------------------------------------------------------------------------

-- Without a reference there is nothing to compare against, so a suite defines a
-- single skipping test rather than a page of them.
local function reference_missing()
  return not kwik.fs.is_dir(M.ANIM)
end

local function only_skip(suite)
  suite.test_reference_project_is_available = function()
    lunatest.skip("reference not found: " .. M.ANIM .. " (set KWIK_SAMPLE_BOOKS)")
  end
end

-- suite(suite) and need() let a one-off spec reuse the same build
function M.suite(suite)
  if reference_missing() then
    suite.test_reference_project_is_available = function()
      lunatest.skip("reference not found: " .. M.ANIM .. " (set KWIK_SAMPLE_BOOKS)")
    end
    return
  end
  suite.suite_setup = M.prepare
end

function M.need()
  if not M.ready then
    lunatest.skip(M.reason or "the animation reference is not available")
  end
end

-- page_tests(suite, page, commands, modifications) defines the assertions for
-- one page.
--
-- `commands` is the raw block of kwik CLI commands that creates the page; it is
-- both what the build runs and what the spec shows a human. `modifications` is
-- the optional raw block of `kwik layer set --class` commands: the suite prints
-- every class's properties (so a reader learns them), runs the commands, and
-- checks the properties they name landed in the class file. `props` (or
-- `suite.props`) is expanded wherever a command says `$PROPS`.
function M.page_tests(suite, page, commands, modifications, props)
  if reference_missing() then
    only_skip(suite)
    return
  end
  props = props or suite.props
  recipes[page] = expand_props(split_commands(commands), props)
  mods[page] = expand_props(split_commands(modifications), props)
  suite.suite_setup = M.prepare

  local function guard()
    M.need_reference()
    if not M.layers(page) then
      lunatest.skip("page " .. page .. " is not in the reference")
    end
  end

  suite.test_reproducing_command = function()
    guard()
    -- The raw commands that create this page, printed so they can be copied,
    -- and checked to name exactly the reference scene's layers and classes.
    local command = M.page_command(page)
    print("")
    print(command)
    lunatest.assert_equal(
      layers_key(M.layers(page)),
      layers_key(M.layers_from_command(command)))
  end

  -- The strongest check: the CLI's own reader is pointed at the reference and at
  -- the project this page was built into, and the two listings must be identical.
  suite.test_layer_list_matches_the_reference = function()
    guard()
    local expected, expected_err = layer_list(state.ref_root, page)
    local actual, actual_err = layer_list(state.root, page)
    lunatest.assert_true(expected ~= nil, expected_err or ("no layer list for " .. page))
    lunatest.assert_true(actual ~= nil, actual_err or ("no layer list for " .. page))
    lunatest.assert_equal(expected, actual)
  end

  suite.test_scene_declares_the_reference_layers = function()
    guard()
    lunatest.assert_equal(
      layers_key(M.layers(page)),
      layers_key(parse_generated_layers(M.scene(page) or "")))
  end

  suite.test_scene_declares_the_reference_commands = function()
    guard()
    lunatest.assert_equal(
      table.concat(M.commands(page), ","),
      table.concat(generated_commands(M.scene(page)), ","))
  end

  suite.test_layer_and_class_files_exist = function()
    guard()
    local layers_dir = M.page_dir(page) .. "/layers"
    for _, layer in ipairs(M.layers(page)) do
      lunatest.assert_true(
        kwik.fs.is_file(layers_dir .. "/" .. layer.name .. ".lua"),
        layer.name .. ".lua")
      for _, class in ipairs(layer.classes) do
        lunatest.assert_true(
          kwik.fs.is_file(layers_dir .. "/" .. layer.name .. "_" .. class .. ".lua"),
          layer.name .. "_" .. class .. ".lua")
      end
    end
  end

  -- From scratch, so the file is the CLI's rendering of the plugin's template
  -- for that kind — not a copy of the exporter's geometry (that is the opt-in
  -- import path, exercised in import_spec.lua).
  suite.test_layer_files_are_generated_from_the_template = function()
    guard()
    for _, spec in ipairs(M.layer_specs(page)) do
      local file = M.page_dir(page) .. "/layers/" .. spec.name .. ".lua"
      local src = read(file)
      lunatest.assert_true(src ~= nil, spec.name .. ".lua")
      lunatest.assert_true(src:find('"' .. spec.name .. '"', 1, true) ~= nil,
        spec.name .. ".lua does not name the layer")
      lunatest.assert_true(src:find('shapedWith = "' .. spec.shape .. '"', 1, true) ~= nil,
        spec.name .. ".lua is not a " .. spec.shape)
      lunatest.assert_true(loadfile(file) ~= nil, spec.name .. ".lua does not compile")
    end
  end

  suite.test_layers_dir_holds_exactly_the_scene_files = function()
    guard()
    local expected = {}
    for _, layer in ipairs(M.layers(page)) do
      expected[#expected + 1] = layer.name .. ".lua"
      for _, class in ipairs(layer.classes) do
        expected[#expected + 1] = layer.name .. "_" .. class .. ".lua"
      end
    end
    local actual = kwik.fs.list(M.page_dir(page) .. "/layers") or {}
    lunatest.assert_equal(sorted_names(expected), sorted_names(actual))
  end

  suite.test_class_files_declare_their_class = function()
    guard()
    for _, spec in ipairs(M.layer_specs(page)) do
      for _, c in ipairs(spec.classes) do
        local file = M.page_dir(page) .. "/layers/" .. spec.name .. "_" .. c .. ".lua"
        local src = read(file)
        lunatest.assert_true(src ~= nil, spec.name .. "_" .. c .. ".lua")
        -- the file is named for the class; where a template also declares it,
        -- the declaration has to agree
        local declared = src:match('class%s*=%s*"([%w_]+)"')
        if declared then
          lunatest.assert_equal(c, declared,
            spec.name .. "_" .. c .. ".lua declares the wrong class")
        end
        lunatest.assert_true(loadfile(file) ~= nil,
          spec.name .. "_" .. c .. ".lua does not compile")
      end
    end
  end

  suite.test_scene_names_every_layer_and_class = function()
    guard()
    local scene = M.scene(page) or ""
    for _, layer in ipairs(M.layers(page)) do
      lunatest.assert_match(layer.name, scene)
      for _, class in ipairs(layer.classes) do
        lunatest.assert_true(
          scene:find('"' .. class .. '"', 1, true) ~= nil,
          "scene does not name class " .. class)
      end
    end
  end

  suite.test_component_skeleton_exists = function()
    guard()
    for _, sub in ipairs({
      "audios/long", "audios/short", "audios/sync", "groups", "layers",
      "page", "timers", "variables", "joints",
    }) do
      lunatest.assert_true(
        kwik.fs.is_dir(M.page_dir(page) .. "/" .. sub),
        page .. "/components/" .. sub)
    end
    for _, dir in ipairs({ "assets/images", "commands", "models" }) do
      lunatest.assert_true(
        kwik.fs.is_dir(M.book_dir() .. "/" .. dir .. "/" .. page),
        dir .. "/" .. page)
    end
  end

  -- Modification: print every class's properties (so a reader learns them), run
  -- the page's raw `kwik layer set --class` block, and check each key landed.
  suite.test_class_properties_can_be_modified = function()
    guard()
    print("")
    for _, spec in ipairs(M.layer_specs(page)) do
      for _, c in ipairs(spec.classes) do
        local src = read(class_path(page, spec.name, c))
        local blocks = class_blocks(src)
        print_block(spec.name .. "_" .. c .. ".lua M.properties:", blocks.properties)
        print_block(spec.name .. "_" .. c .. ".lua M.layerOptions:", blocks.layerOptions)
      end
    end

    for _, command in ipairs(mods[page] or {}) do
      print("")
      print(command)
      run_command(command, state.root)
    end

    for _, command in ipairs(mods[page] or {}) do
      local info = parse_set(command)
      local path = class_path(page, info.layer, info.class)
      local src = read(path)
      lunatest.assert_true(src ~= nil, "missing class file " .. path)
      assert_modified(src, info)
      lunatest.assert_true(loadfile(path) ~= nil, path .. " does not compile")
    end
  end
end

-- book_tests(suite, commands) defines the book-level assertions. `commands` is
-- the raw `kwik book new` block the build runs.
function M.book_tests(suite, commands)
  if reference_missing() then
    only_skip(suite)
    return
  end
  book_recipe = split_commands(commands)
  suite.suite_setup = M.prepare

  local function guard()
    M.need_reference()
  end

  suite.test_reproducing_command = function()
    guard()
    print("")
    print(M.book_command())
    -- the command names exactly the reference pages, in order
    local named = {}
    for _, name in ipairs(M.pages_from_book_command(M.book_command())) do
      named[#named + 1] = name
    end
    lunatest.assert_equal(table.concat(M.ref.pages, ","), table.concat(named, ","))
  end

  suite.test_index_lists_the_reference_pages_in_order = function()
    guard()
    local names = parse_index(read(M.book_dir() .. "/index.lua"))
    lunatest.assert_equal(table.concat(M.ref.pages, ","), table.concat(names, ","))
  end

  suite.test_editor_book_skeleton_exists = function()
    guard()
    for _, dir in ipairs({
      "assets/audios/long", "assets/audios/short", "assets/audios/sync/en",
      "assets/audios/sync/jp", "assets/fonts", "assets/images", "assets/particles",
      "assets/sprites", "assets/thumbnails", "assets/videos", "assets/www",
      "commands", "components", "models",
    }) do
      lunatest.assert_true(kwik.fs.is_dir(M.book_dir() .. "/" .. dir), "missing " .. dir)
    end
  end

  suite.test_assets_model_lua_exists = function()
    guard()
    lunatest.assert_true(kwik.fs.is_file(M.book_dir() .. "/assets/model.lua"))
  end

  suite.test_reference_assets_and_commands_are_present = function()
    guard()
    lunatest.assert_true(
      kwik.fs.is_file(M.book_dir() .. "/assets/images/path/star.png"),
      "star.png was not copied")
    lunatest.assert_true(
      kwik.fs.is_file(M.book_dir() .. "/commands/linear/eventPlay.lua"),
      "eventPlay.lua was not copied")
  end

  suite.test_every_reference_page_was_created = function()
    guard()
    for _, page in ipairs(M.ref.pages) do
      lunatest.assert_true(
        kwik.fs.is_file(M.book_dir() .. "/" .. page .. ".lua"),
        page .. ".lua")
    end
  end
end

-- page names out of the raw `kwik book new animation a b … --flags` command
function M.pages_from_book_command(text)
  local pages = {}
  local line = text:gsub("\\\n", " ")
  local tail = line:match("book new%s+[%w_]+%s+(.*)$")
  for token in (tail or ""):gmatch("[^%s]+") do
    if token:sub(1, 2) == "--" then
      break
    end
    pages[#pages + 1] = token
  end
  return pages
end

-- flags_tests(suite) covers the `page add` flags against the built book.
function M.flags_tests(suite)
  if reference_missing() then
    only_skip(suite)
    return
  end
  suite.suite_setup = M.prepare

  local function guard()
    M.need_reference()
  end

  suite.test_class_without_layer_is_a_usage_error = function()
    guard()
    local code = cli.main({
      "page", "add", "animation", "blink", "--force",
      "--class", "button",
      "--project", state.root,
    })
    lunatest.assert_equal(1, code)
  end

  suite.test_missing_class_sibling_is_a_conflict = function()
    guard()
    local code = cli.main({
      "page", "add", "animation", "blink", "--force",
      "--layer", M.ANIM .. "/components/blink/layers/rect_0.lua",
      "--class", "nope",
      "--project", state.root,
    })
    lunatest.assert_equal(3, code)
  end

  suite.test_select_points_main_lua_at_the_book = function()
    guard()
    local main = read(state.root .. "/Solar2D/main.lua") or ""
    lunatest.assert_match("env%.book%s*=%s*\"animation\"", main)
    lunatest.assert_match("--env%.book = \"commented%-out\"", main)
  end
end

return M
