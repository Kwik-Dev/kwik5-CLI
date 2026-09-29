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
