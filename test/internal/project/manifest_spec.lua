--- manifest_spec.lua
-- `.kwik/project.json` v1 -> v2 (docs/ci-and-deploy.md §9.6.3 in kwik5-siteground).
--
-- The manifest is committed inside each project's own repository, so **every**
-- project on disk is v1 today and there is no upgrade step a user runs. The
-- migration therefore happens on read, in memory, and the v2 shape is written by
-- the next command that legitimately saves. Two things must hold, and they are
-- what this suite pins:
--
--   1. a v1 file opens, with the pins it actually had — nothing invented, nothing
--      dropped (`exporter.file` is what `kwik update` uses to find the panel it
--      already installed);
--   2. reading never rewrites the file. `kwik run`, `doctor` and `version` must not
--      dirty a tracked file just by looking at it.

local project = require("lib.project")

local M = {}

local function temp_root()
  local base = (kwik.env("TMPDIR") or "/tmp"):gsub("/+$", "")
  local root = string.format("%s/kwik-manifest-%d-%d", base, os.time(), math.random(1, 1000000))
  kwik.fs.mkdir(root .. "/.kwik")
  return root
end

local function write_manifest(root, text)
  kwik.fs.write(root .. "/" .. project.FILE, text)
  return root
end

local function read_raw(root)
  return kwik.fs.read(root .. "/" .. project.FILE)
end

-- A real v1 manifest: the shape `kwik new` wrote until this change, taken from
-- `test/sample-books/.kwik/project.json`.
local V1 = [[
{"cli":"0.1.0","createdAt":"2026-09-29T10:41:47Z",
 "exporter":{"file":"UXP/com.kwiksher.kwik5.exporter_PS.ccx"},
 "manifestVersion":1,
 "plugin":{"source":"kwiksher/kwik5-project-template","tag":"20260518-1743"},
 "project":"sample-books",
 "solar2d":{"log":".kwik/logs/simulator.log","path":"/Applications/Corona/Corona Simulator.app/Contents/MacOS/Corona Simulator"},
 "template":{"commit":"49c3676eb6f970e50e52c219540708e4ba2b407f","ref":"develop",
             "repo":"kwiksher/kwik5-project-template",
             "url":"https://github.com/kwiksher/kwik5-project-template.git"},
 "updatedAt":"2026-09-29T10:41:47Z"}
]]

-- ---------------------------------------------------------------------------
-- migration
-- ---------------------------------------------------------------------------

function M.test_v1_migrates_to_the_channel_pins()
  local root = write_manifest(temp_root(), V1)
  local m = project.load(root)

  lunatest.assert_true(m ~= nil, "a v1 manifest must load")
  lunatest.assert_equal(project.MANIFEST_VERSION, m.manifestVersion)
  lunatest.assert_equal(2, project.MANIFEST_VERSION)

  -- cli: a bare string becomes a pin
  lunatest.assert_equal("table", type(m.cli))
  lunatest.assert_equal("0.1.0", m.cli.version)

  -- plugin: `source` was the template repository, because the template published
  -- the tarball before the split (§9.3)
  lunatest.assert_equal("kwiksher/kwik5-project-template", m.plugin.repo)
  lunatest.assert_equal("20260518-1743", m.plugin.tag)
  lunatest.assert_equal(nil, m.plugin.source)

  -- template: v1 never recorded a tag, so the commit **is** the pin
  lunatest.assert_equal("49c3676eb6f970e50e52c219540708e4ba2b407f", m.template.commit)
  lunatest.assert_equal(nil, m.template.tag)

  kwik.fs.rm_rf(root)
end

