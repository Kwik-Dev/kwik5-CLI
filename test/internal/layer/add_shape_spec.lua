--- add_shape_spec.lua
-- `kwik layer add` for the default kind: a shape, which needs no pixel asset.

local S = require("crud_support")
local M = {}

S.suite(M)

local function layer_file(name)
  return S.layers_dir() .. "/" .. name .. ".lua"
end

-- geometry(name) -> the layer's content-space rect. The file stores design
-- `x`/`y` (scaled by 0.25 at runtime) and content `width`/`height`, so the two
-- are converted the way Application.getPosition does before comparing.
local function geometry(name)
  local src = S.read(layer_file(name))
  local function num(key)
    return tonumber(src:match("\n%s*" .. key .. "%s*=%s*([%-%d%.]+)"))
  end
  local w, h = num("width"), num("height")
  return { x = num("x") * 0.25 - w / 2, y = num("y") * 0.25 - h / 2, w = w, h = h }
end

function M.test_creates_a_rectangle_by_default()
  S.reset()
  lunatest.assert_equal(0, S.add("star"))

  lunatest.assert_true(S.exists(layer_file("star")), "star.lua")
  local src = S.read(layer_file("star"))
  lunatest.assert_match('name%s*=%s*"star"', src)
  lunatest.assert_match('shapedWith = "new_rectangle"', src)
  lunatest.assert_true(src:find('require("components.kwik.layer_shape")', 1, true) ~= nil,
    "the shape runtime module is not required")
  -- the layer is in the scene
  lunatest.assert_equal("bg,star", S.scene_names())
end

-- A preset bigger than the content canvas cannot avoid overlap, so it is
-- centred rather than packed. `m` is 960x640 content, twice the 480x320 screen.
function M.test_an_oversized_preset_is_centred()
  S.reset()
  lunatest.assert_equal(0, S.add("star"))
  local src = S.read(layer_file("star"))
  lunatest.assert_match("width    =  960", src)
  lunatest.assert_match("height    =  640", src)
  lunatest.assert_match("x        = 960", src)
  lunatest.assert_match("y        = 640", src)
end

-- Small layers pack instead of stacking on the centre, and the packing works in
-- content space: the old code treated a layer's content width as design units,
-- so 64x64 layers sat 16 content pixels apart and overlapped 48 pixels.
function M.test_layers_tile_without_overlapping()
  S.reset()
  lunatest.assert_equal(0, S.add("a", "--size", "ss"))
  lunatest.assert_equal(0, S.add("b", "--size", "ss"))

  local a, b = geometry("a"), geometry("b")
  lunatest.assert_true(a.x ~= b.x or a.y ~= b.y, "a and b share a position")
  lunatest.assert_false(
    a.x < b.x + b.w and b.x < a.x + a.w and a.y < b.y + b.h and b.y < a.y + a.h,
    "a and b overlap")
  -- and both fit on the 480x320 content canvas
  lunatest.assert_true(a.x >= 0 and a.x + a.w <= 480 and a.y >= 0 and a.y + a.h <= 320,
    "a is off the content canvas")
  lunatest.assert_true(b.x >= 0 and b.x + b.w <= 480 and b.y >= 0 and b.y + b.h <= 320,
    "b is off the content canvas")
end

function M.test_an_explicit_position_and_rotation()
  S.reset()
  lunatest.assert_equal(0, S.add("star", "--x", "100", "--y", "200", "--rotation", "45"))
  local src = S.read(layer_file("star"))
  lunatest.assert_match("x        = 100", src)
  lunatest.assert_match("y        = 200", src)
  lunatest.assert_match("rotation = 45", src)
end

function M.test_a_non_numeric_position_is_a_usage_error()
  S.reset()
  lunatest.assert_equal(1, S.add("star", "--x", "left"))
end

function M.test_size_presets_and_an_explicit_size()
  S.reset()
  lunatest.assert_equal(0, S.add("a", "--size", "ss"))
  lunatest.assert_match("width    =  64", S.read(layer_file("a")))
  lunatest.assert_equal(0, S.add("b", "--size", "ll"))
  lunatest.assert_match("width    =  1920", S.read(layer_file("b")))
  lunatest.assert_equal(0, S.add("c", "--size", "300x200"))
  local c = S.read(layer_file("c"))
  lunatest.assert_match("width    =  300", c)
  lunatest.assert_match("height    =  200", c)
end

function M.test_shape_kinds()
  S.reset()
  lunatest.assert_equal(0, S.add("dot", "--shape", "new_ellipse"))
  lunatest.assert_match('shapedWith = "new_ellipse"', S.read(layer_file("dot")))

  lunatest.assert_equal(0, S.add("label", "--shape", "new_text"))
  local text = S.read(layer_file("label"))
  lunatest.assert_match('shapedWith    = "new_text"', text)
  lunatest.assert_match('text     = "label"', text)
