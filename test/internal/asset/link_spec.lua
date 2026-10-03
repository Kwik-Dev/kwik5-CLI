--- link_spec.lua
-- `kwik asset link` / `unlink` — the writers (SPEC.md §23.4–§23.5, ROADMAP 2.3).
--
-- The reference book is the desired final shape, so the strongest assertion is
-- that a link/unlink round trip reproduces it, and that `check` stays green.
-- Tests that regenerate a deleted class file need the plugin's templates; they
-- skip when no plugin tree is available.

local S = require("asset_support")
local M = {}

S.suite(M)

local VIDEO_CLASS = "/components/video/layers/rect_0_video.lua"

-- ---------------------------------------------------------------------------
-- link: the model, the class file, the scene
-- ---------------------------------------------------------------------------

function M.test_link_restores_a_deleted_class_and_link()
  S.reset()
  if not S.install_plugin() then
    lunatest.skip("no plugin template source available (set KWIK_SAMPLE_BOOKS)")
  end
  local before = S.read(S.model_path())
  S.rm(S.app() .. VIDEO_CLASS)

  local code = S.cmd("link", "kwikplanet.mp4", "rect_0",
    "--class", "video", "--book", "asset", "--pages", "video")
  lunatest.assert_equal(0, code)

  local src = S.read(S.app() .. VIDEO_CLASS)
  lunatest.assert_not_nil(src, "the class file is generated")
  lunatest.assert_not_nil(src:find('url      = "videos/kwikplanet.mp4"', 1, true),
    "the url is filled")
  lunatest.assert_equal(before, S.read(S.model_path()),
    "an already-linked asset leaves the model byte-identical")
  lunatest.assert_equal(0, S.cmd("check", "--book", "asset"))
end

function M.test_link_is_idempotent()
  S.reset()
  local before = S.read(S.model_path())
  lunatest.assert_equal(0, S.cmd("link", "kwikplanet.mp4", "ellipse_0",
    "--class", "video", "--book", "asset", "--pages", "video"))
  lunatest.assert_equal(before, S.read(S.model_path()))
  lunatest.assert_equal(0, S.cmd("check", "--book", "asset"))
end

function M.test_link_moves_a_layer_to_a_new_entry()
  S.reset()
  S.write(S.assets() .. "/videos/other.mp4", "not really a video")
  lunatest.assert_equal(0, S.cmd("link", "other.mp4", "rect_0",
    "--class", "video", "--book", "asset", "--pages", "video"))

  local src = S.read(S.model_path())
  lunatest.assert_not_nil(src:find('name = "other.mp4"', 1, true), "the new entry is there")
  lunatest.assert_not_nil(src:find('links = {\n        { page = "video", layers = { "rect_0" } },',
    1, true), "rect_0 moved to the new entry")
  lunatest.assert_not_nil(src:find('links = {\n        { page = "video", layers = { "ellipse_0" } },',
    1, true), "rect_0 left the old entry")
  -- the untouched sections survive byte-for-byte (the writer splices sections)
  lunatest.assert_not_nil(src:find('name = "alphabet.mp3"', 1, true))
  lunatest.assert_equal(0, S.cmd("check", "--book", "asset"))
end

function M.test_link_dry_run_writes_nothing()
  S.reset()
  local before = S.read(S.model_path())
  local code, obj = S.json({ "asset", "link", "kwikplanet.mp4", "ellipse_0",
    "--class", "video", "--book", "asset", "--pages", "video",
    "--dry-run", "--project", S.root })
  lunatest.assert_equal(0, code)
  lunatest.assert_equal(true, obj.dryRun)
  lunatest.assert_equal(before, S.read(S.model_path()))
end

-- ---------------------------------------------------------------------------
-- link: refusals
-- ---------------------------------------------------------------------------

function M.test_link_requires_a_known_class()
  S.reset()
  lunatest.assert_equal(3, S.cmd("link", "kwikplanet.mp4", "rect_0",
    "--class", "nope", "--book", "asset", "--pages", "video"))
end

function M.test_link_requires_the_layer_in_the_page()
  S.reset()
  lunatest.assert_equal(3, S.cmd("link", "kwikplanet.mp4", "ghost",
    "--class", "video", "--book", "asset", "--pages", "video"))
end

function M.test_link_rejects_an_ambiguous_bare_name()
  S.reset()
  S.write(S.assets() .. "/videos/a/clip.mp4", "a")
  S.write(S.assets() .. "/videos/b/clip.mp4", "b")
  lunatest.assert_equal(3, S.cmd("link", "clip.mp4", "rect_0",
    "--class", "video", "--book", "asset", "--pages", "video"))
end

-- ---------------------------------------------------------------------------
-- unlink
-- ---------------------------------------------------------------------------

function M.test_unlink_removes_one_layer_link_and_clears_the_property()
  S.reset()
  lunatest.assert_equal(0, S.cmd("unlink", "kwikplanet.mp4", "rect_0",
    "--class", "video", "--book", "asset", "--pages", "video"))

  local src = S.read(S.model_path())
  lunatest.assert_not_nil(src:find('name = "kwikplanet.mp4"', 1, true), "the entry stays")
  lunatest.assert_not_nil(src:find('{ page = "video", layers = { "ellipse_0" } }', 1, true),
    "the other layer's link stays")
  lunatest.assert_nil(src:find('{ page = "video", layers = { "rect_0", "ellipse_0" } }', 1, true),
    "rect_0 is gone from the kwikplanet link")

  local class = S.read(S.app() .. VIDEO_CLASS)
  lunatest.assert_not_nil(class:find('url      = ""', 1, true), "the url is cleared")
  lunatest.assert_equal(0, S.cmd("check", "--book", "asset"))
end

function M.test_unlink_drops_the_entry_when_the_last_link_goes()
  S.reset()
  lunatest.assert_equal(0, S.cmd("unlink", "kwikplanet.mp4", "rect_0",
    "--class", "video", "--book", "asset", "--pages", "video"))
  lunatest.assert_equal(0, S.cmd("unlink", "kwikplanet.mp4", "ellipse_0",
    "--class", "video", "--book", "asset", "--pages", "video"))

  local src = S.read(S.model_path())
  lunatest.assert_nil(src:find('name = "kwikplanet.mp4"', 1, true), "the entry is dropped")
  lunatest.assert_equal(0, S.cmd("check", "--book", "asset"))
end

function M.test_unlink_is_all_or_nothing_when_the_entry_is_missing()
  S.reset()
  local before = S.read(S.model_path())
  lunatest.assert_equal(3, S.cmd("unlink", "kwikplanet.mp4", "rect_0",
    "--class", "video", "--book", "asset", "--pages", "no_such_page"))
  lunatest.assert_equal(before, S.read(S.model_path()))
end

return M