function M.test_the_exporter_is_synthesised_and_says_so()
  local root = write_manifest(temp_root(), V1)
  local m = project.load(root)

  -- The `.ccx` really was an asset of that same template release, so the
  -- repository and the tag are known — but nothing verified it, hence `legacy`
  -- and no digest.
  lunatest.assert_equal("kwiksher/kwik5-project-template", m.exporter.repo)
  lunatest.assert_equal("20260518-1743", m.exporter.tag)
  lunatest.assert_equal(true, m.exporter.legacy)
  lunatest.assert_equal(nil, m.exporter.digest)

  -- The installed file must survive: `kwik update` uses it to find the panel
  -- that is already in the project.
  lunatest.assert_equal("UXP/com.kwiksher.kwik5.exporter_PS.ccx", m.exporter.file)

  kwik.fs.rm_rf(root)
end

function M.test_unrelated_keys_are_carried_over()
  local root = write_manifest(temp_root(), V1)
  local m = project.load(root)
  lunatest.assert_equal("sample-books", m.project)
  lunatest.assert_equal("/Applications/Corona/Corona Simulator.app/Contents/MacOS/Corona Simulator",
    m.solar2d.path)
  lunatest.assert_equal("2026-09-29T10:41:47Z", m.createdAt)
  kwik.fs.rm_rf(root)
end

function M.test_the_version_it_came_from_is_visible()
  local root = write_manifest(temp_root(), V1)
  local m = project.load(root)
  lunatest.assert_equal(1, project.was_migrated(m))
  kwik.fs.rm_rf(root)
end

function M.test_a_v2_manifest_is_not_migrated()
  local root = write_manifest(temp_root(),
    '{"manifestVersion":2,"project":"x","cli":{"version":"0.1.0"}}')
  local m = project.load(root)
  lunatest.assert_equal(nil, project.was_migrated(m))
  lunatest.assert_equal("0.1.0", m.cli.version)
  kwik.fs.rm_rf(root)
end

-- A newer CLI wrote it: guessing at fields this one does not understand is how a
-- pin gets lost, so it refuses with a remedy (§13 exit 9).
function M.test_a_newer_manifest_is_refused()
  local root = write_manifest(temp_root(), '{"manifestVersion":9,"project":"future"}')
  local ok, err = pcall(function()
    return project.load(root)
  end)
  lunatest.assert_false(ok, "a manifest from a newer CLI must not be guessed at")
  lunatest.assert_equal(9, err.code)
  lunatest.assert_true(tostring(err.message):find("version 9", 1, true) ~= nil,
    tostring(err.message))
  kwik.fs.rm_rf(root)
end

-- ---------------------------------------------------------------------------
-- reading must not write
-- ---------------------------------------------------------------------------

function M.test_reading_a_v1_project_does_not_rewrite_it()
  local root = write_manifest(temp_root(), V1)
  local before = read_raw(root)

  -- a read-only command, i.e. the ones a person runs all day
  local code = require("cli").main({ "version", root })
  lunatest.assert_equal(0, code)
  lunatest.assert_equal(before, read_raw(root),
    "a read-only command rewrote .kwik/project.json: it must not dirty a tracked file")

  kwik.fs.rm_rf(root)
end

-- ---------------------------------------------------------------------------
-- saving
-- ---------------------------------------------------------------------------

function M.test_save_stamps_the_current_version_and_drops_bookkeeping()
  local root = write_manifest(temp_root(), V1)
  local m = project.load(root)
  project.save(root, m)

  local raw = read_raw(root)
  local saved = kwik.json_decode(raw)

  lunatest.assert_equal(project.MANIFEST_VERSION, saved.manifestVersion)
  -- v2 shape on disk, not just in memory
  lunatest.assert_equal("table", type(saved.cli))
  lunatest.assert_equal(nil, saved.plugin.source)
  lunatest.assert_equal("kwiksher/kwik5-project-template", saved.plugin.repo)
  -- bookkeeping never reaches the file
  lunatest.assert_true(raw:find("__migrated", 1, true) == nil, "internal key leaked: " .. raw)
  lunatest.assert_true(saved.updatedAt ~= nil, "save must stamp updatedAt")

  -- and the file it wrote loads back as current
  local again = project.load(root)
  lunatest.assert_equal(nil, project.was_migrated(again))

  kwik.fs.rm_rf(root)
end

return M
