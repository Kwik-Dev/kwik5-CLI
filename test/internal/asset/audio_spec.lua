--- audio_spec.lua
-- `kwik asset link`/`unlink --class audio` — the page-level audio component
-- (SPEC.md §23.4). Audio has no layer: it writes
-- `components/<page>/audios/<type>/<name>.lua`, appends the name to the scene's
-- `components.audios.<type>`, and adds a `{ page = … }` link to `model.lua`'s
-- `audios`. Generation needs the plugin templates, so those tests skip without
-- a plugin source.

local S = require("asset_support")
local M = {}

S.suite(M)

local THUNDER = "/components/audio/audios/short/Thunder.lua"

-- ---------------------------------------------------------------------------
-- link
-- ---------------------------------------------------------------------------

function M.test_link_creates_the_component_scene_and_model_link()
  S.reset()
  if not S.install_plugin() then
    lunatest.skip("no plugin template source available (set KWIK_SAMPLE_BOOKS)")
  end

  local code = S.cmd("link", "Thunder.wav", "--class", "audio", "--type", "short",
    "--page", "video", "--book", "asset")
  lunatest.assert_equal(0, code)

  local component = S.read(S.app() .. "/components/video/audios/short/Thunder.lua")
  lunatest.assert_not_nil(component, "the component is generated")
  lunatest.assert_not_nil(component:find('filename = "Thunder.wav"', 1, true))
  lunatest.assert_not_nil(component:find('folder   = "short"', 1, true))
  -- `type` is the component's own field, not the short/long/sync subclass
  lunatest.assert_not_nil(component:find('type     = ""', 1, true))

  lunatest.assert_not_nil(S.read(S.scene_path("video")):find('audios = { short = { "Thunder" } }', 1, true),
    "the scene lists the component")
  lunatest.assert_not_nil(S.read(S.model_path()):find('{ page = "video" },', 1, true),
    "the model has the page link")

  lunatest.assert_equal(0, S.cmd("check", "--book", "asset"))
end

function M.test_link_keeps_a_sync_language_folder()
  S.reset()
  if not S.install_plugin() then
    lunatest.skip("no plugin template source available (set KWIK_SAMPLE_BOOKS)")
  end
  S.write(S.assets() .. "/audios/sync/en/hello.mp3", "x")

  lunatest.assert_equal(0, S.cmd("link", "hello.mp3", "--class", "audio", "--type", "sync",
    "--page", "sync", "--book", "asset"))

  local component = S.read(S.app() .. "/components/sync/audios/sync/hello.lua")
  lunatest.assert_not_nil(component:find('filename = "hello.mp3"', 1, true))
  lunatest.assert_not_nil(component:find('folder   = "sync/en"', 1, true))
  lunatest.assert_not_nil(S.read(S.model_path()):find('path = "audios/sync/en"', 1, true))
  lunatest.assert_equal(0, S.cmd("check", "--book", "asset"))
end

function M.test_re_link_does_not_rewrite_the_component()
  S.reset()
  local model = S.read(S.model_path())
  local scene = S.read(S.scene_path("audio"))
  local component = S.read(S.app() .. THUNDER)

  -- already linked, and the component is hand-authored: a re-link must be a
  -- byte-for-byte no-op (edit in place, not regenerate)
  lunatest.assert_equal(0, S.cmd("link", "Thunder.wav", "--class", "audio", "--type", "short",
    "--page", "audio", "--book", "asset"))
  lunatest.assert_equal(model, S.read(S.model_path()))
  lunatest.assert_equal(scene, S.read(S.scene_path("audio")))
  lunatest.assert_equal(component, S.read(S.app() .. THUNDER))
  lunatest.assert_equal(0, S.cmd("check", "--book", "asset"))
end

-- ---------------------------------------------------------------------------
-- unlink
-- ---------------------------------------------------------------------------

function M.test_unlink_clears_the_component_and_drops_the_link()
  S.reset()
  lunatest.assert_equal(0, S.cmd("unlink", "Thunder.wav", "--class", "audio",
    "--page", "audio", "--book", "asset"))

  local component = S.read(S.app() .. THUNDER)
  lunatest.assert_not_nil(component:find('filename = ""', 1, true), "filename cleared")
  lunatest.assert_not_nil(component:find('folder   = ""', 1, true), "folder cleared")
  -- the component stays attached in the scene, like a layer class
  lunatest.assert_not_nil(S.read(S.scene_path("audio")):find('short={ "Thunder" }', 1, true))

  local model = S.read(S.model_path())
  lunatest.assert_nil(model:find('name = "Thunder.wav"', 1, true),
    "the entry is dropped at its last link")
  -- the other audio file keeps its page link
  lunatest.assert_not_nil(model:find('name = "Gentle-Rain.mp3"', 1, true))
  lunatest.assert_equal(0, S.cmd("check", "--book", "asset"))
end

-- ---------------------------------------------------------------------------
-- refusals (SPEC.md §23.4/§23.7: 1 usage, 3 conflict)
-- ---------------------------------------------------------------------------

function M.test_link_refuses_a_layer()
  S.reset()
  lunatest.assert_equal(1, S.cmd("link", "Thunder.wav", "somelayer", "--class", "audio",
    "--page", "audio", "--book", "asset"))
end

function M.test_link_requires_a_page()
  S.reset()
  lunatest.assert_equal(1, S.cmd("link", "Thunder.wav", "--class", "audio",
    "--book", "asset"))
end

function M.test_link_refuses_an_unknown_type()
  S.reset()
  lunatest.assert_equal(1, S.cmd("link", "Thunder.wav", "--class", "audio", "--type", "bogus",
    "--page", "audio", "--book", "asset"))
end

function M.test_link_refuses_a_type_that_does_not_match_the_folder()
  S.reset()
  lunatest.assert_equal(3, S.cmd("link", "Thunder.wav", "--class", "audio", "--type", "long",
    "--page", "audio", "--book", "asset"))
end

function M.test_link_refuses_a_non_audio_asset()
  S.reset()
  lunatest.assert_equal(3, S.cmd("link", "kwikplanet.mp4", "--class", "audio",
    "--page", "audio", "--book", "asset"))
end

return M