end

function M.test_colour_is_written_into_the_fill()
  S.reset()
  lunatest.assert_equal(0, S.add("star", "--color", "#ff0000"))
  lunatest.assert_match("color    = { 1, 0, 0, 1 }", S.read(layer_file("star")))
end

-- `#rrggbbaa` makes a dummy translucent, so overlapping image stand-ins blend
-- instead of one hiding the other (the reference's image layers are transparent).
function M.test_colour_alpha_is_written_into_the_fill()
  S.reset()
  lunatest.assert_equal(0, S.add("star", "--color", "#ff000080"))
  lunatest.assert_match("color    = { 1, 0, 0, 0.5019607843137255 }", S.read(layer_file("star")))
end

function M.test_an_existing_layer_is_a_conflict_unless_forced()
  S.reset()
  lunatest.assert_equal(0, S.add("star"))
  lunatest.assert_equal(3, S.add("star"), "adding twice")
  lunatest.assert_equal(0, S.add("star", "--force"))
  -- and the scene did not gain a duplicate entry
  lunatest.assert_equal("bg,star", S.scene_names())
end

function M.test_dry_run_writes_nothing()
  S.reset()
  lunatest.assert_equal(0, S.add("star", "--dry-run"))
  lunatest.assert_false(S.exists(layer_file("star")), "dry-run wrote the layer file")
  lunatest.assert_equal("bg", S.scene_names())
end

function M.test_a_scene_it_cannot_read_is_refused()
  S.reset()
  S.write(S.scene_path(), "local sceneName = ...\nreturn {}\n")
  lunatest.assert_equal(3, S.add("star"))
  lunatest.assert_false(S.exists(layer_file("star")))
end

function M.test_copies_an_existing_layer_file_and_its_class_siblings()
  S.reset()
  local src = S.REF .. "/Solar2D/App/animation/components/blink/layers/rect_0.lua"
  lunatest.assert_equal(0, S.add("rect_0", "--layer", src .. "@blink"))

  -- the copy is byte-identical to the source, and its class sibling came along
  lunatest.assert_equal(S.read(src), S.read(S.layers_dir() .. "/rect_0.lua"))
  lunatest.assert_true(S.exists(S.layers_dir() .. "/rect_0_blink.lua"))

  local scene = require("lib.scene")
  local found
  for _, e in ipairs(scene.parse(S.read(S.scene_path())) or {}) do
    if e.name == "rect_0" then
      found = e
    end
  end
  lunatest.assert_equal("blink", found.classes[1])
end

function M.test_copying_a_layer_needs_the_class_sibling()
  S.reset()
  local src = S.REF .. "/Solar2D/App/animation/components/blink/layers/rect_0.lua"
  lunatest.assert_equal(3, S.add("rect_0", "--layer", src .. "@nope"))
  lunatest.assert_false(S.exists(S.layers_dir() .. "/rect_0.lua"))
end

function M.test_layer_is_mutually_exclusive_with_image()
  S.reset()
  local src = S.REF .. "/Solar2D/App/animation/components/blink/layers/rect_0.lua"
  lunatest.assert_equal(1, S.add("rect_0", "--layer", src, "--image"))
end

-- run a command and return its `--json` payload
local function json_run(argv)
  local out = {}
  local real_print = print
  print = function(line)
    out[#out + 1] = line
  end
  local code = S.run(argv)
  print = real_print
  return code, kwik.json_decode(table.concat(out, "\n"))
end

function M.test_a_generated_layer_is_reported_as_generated()
  S.reset()
  local code, payload = json_run({
    "layer", "add", "star", "--book", S.BOOK, "--pages", S.PAGE,
    "--project", S.root, "--json",
  })
  lunatest.assert_equal(0, code)
  lunatest.assert_equal("shape", payload.pages[1].kind)
  lunatest.assert_equal("generated", payload.pages[1].source)
end

-- The exporter-import path is opt-in (§19.8.1): the CLI only reads exported
-- layer files when a --layer argument points at one, and it says so.
function M.test_importing_an_exporter_file_is_reported_as_exporter()
  S.reset()
  local src = S.REF .. "/Solar2D/App/animation/components/blink/layers/rect_0.lua"
  local code, payload = json_run({
    "layer", "add", "rect_0", "--book", S.BOOK, "--pages", S.PAGE,
    "--project", S.root, "--layer", src .. "@blink", "--json",
  })
  lunatest.assert_equal(0, code)
  lunatest.assert_equal("imported", payload.pages[1].kind)
  lunatest.assert_equal("exporter", payload.pages[1].source)
end

function M.test_unknown_shape_and_size_are_usage_errors()
  S.reset()
  lunatest.assert_equal(1, S.add("star", "--shape", "new_blob"))
  lunatest.assert_equal(1, S.add("star", "--size", "huge"))
end

return M
