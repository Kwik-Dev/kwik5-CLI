--- check_spec.lua
-- `kwik asset check` — the read-only health report (SPEC.md §23.3, §23.7).
--
-- The strongest single assertion is the reference book: it is consistent by
-- construction, so a finding on it is a CLI bug. The second half builds a
-- deliberately broken book — one of each finding kind — and asserts the report
-- and the exit code, plus that nothing was written.

local S = require("asset_support")
local M = {}

S.suite(M)

-- ---------------------------------------------------------------------------
-- the reference book is clean
-- ---------------------------------------------------------------------------

function M.test_the_reference_book_is_clean()
  S.reset()
  local code, obj = S.json({ "asset", "check", "--project", S.root })
  lunatest.assert_equal(0, code)
  lunatest.assert_equal(true, obj.clean)
  lunatest.assert_equal(0, #obj.findings)
  for _, kind in ipairs({ "bad-entry", "broken", "dangling", "duplicate", "stale", "unlinked" }) do
    lunatest.assert_equal(0, obj.counts[kind])
  end
  -- the reference pins the Q2 contract, so the editor must not be flagged
  lunatest.assert_equal(false, obj.editorCanWriteModel)
end

function M.test_the_clean_book_exits_zero_on_the_text_output()
  S.reset()
  lunatest.assert_equal(0, S.cmd("check"))
end

function M.test_check_never_writes_even_when_it_finds_what_it_reports()
  S.reset()
  local before = S.read(S.model_path())
  S.cmd("check")
  lunatest.assert_equal(before, S.read(S.model_path()))
end

-- ---------------------------------------------------------------------------
-- a deliberately broken book
-- ---------------------------------------------------------------------------

-- One of each finding kind (SPEC.md §23.3):
--   broken     a `videos/gone.mp4` an entry names but the book does not have
--   dangling   a link to page `nope`
--   duplicate  `gone.mp4` recorded twice
--   bad-entry  an empty name, and a `www` entry outside `assets/www/`
--   stale      entries no class names
--   unlinked   the class names `videos/missing.mp4`, which has no entry
local BROKEN_MODEL = [[local M = {
  videos = {
    {
      name = "gone.mp4",
      path = "videos",
      links = {
        { page = "nope", layers = { "rect_0" } },
      },
    },
    { name = "gone.mp4", path = "videos", links = {} },
    { name = "", path = "videos", links = {} },
  },
  particles = {
    { name = "unused.json", path = "particles", links = {} },
  },
  www = {
    { name = "x.html", path = "pages", links = {} },
  },
}
return M
]]

local BROKEN_SCENE = [[local sceneName = ...
--
local scene = require('controller.scene').new(sceneName, {
    components = {
      layers = { { rect_0 = { class= { "video" } } } },
      audios = { },
      groups = { },
      timers = { },
      variables = { },
      page = { }
    },
    commands = { },
    onInit = function(scene) print("onInit") end
})
--
return scene
]]

local BROKEN_CLASS = [[local parent,root, M = newModule(...)

local M = {
  properties = {
    target = "rect_0",
    url    = "videos/missing.mp4",
  },
}
--
return require("components.kwik.layer_video").set(M)
]]

local function build_broken()
  local app = S.app("broken")
  S.write(app .. "/index.lua", 'local scenes = {\n  "page1",\n}\nreturn scenes\n')
  S.write(app .. "/page1.lua", BROKEN_SCENE)
  S.write(app .. "/components/page1/layers/rect_0_video.lua", BROKEN_CLASS)
  S.write(app .. "/assets/model.lua", BROKEN_MODEL)
end

function M.test_a_broken_book_reports_every_kind_and_exits_3()
  S.reset()
  build_broken()

  local code, obj = S.json({ "asset", "check", "broken", "--project", S.root })
  lunatest.assert_equal(3, code)
  lunatest.assert_equal(false, obj.clean)
  lunatest.assert_equal(4, obj.counts.broken)      -- gone.mp4 ×2, unused.json, x.html
  lunatest.assert_equal(1, obj.counts.dangling)    -- page `nope`
  lunatest.assert_equal(1, obj.counts.duplicate)   -- gone.mp4 twice
  lunatest.assert_equal(2, obj.counts["bad-entry"]) -- the empty name, the www entry
  lunatest.assert_equal(4, obj.counts.stale)       -- gone.mp4 ×2, unused.json, x.html
  lunatest.assert_equal(1, obj.counts.unlinked)    -- videos/missing.mp4

  -- the unlinked finding names the code that wanted the entry
  local unlinked
  for _, f in ipairs(obj.findings) do
    if f.kind == "unlinked" then
      unlinked = f
    end
  end
  lunatest.assert_equal("videos/missing.mp4", unlinked.key)
  lunatest.assert_equal("page1", unlinked.page)
  lunatest.assert_equal("rect_0", unlinked.layer)
end

function M.test_a_broken_book_is_exit_3_and_writes_nothing()
  S.reset()
  build_broken()
  local before = S.read(S.app("broken") .. "/assets/model.lua")
  lunatest.assert_equal(3, S.cmd("check", "broken"))
  lunatest.assert_equal(before, S.read(S.app("broken") .. "/assets/model.lua"))
end

-- ---------------------------------------------------------------------------

function M.test_outside_a_project_is_exit_9()
  S.reset()
  lunatest.assert_equal(9, S.run({ "asset", "check", "--project", S.root .. "/nope" }))
end

function M.test_a_missing_book_is_exit_3()
  S.reset()
  lunatest.assert_equal(3, S.cmd("check", "no-such-book"))
end

return M
