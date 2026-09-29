--- add_image_spec.lua
-- `kwik layer add --image` — an image layer reuses an asset when it is there and
-- otherwise gets a generated dummy (SPEC.md §19.9).

local S = require("layer_support")
local M = {}

S.suite(M)

local function layer_file(name)
  return S.layers_dir() .. "/" .. name .. ".lua"
end

function M.test_reuses_an_image_that_is_already_there()
  S.reset()
  S.write(S.images_dir() .. "/logo.png", "PRETEND-PNG")
  lunatest.assert_equal(0, S.add("logo", "--image"))

  -- untouched, and no dummy siblings were created
  lunatest.assert_equal("PRETEND-PNG", S.read(S.images_dir() .. "/logo.png"))
  lunatest.assert_equal("logo.png", table.concat(S.image_files(nil, "logo"), ","))
  lunatest.assert_match('type      = "png"', S.read(layer_file("logo")))
  lunatest.assert_equal("bg,logo", S.scene_names())
end

function M.test_generates_a_dummy_when_the_image_is_missing()
  S.reset()
  lunatest.assert_equal(0, S.add("logo", "--image"))
  local files = S.image_files(nil, "logo")
  lunatest.assert_equal("logo.png,logo@2x.png,logo@4x.png", table.concat(files, ","))
  for _, f in ipairs(files) do
    lunatest.assert_true(S.exists(S.images_dir() .. "/" .. f), f)
  end

  local layer = S.read(layer_file("logo"))
  lunatest.assert_match('kind      = "pixel"', layer)
  lunatest.assert_match('type      = "png"', layer)
  lunatest.assert_true(layer:find('require("components.kwik.layer_image")', 1, true) ~= nil,
    "the image runtime module is not required")
end

function M.test_dummy_is_written_at_the_size_preset_and_its_double_and_quad()
  S.reset()
  lunatest.assert_equal(0, S.add("logo", "--image", "--dummy-size", "ss"))
  -- ss is 1/8 of the 1920x1280 landscape canvas: 240x160, then @2x and @4x
  local w, h = S.png_size(S.images_dir() .. "/logo.png")
  lunatest.assert_equal("240x160", w .. "x" .. h)
  w, h = S.png_size(S.images_dir() .. "/logo@2x.png")
  lunatest.assert_equal("480x320", w .. "x" .. h)
  w, h = S.png_size(S.images_dir() .. "/logo@4x.png")
  lunatest.assert_equal("960x640", w .. "x" .. h)
end

function M.test_dummy_size_accepts_an_explicit_size()
  S.reset()
  lunatest.assert_equal(0, S.add("logo", "--image", "--dummy-size", "64x48"))
  local w, h = S.png_size(S.images_dir() .. "/logo.png")
  lunatest.assert_equal("64x48", w .. "x" .. h)
end

function M.test_type_jpg_is_honoured()
  S.reset()
  lunatest.assert_equal(0, S.add("photo", "--image", "--type", "jpg"))
  lunatest.assert_equal("photo.jpg,photo@2x.jpg,photo@4x.jpg",
    table.concat(S.image_files(nil, "photo"), ","))
  lunatest.assert_match('type      = "jpg"', S.read(layer_file("photo")))
end

function M.test_no_dummy_refuses_instead_of_placing_a_placeholder()
  S.reset()
  lunatest.assert_equal(3, S.add("logo", "--image", "--no-dummy"))
  lunatest.assert_false(S.exists(layer_file("logo")))
  lunatest.assert_equal("bg", S.scene_names())
end

function M.test_a_dummy_never_overwrites_an_existing_asset()
  S.reset()
  S.write(S.images_dir() .. "/logo.png", "KEEP-ME")
  lunatest.assert_equal(0, S.add("logo", "--image"))
  lunatest.assert_equal(0, S.add("logo", "--image", "--force"))
  lunatest.assert_equal("KEEP-ME", S.read(S.images_dir() .. "/logo.png"))
end

return M
