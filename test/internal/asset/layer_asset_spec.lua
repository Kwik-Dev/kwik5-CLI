--- layer_asset_spec.lua
-- `--asset` on `layer add` / `layer set` (SPEC.md §23.6, ROADMAP 2.4).
--
-- The shortcut must produce exactly what `asset link` produces: the class file
-- with the property, the scene entry, and the model link. The tests that
-- generate a class file need the plugin's templates and skip without one.

local S = require("asset_support")
local M = {}

S.suite(M)

-- layer(...) -> exit code, running `kwik layer …` on the temp copy
local function layer(...)
  local argv = { "layer" }
  for _, a in ipairs({ ... }) do
    argv[#argv + 1] = a
  end
  argv[#argv + 1] = "--project"
  argv[#argv + 1] = S.root
  return S.run(argv)
end

local function need_plugin()
  if not S.install_plugin() then
    lunatest.skip("no plugin template source available (set KWIK_SAMPLE_BOOKS)")
  end
end

-- ---------------------------------------------------------------------------
-- layer add --asset
-- ---------------------------------------------------------------------------

function M.test_layer_add_asset_links_in_one_pass()
  S.reset()
  need_plugin()
  lunatest.assert_equal(0, layer("add", "star_0", "--class", "video",
    "--asset", "kwikplanet.mp4", "--book", "asset", "--pages", "video"))

  local cls = S.read(S.app() .. "/components/video/layers/star_0_video.lua")
  lunatest.assert_not_nil(cls, "the class file is generated")
  lunatest.assert_not_nil(cls:find('url      = "videos/kwikplanet.mp4"', 1, true),
    "the generated class carries the asset")
  lunatest.assert_not_nil(S.read(S.app() .. "/video.lua"):find('star_0 = { class= { "video" } }', 1, true),
    "the scene attaches the class")
  lunatest.assert_not_nil(S.read(S.model_path()):find('"star_0"', 1, true),
    "model.lua records the layer")
  lunatest.assert_equal(0, S.cmd("check", "--book", "asset"))
end

function M.test_layer_add_asset_is_the_same_as_linking_afterwards()
  S.reset()
  need_plugin()
  lunatest.assert_equal(0, layer("add", "star_0", "--class", "video",
    "--asset", "kwikplanet.mp4", "--book", "asset", "--pages", "video"))
  local after = S.read(S.model_path())

  -- `asset link` is now a no-op: the add already wrote the same link
  lunatest.assert_equal(0, S.cmd("link", "kwikplanet.mp4", "star_0",
    "--class", "video", "--book", "asset", "--pages", "video"))
  lunatest.assert_equal(after, S.read(S.model_path()))
end

function M.test_layer_add_asset_dry_run_writes_nothing()
  S.reset()
  need_plugin()
  local before = S.read(S.model_path())
  lunatest.assert_equal(0, layer("add", "star_0", "--class", "video",
    "--asset", "kwikplanet.mp4", "--book", "asset", "--pages", "video", "--dry-run"))
  lunatest.assert_equal(before, S.read(S.model_path()))
  lunatest.assert_false(kwik.fs.exists(S.app() .. "/components/video/layers/star_0_video.lua"))
end

function M.test_layer_add_asset_refuses_what_cannot_mean_anything()
  S.reset()
  need_plugin()
  -- no --class
  lunatest.assert_equal(1, layer("add", "zz_0", "--asset", "kwikplanet.mp4",
    "--book", "asset", "--pages", "video"))
  -- an image layer's pixels come from assets/images/<page>/
  lunatest.assert_equal(1, layer("add", "zz_1", "--image", "--class", "video",
    "--asset", "kwikplanet.mp4", "--book", "asset", "--pages", "video"))
  -- a shape has no asset
  lunatest.assert_equal(1, layer("add", "zz_2", "--shape", "new_rectangle",
    "--class", "video", "--asset", "kwikplanet.mp4", "--book", "asset", "--pages", "video"))
  -- an asset nothing matches
  lunatest.assert_equal(3, layer("add", "zz_3", "--class", "video",
    "--asset", "nope.mp4", "--book", "asset", "--pages", "video"))
end

function M.test_layer_add_asset_ignores_a_class_that_names_no_asset()
  S.reset()
  need_plugin()
  local before = S.read(S.model_path())
  lunatest.assert_equal(0, layer("add", "zz_4", "--class", "blink",
    "--asset", "kwikplanet.mp4", "--book", "asset", "--pages", "video"))
  lunatest.assert_equal(before, S.read(S.model_path()),
    "a class with no asset binding leaves model.lua alone")
end

-- ---------------------------------------------------------------------------
-- layer set --asset
-- ---------------------------------------------------------------------------

function M.test_layer_set_asset_repoints_the_class_and_the_link()
  S.reset()
  S.write(S.assets() .. "/videos/other.mp4", "not really a video")
  lunatest.assert_equal(0, layer("set", "rect_0", "--class", "video",
    "--asset", "other.mp4", "--book", "asset", "--pages", "video"))

  local cls = S.read(S.app() .. "/components/video/layers/rect_0_video.lua")
  lunatest.assert_not_nil(cls:find('url      = "videos/other.mp4"', 1, true))
  local src = S.read(S.model_path())
  lunatest.assert_not_nil(src:find('name = "other.mp4"', 1, true), "the new entry is added")
  lunatest.assert_not_nil(src:find('{ page = "video", layers = { "rect_0" } }', 1, true),
    "the link moved to the new entry")
  lunatest.assert_equal(0, S.cmd("check", "--book", "asset"))
end

function M.test_layer_set_asset_may_accompany_key_value_pairs()
  S.reset()
  S.write(S.assets() .. "/videos/other.mp4", "not really a video")
  lunatest.assert_equal(0, layer("set", "rect_0", "--class", "video",
    "--asset", "other.mp4", "loop=false", "--book", "asset", "--pages", "video"))
  local cls = S.read(S.app() .. "/components/video/layers/rect_0_video.lua")
  lunatest.assert_not_nil(cls:find('url      = "videos/other.mp4"', 1, true))
  lunatest.assert_not_nil(cls:find("loop", 1, true), "the key=value pair is applied too")
  lunatest.assert_not_nil(cls:find("false", 1, true))
  lunatest.assert_equal(0, S.cmd("check", "--book", "asset"))
end

function M.test_layer_set_asset_dry_run_writes_nothing()
  S.reset()
  S.write(S.assets() .. "/videos/other.mp4", "not really a video")
  local before = S.read(S.model_path())
  local cls = S.read(S.app() .. "/components/video/layers/rect_0_video.lua")
  lunatest.assert_equal(0, layer("set", "rect_0", "--class", "video",
    "--asset", "other.mp4", "--book", "asset", "--pages", "video", "--dry-run"))
  lunatest.assert_equal(before, S.read(S.model_path()))
  lunatest.assert_equal(cls, S.read(S.app() .. "/components/video/layers/rect_0_video.lua"))
end

function M.test_layer_set_asset_needs_a_class()
  S.reset()
  lunatest.assert_equal(1, layer("set", "rect_0", "--asset", "kwikplanet.mp4",
    "--book", "asset", "--pages", "video"))
end

return M
