--- sync_spec.lua
-- `kwik asset sync` — reconcile model.lua with the code and the files
-- (SPEC.md §23.5, ROADMAP 2.4).
--
-- The reference book is consistent by construction, so a `sync` on it must be a
-- byte-for-byte no-op. The other half edits one thing at a time and asserts the
-- report, the exit code and the repair.

local S = require("asset_support")
local M = {}

S.suite(M)

-- The literal blocks the fixture carries, so a test edits the model by removing
-- a known slice rather than by re-rendering it (which would use the code under
-- test to build the expectation).
local PARTICLES = [[
  particles = {
    {
      name = "air_stars.json",
      path = "particles",
      links = {
        { page = "particles", layers = { "rect_0" } },
      },
    },
  },
]]

local IMAGES = [[
  images = {
    {
      name = "bg.png",
      path = "images/image",
      links = {},
    },
  },
]]

-- cut(text, slice) -> text with `slice` removed (plain find, no pattern escapes)
local function cut(text, slice)
  local s, e = text:find(slice, 1, true)
  lunatest.assert_not_nil(s, "the fixture carries the slice the test removes")
  return text:sub(1, s - 1) .. text:sub(e + 1)
end

-- replace(text, from, to) -> text with the first `from` replaced by `to`
local function replace(text, from, to)
  local s, e = text:find(from, 1, true)
  lunatest.assert_not_nil(s, "the source carries the slice the test edits")
  return text:sub(1, s - 1) .. to .. text:sub(e + 1)
end

local function sync_json(...)
  local argv = { "asset", "sync", "--book", "asset", "--project", S.root }
  for _, a in ipairs({ ... }) do
    argv[#argv + 1] = a
  end
  return S.json(argv)
end

-- ---------------------------------------------------------------------------

function M.test_sync_is_a_byte_for_byte_no_op_on_the_reference_book()
  S.reset()
  local before = S.read(S.model_path())
  local code, obj = sync_json()
  lunatest.assert_equal(0, code)
  lunatest.assert_equal(0, #obj.missing)
  lunatest.assert_equal(0, #obj.broken)
  lunatest.assert_equal(0, #obj.stale)
  lunatest.assert_gte(1, obj.linked)
  lunatest.assert_equal(before, S.read(S.model_path()), "the model is untouched")
end

function M.test_sync_restores_a_removed_entry_and_reproduces_the_fixture()
  S.reset()
  S.write(S.model_path(), cut(S.read(S.model_path()), PARTICLES))

  local code, obj = sync_json()
  lunatest.assert_equal(0, code)
  lunatest.assert_equal(1, #obj.missing)
  lunatest.assert_equal("particles", obj.missing[1].section)
  lunatest.assert_equal("particles/air_stars.json", obj.missing[1].key)
  lunatest.assert_equal("rect_0", obj.missing[1].layer)
  lunatest.assert_equal(S.reference_model(), S.read(S.model_path()),
    "the section is restored at its canonical position")
  lunatest.assert_equal(0, S.cmd("check", "--book", "asset"))
end

function M.test_sync_reports_a_stale_entry_and_prune_drops_it()
  S.reset()
  local cls = S.app() .. "/components/particles/layers/rect_0_particles.lua"
  S.write(cls, replace(S.read(cls), 'filename = "particles/air_stars.json"', 'filename = ""'))
  local before = S.read(S.model_path())

  local code, obj = sync_json()
  lunatest.assert_equal(0, code)
  lunatest.assert_equal(1, #obj.stale)
  lunatest.assert_equal("particles/air_stars.json", obj.stale[1].key)
  lunatest.assert_equal(before, S.read(S.model_path()), "no --prune leaves the entry")

  local prune_code, pruned = sync_json("--prune")
  lunatest.assert_equal(0, prune_code)
  lunatest.assert_equal(1, #pruned.stale)
  lunatest.assert_nil(S.read(S.model_path()):find("air_stars.json", 1, true),
    "prune drops the stale entry")
  lunatest.assert_equal(0, S.cmd("check", "--book", "asset"))
end

function M.test_sync_reports_broken_and_exits_three_until_pruned()
  S.reset()
  local ghost = '  videos = {\n    {\n      name = "ghost.mp4",\n      path = "videos",\n      links = {},\n    },'
  S.write(S.model_path(), replace(S.read(S.model_path()), "  videos = {", ghost))

  local code, obj = sync_json()
  lunatest.assert_equal(3, code, "a broken entry the code does not back is exit 3")
  lunatest.assert_equal(1, #obj.broken)
  lunatest.assert_equal("videos/ghost.mp4", obj.broken[1].key)
  lunatest.assert_not_nil(S.read(S.model_path()):find("ghost.mp4", 1, true),
    "no --prune keeps the entry")

  local prune_code = sync_json("--prune")
  lunatest.assert_equal(0, prune_code)
  lunatest.assert_nil(S.read(S.model_path()):find("ghost.mp4", 1, true))
  lunatest.assert_equal(S.reference_model(), S.read(S.model_path()))
end

function M.test_sync_repopulates_the_registry_sections()
  S.reset()
  -- the images section is gone entirely; sync re-creates it from the files
  S.write(S.model_path(), cut(S.read(S.model_path()), IMAGES))
  local code, obj = sync_json()
  lunatest.assert_equal(0, code)
  lunatest.assert_not_nil(obj.registry.images, "the images section is written")
  lunatest.assert_gte(1, obj.registry.images)
  lunatest.assert_equal(S.reference_model(), S.read(S.model_path()))
end

function M.test_sync_dry_run_writes_nothing()
  S.reset()
  S.write(S.model_path(), cut(S.read(S.model_path()), PARTICLES))
  local before = S.read(S.model_path())

  local code, obj = sync_json("--dry-run")
  lunatest.assert_equal(0, code)
  lunatest.assert_equal(true, obj.dryRun)
  lunatest.assert_equal(1, #obj.missing)
  lunatest.assert_equal(before, S.read(S.model_path()), "dry-run writes nothing")
end

function M.test_sync_refuses_an_unreadable_model()
  S.reset()
  S.write(S.model_path(), "local M = { this is not lua }\nreturn M\n")
  lunatest.assert_equal(3, S.cmd("sync", "--book", "asset"))
end

return M
