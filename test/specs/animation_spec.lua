--- animation_spec.lua
-- Reproduce kwik5-sample-books/Solar2D/App/animation with the kwik CLI.
--
-- lunatest suite, run headlessly by `kwik test`:
--
--     kwik test test/specs/animation_spec.lua
--
-- It drives the CLI's own dispatch (`require("cli").main(argv)`) against the
-- reference project's generated layer files, so the scene/index/model and the
-- file placement are the CLI's work. The reference's assets and command modules
-- are copied in, because they are exporter/asset outputs, not something the CLI
-- synthesises.
--
-- The target is read from the reference itself, not hardcoded, so the suite
-- keeps meaning if the reference changes. Set KWIK_SAMPLE_BOOKS to point at
-- another checkout.

local cli = require("cli")

local HOME = kwik.env("HOME") or ""
local REF = kwik.env("KWIK_SAMPLE_BOOKS") or (HOME .. "/GitHub/kwik5-sample-books")
local ANIM = REF .. "/Solar2D/App/animation"

local M = {}

-- ---------------------------------------------------------------------------
-- parsing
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
      local s = src:find(name, init, true)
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
  local name, class = src:match('name%s*=%s*"([^"]*)"'), src:match('class%s*=%s*"([^"]*)"')
  return {
    name = name,
    class = class,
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
-- target (read at load time, so the per-page tests exist before lunatest scans)
-- ---------------------------------------------------------------------------

local ref = { pages = {}, layers = {}, commands = {}, error = nil }

local function load_reference()
  if not kwik.fs.is_dir(ANIM) then
    return nil, "reference not found: " .. ANIM .. " (set KWIK_SAMPLE_BOOKS)"
  end
  local pages = parse_index(read(ANIM .. "/index.lua"))
  if #pages == 0 then
    return nil, "no pages in " .. ANIM .. "/index.lua"
  end
  for _, page in ipairs(pages) do
    local scene = read(ANIM .. "/" .. page .. ".lua")
    if not scene then
      return nil, "missing scene: " .. page .. ".lua"
    end
    ref.layers[page] = parse_reference_layers(scene)
    ref.commands[page] = parse_commands(scene)
  end
  ref.pages = pages
  return true
end

do
  local ok, err = load_reference()
  if not ok then
    ref.error = err
  end
end

-- ---------------------------------------------------------------------------
-- reproduction
-- ---------------------------------------------------------------------------

local state = { root = nil, generated = {}, built = false }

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
end

local function run(argv)
  return cli.main(argv)
end

local function build()
  local root = state.root
  make_project(root)

  local argv = { "book", "new", "animation", "--no-layer", "--select", "--project", root }
  for _, page in ipairs(ref.pages) do
    argv[#argv + 1] = page
  end
  local code = run(argv)
  if code ~= 0 then
    error("book new exited " .. tostring(code), 0)
  end

  for _, page in ipairs(ref.pages) do
    local page_dir = ANIM .. "/components/" .. page .. "/layers"
    local page_argv = { "page", "add", "animation", page, "--force", "--project", root }
    for _, layer in ipairs(ref.layers[page]) do
      local spec = page_dir .. "/" .. layer.name .. ".lua"
      if #layer.classes > 0 then
        spec = spec .. "@" .. table.concat(layer.classes, ",")
      end
      page_argv[#page_argv + 1] = "--layer"
      page_argv[#page_argv + 1] = spec
    end
    if #ref.commands[page] > 0 then
      page_argv[#page_argv + 1] = "--command"
      page_argv[#page_argv + 1] = table.concat(ref.commands[page], ",")
    end
    local page_code = run(page_argv)
    if page_code ~= 0 then
      error("page add " .. page .. " exited " .. tostring(page_code), 0)
    end
    state.generated[page] = read(root .. "/Solar2D/App/animation/" .. page .. ".lua")
  end

  kwik.fs.copy_tree(ANIM .. "/assets", root .. "/Solar2D/App/animation/assets")
  kwik.fs.copy_tree(ANIM .. "/commands", root .. "/Solar2D/App/animation/commands")

  state.built = true
end

local function book_dir()
  return state.root .. "/Solar2D/App/animation"
end

function M.suite_setup()
  if ref.error then
    return
  end

  local tmp = kwik.env("TMPDIR") or "/tmp"
  state.root = tmp .. "/kwik-lunatest-animation-" .. tostring(os.time())
  if kwik.fs.exists(state.root) then
    kwik.fs.rm_rf(state.root)
  end

  -- build() calls error() on a CLI failure, which lunatest reports as a suite
  -- error rather than a pile of cascading assertion failures.
  local ok, err = pcall(build)
  if not ok then
    kwik.fs.rm_rf(state.root)
    error("could not reproduce the animation book: " .. tostring(err), 0)
  end
end

function M.suite_teardown()
  if state.root and kwik.env("KWIK_E2E_KEEP") ~= "1" then
    kwik.fs.rm_rf(state.root)
  end
end

-- ---------------------------------------------------------------------------
-- tests
-- ---------------------------------------------------------------------------

if ref.error then
  function M.test_reference_project_is_available()
    lunatest.skip(ref.error)
  end
else
  function M.test_reference_is_built()
    lunatest.assert_true(state.built, "the animation book was not built")
  end

  function M.test_index_lists_the_reference_pages_in_order()
    local names = parse_index(read(book_dir() .. "/index.lua"))
    lunatest.assert_equal(table.concat(ref.pages, ","), table.concat(names, ","))
  end

  function M.test_editor_book_skeleton_exists()
    for _, dir in ipairs({
      "assets/audios/long", "assets/audios/short", "assets/audios/sync/en",
      "assets/audios/sync/jp", "assets/fonts", "assets/images", "assets/particles",
      "assets/sprites", "assets/thumbnails", "assets/videos", "assets/www",
      "commands", "components", "models",
    }) do
      lunatest.assert_true(kwik.fs.is_dir(book_dir() .. "/" .. dir), "missing " .. dir)
    end
  end

  function M.test_assets_model_lua_exists()
    lunatest.assert_true(kwik.fs.is_file(book_dir() .. "/assets/model.lua"))
  end

  function M.test_reference_assets_and_commands_are_present()
    lunatest.assert_true(
      kwik.fs.is_file(book_dir() .. "/assets/images/path/star.png"),
      "star.png was not copied")
    lunatest.assert_true(
      kwik.fs.is_file(book_dir() .. "/commands/linear/eventPlay.lua"),
      "eventPlay.lua was not copied")
  end

  for _, page in ipairs(ref.pages) do
    local function page_dir()
      return book_dir() .. "/components/" .. page
    end

    M["test_" .. page .. "_layers_and_classes_match_the_reference"] = function()
      local generated = parse_generated_layers(state.generated[page] or "")
      lunatest.assert_equal(layers_key(ref.layers[page]), layers_key(generated))
    end

    M["test_" .. page .. "_commands_match_the_reference"] = function()
      local scene = state.generated[page] or ""
      local body = scene:match("commands = {([^}]*)}")
      local generated = {}
      if body then
        for c in body:gmatch('"([^"]+)"') do
          generated[#generated + 1] = c
        end
      end
      lunatest.assert_equal(
        table.concat(ref.commands[page], ","),
        table.concat(generated, ","))
    end

    M["test_" .. page .. "_layer_and_class_files_exist"] = function()
      for _, layer in ipairs(ref.layers[page]) do
        local base = page_dir() .. "/layers/" .. layer.name
        lunatest.assert_true(kwik.fs.is_file(base .. ".lua"), layer.name .. ".lua")
        for _, class in ipairs(layer.classes) do
          local file = base .. "_" .. class .. ".lua"
          lunatest.assert_true(kwik.fs.is_file(file), layer.name .. "_" .. class .. ".lua")
        end
      end
    end

    M["test_" .. page .. "_scene_names_every_layer_and_class"] = function()
      local scene = state.generated[page] or ""
      for _, layer in ipairs(ref.layers[page]) do
        lunatest.assert_match(layer.name, scene)
        for _, class in ipairs(layer.classes) do
          lunatest.assert_true(
            scene:find('"' .. class .. '"', 1, true) ~= nil,
            "scene does not name class " .. class)
        end
      end
    end

    M["test_" .. page .. "_layer_files_are_identical_to_the_reference"] = function()
      local ref_layers = ANIM .. "/components/" .. page .. "/layers"
      local gen_layers = page_dir() .. "/layers"
      for _, layer in ipairs(ref.layers[page]) do
        local file = layer.name .. ".lua"
        assert_same(file, read(ref_layers .. "/" .. file), read(gen_layers .. "/" .. file))
        for _, class in ipairs(layer.classes) do
          local class_file = layer.name .. "_" .. class .. ".lua"
          assert_same(
            class_file,
            expected_class_content(read(ref_layers .. "/" .. class_file), page),
            read(gen_layers .. "/" .. class_file))
        end
      end
    end

    M["test_" .. page .. "_layers_dir_holds_exactly_the_scene_files"] = function()
      local expected = {}
      for _, layer in ipairs(ref.layers[page]) do
        expected[#expected + 1] = layer.name .. ".lua"
        for _, class in ipairs(layer.classes) do
          expected[#expected + 1] = layer.name .. "_" .. class .. ".lua"
        end
      end
      local actual = kwik.fs.list(page_dir() .. "/layers") or {}
      lunatest.assert_equal(sorted_names(expected), sorted_names(actual))
    end

    M["test_" .. page .. "_class_files_keep_their_properties"] = function()
      local ref_layers = ANIM .. "/components/" .. page .. "/layers"
      local gen_layers = page_dir() .. "/layers"
      for _, layer in ipairs(ref.layers[page]) do
        for _, class in ipairs(layer.classes) do
          local class_file = layer.name .. "_" .. class .. ".lua"
          local expected = class_facts(read(ref_layers .. "/" .. class_file))
          local actual = class_facts(read(gen_layers .. "/" .. class_file))
          for _, key in ipairs(CLASS_KEYS) do
            lunatest.assert_equal(
              tostring(expected[key]), tostring(actual[key]),
              class_file .. " " .. key)
          end
          -- where the file declares M.class, it must be the class the scene names
          if actual.class then
            lunatest.assert_equal(class, actual.class, class_file .. " M.class")
          end
        end
      end
    end

    M["test_" .. page .. "_component_skeleton_exists"] = function()
      for _, sub in ipairs({
        "audios/long", "audios/short", "audios/sync", "groups", "layers",
        "page", "timers", "variables", "joints",
      }) do
        lunatest.assert_true(
          kwik.fs.is_dir(page_dir() .. "/" .. sub),
          page .. "/components/" .. sub)
      end
      for _, dir in ipairs({ "assets/images", "commands", "models" }) do
        lunatest.assert_true(
          kwik.fs.is_dir(book_dir() .. "/" .. dir .. "/" .. page),
          dir .. "/" .. page)
      end
    end
  end

  -- flags
  function M.test_class_without_layer_is_a_usage_error()
    local code = run({
      "page", "add", "animation", "blink", "--force",
      "--class", "button",
      "--project", state.root,
    })
    lunatest.assert_equal(1, code)
  end

  function M.test_missing_class_sibling_is_a_conflict()
    local source = ANIM .. "/components/blink/layers/rect_0.lua"
    local code = run({
      "page", "add", "animation", "blink", "--force",
      "--layer", source, "--class", "nope",
      "--project", state.root,
    })
    lunatest.assert_equal(3, code)
  end

  function M.test_select_points_main_lua_at_the_book()
    local main = read(state.root .. "/Solar2D/main.lua") or ""
    lunatest.assert_match("env%.book%s*=%s*\"animation\"", main)
    lunatest.assert_match("--env%.book = \"commented%-out\"", main)
  end
end

return M
