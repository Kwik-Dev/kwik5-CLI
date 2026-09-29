--- animation_support.lua
-- Shared machinery for the animation specs.
--
-- The animation book is reproduced **once** with the kwik CLI and every spec in
-- this directory asserts one page of it. A page spec is therefore small:
--
--     local S = require("animation_support")
--     local M = {}
--     S.page_tests(M, "blink")
--     return M
--
-- `kwik test` puts this directory on `package.path`, so `require` finds it.
--
-- The target is read from the reference project itself (its `index.lua` and
-- each `<page>.lua`), never hardcoded. Set KWIK_SAMPLE_BOOKS to point at
-- another checkout; without one, every spec skips with a message.

local cli = require("cli")

local HOME = kwik.env("HOME") or ""
local M = {}

M.REF = kwik.env("KWIK_SAMPLE_BOOKS") or (HOME .. "/GitHub/kwik5-sample-books")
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
    parts[#parts + 1] = layer.name .. ":" .. table.concat(layer.classes, ",")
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
-- file / property comparison
-- ---------------------------------------------------------------------------

-- first byte at which two strings differ (nil when they are equal)
local function first_diff(a, b)
  local n = math.min(#a, #b)
  for i = 1, n do
    if a:sub(i, i) ~= b:sub(i, i) then
      return i
    end
  end
  if #a ~= #b then
    return n + 1
  end
  return nil
end

-- assert_same reports the first differing byte and a short window around it,
-- instead of dumping two whole layer files into the failure message.
local function assert_same(label, expected, actual)
  if expected == nil or actual == nil then
    lunatest.fail(string.format(
      "%s: expected %s, actual %s",
      label, tostring(expected ~= nil), tostring(actual ~= nil)))
    return
  end
  if expected == actual then
    return
  end
  local at = first_diff(expected, actual) or 1
  local from = math.max(1, at - 40)
  lunatest.fail(string.format(
    "%s differs at byte %d\n  expected: %q\n  actual:   %q",
    label, at,
    expected:sub(from, math.min(#expected, at + 40)),
    actual:sub(from, math.min(#actual, at + 40))))
end

-- the CLI rewrites the scripts' hardcoded emitter reference inside class files
-- (SPEC.md §19.4); the reference has none, so this is normally the identity.
local function expected_class_content(reference, page)
  return (reference:gsub("emitter_gemini%.lua", page .. ".json"))
end

-- find the `{ … }` table assigned to `key`, tolerating both class shapes:
-- `M.properties = { … }` and `local M = { properties = { … } }`.
local function find_block(src, key)
  local names = { key, (key:gsub("^M%.", "")) }
  for _, name in ipairs(names) do
    local init = 1
    while true do
      local s = src and src:find(name, init, true)
      if not s then
        break
      end
      local rest = s + #name
      if src:sub(rest):match("^%s*=%s*{") then
        local open = src:find("{", rest, true)
        local depth, i = 0, open
        repeat
          local c = src:sub(i, i)
          if c == "{" then
            depth = depth + 1
          elseif c == "}" then
            depth = depth - 1
          end
          i = i + 1
        until depth == 0
        return src:sub(open, i - 1)
      end
      init = s + 1
    end
  end
  return nil
end

-- the declarative part of a class file: what the Kwik runtime reads
local function class_facts(src)
  return {
    name = src and src:match('name%s*=%s*"([^"]*)"'),
    class = src and src:match('class%s*=%s*"([^"]*)"'),
    properties = find_block(src, "properties"),
    layerOptions = find_block(src, "layerOptions"),
    from = find_block(src, "M.from"),
    to = find_block(src, "M.to"),
    actions = find_block(src, "actions"),
  }
end

local CLASS_KEYS = { "name", "class", "properties", "layerOptions", "from", "to", "actions" }

local function sorted_names(names)
  local copy = {}
  for _, n in ipairs(names) do
    copy[#copy + 1] = n
  end
  table.sort(copy)
  return table.concat(copy, ",")
end

-- ---------------------------------------------------------------------------
-- the reproduction (built once, shared by every spec)
-- ---------------------------------------------------------------------------

M.ref = nil
M.reason = nil
M.ready = false

local state = { root = nil, scenes = {} }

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

-- ---------------------------------------------------------------------------
-- the command that creates a page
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

-- layer_argv(page, spec, project) -> the `kwik layer add` that creates one layer.
-- This is what build() runs, so anything printed is the command that ran.
function M.layer_argv(page, spec, project)
  local argv = {
    "layer", "add", spec.name,
    "--book", "animation", "--pages", page,
    "--project", project,
    "--shape", spec.shape,
  }
  if #spec.classes > 0 then
    argv[#argv + 1] = "--class"
    argv[#argv + 1] = table.concat(spec.classes, ",")
  end
  return argv
end

-- page_argv(page, project) -> the skeleton step: the page with no layers, and
-- any commands the reference scene declares.
function M.page_argv(page, project)
  local argv = { "page", "add", "animation", page, "--force", "--no-layer", "--project", project }
  local commands = M.commands(page) or {}
  if #commands > 0 then
    argv[#argv + 1] = "--command"
    argv[#argv + 1] = table.concat(commands, ",")
  end
  return argv
end

-- the readable spelling: $KWIK_SAMPLE_BOOKS for the reference, <project> for the
-- project. `page_command` returns the whole per-page recipe as shell-ish text.
local function display_path(path)
  if path:sub(1, #M.REF) == M.REF then
    return "$KWIK_SAMPLE_BOOKS" .. path:sub(#M.REF + 1)
  end
  return path
end

-- render_argv(argv, head, wrap): `head` words stay on the first line; the rest
-- move to a continuation line when wrap is set.
local function render_argv(argv, head, wrap)
  local first, rest = {}, {}
  for i = 1, #argv do
    if i <= head then
      first[#first + 1] = argv[i]
    else
      rest[#rest + 1] = argv[i]
    end
  end
  local line = "kwik " .. table.concat(first, " ")
  if #rest == 0 then
    return line
  end
  if wrap then
    return line .. " \\\n  " .. table.concat(rest, " ")
  end
  return line .. " " .. table.concat(rest, " ")
end

function M.layer_commands(page, project)
  local lines = {}
  for _, spec in ipairs(M.layer_specs(page)) do
    lines[#lines + 1] = render_argv(M.layer_argv(page, spec, project), 3, true)
  end
  return lines
end

function M.page_command(page, project)
  local proj = project or "<project>"
  local argv = M.page_argv(page, proj)
  local lines = { render_argv(argv, #argv, false) }
  for _, line in ipairs(M.layer_commands(page, proj)) do
    lines[#lines + 1] = line
  end
  return table.concat(lines, "\n")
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


function M.book_args(project)
  local args = { "book", "new", "animation" }
  for _, page in ipairs(M.ref and M.ref.pages or {}) do
    args[#args + 1] = page
  end
  args[#args + 1] = "--no-layer"
  args[#args + 1] = "--select"
  args[#args + 1] = "--project"
  args[#args + 1] = project or "<project>"
  return args
end

function M.book_command(project)
  return "kwik " .. table.concat(M.book_args(project), " ")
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

local function build()
  local root = state.root
  make_project(root)

  local code = cli.main(M.book_args(root))
  if code ~= 0 then
    error("book new exited " .. tostring(code), 0)
  end

  for _, page in ipairs(M.ref.pages) do
    -- the skeleton, with the page's commands if it has any
    local page_code = cli.main(M.page_argv(page, root))
    if page_code ~= 0 then
      error("page add " .. page .. " exited " .. tostring(page_code), 0)
    end

    -- then one `kwik layer add` per layer, copying the reference's own layer
    -- file and its class siblings (SPEC.md §19.6)
    for _, spec in ipairs(M.layer_specs(page)) do
      local layer_code = cli.main(M.layer_argv(page, spec, root))
      if layer_code ~= 0 then
        error("layer add " .. spec.name .. " on " .. page .. " exited " .. tostring(layer_code), 0)
      end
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
  if kwik.fs.exists(state.root) then
    kwik.fs.rm_rf(state.root)
  end

  local ok, build_err = pcall(build)
  if not ok then
    kwik.fs.rm_rf(state.root)
    state.root = nil
    error("could not reproduce the animation book: " .. tostring(build_err), 0)
  end

  M.ready = true
  _G.KWIK_TEST_CLEANUP = M.cleanup
end

function M.cleanup()
  if state.root and kwik.env("KWIK_E2E_KEEP") ~= "1" then
    kwik.fs.rm_rf(state.root)
  end
  state.root = nil
end

-- used at the top of every test: no reference means skip, not fail
function M.need_reference()
  if not M.ready then
    lunatest.skip(M.reason or "the animation reference is not available")
  end
end

local function suite_setup(suite)
  suite.suite_setup = M.prepare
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


-- page_tests(suite, page) defines the assertions for one page of the book.
function M.page_tests(suite, page)
  if reference_missing() then
    only_skip(suite)
    return
  end
  suite_setup(suite)

  local function guard()
    M.need_reference()
    if not M.layers(page) then
      lunatest.skip("page " .. page .. " is not in the reference")
    end
  end

  suite.test_reproducing_command = function()
    guard()
    -- The commands that create this page: the skeleton, then one `layer add`
    -- per layer with its class attached as `@class`.
    local command = M.page_command(page)
    print("")
    print(command)
    -- ...and their parameters are the reference scene, not a hand-written note.
    lunatest.assert_equal(
      layers_key(M.layers(page)),
      layers_key(M.layers_from_command(command)))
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
end

-- book_tests(suite) defines the book-level assertions.
function M.book_tests(suite)
  if reference_missing() then
    only_skip(suite)
    return
  end
  suite_setup(suite)

  local function guard()
    M.need_reference()
  end

  suite.test_reproducing_command = function()
    guard()
    print("")
    print(M.book_command())
    -- the command names exactly the reference pages, in order
    local args = M.book_args()
    local pages = {}
    for i = 4, #args do
      if args[i] == "--no-layer" then
        break
      end
      pages[#pages + 1] = args[i]
    end
    lunatest.assert_equal(table.concat(M.ref.pages, ","), table.concat(pages, ","))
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

-- flags_tests(suite) covers the `page add` flags against the built book.
function M.flags_tests(suite)
  if reference_missing() then
    only_skip(suite)
    return
  end
  suite_setup(suite)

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
