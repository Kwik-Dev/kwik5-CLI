--- plan_spec.lua
-- `release.plan()` — the four-channel table `kwik update --check` prints
-- (docs/ci-and-deploy.md §9.6.4 step 2, §9.6.6, §9.6.7 in kwik5-siteground).
--
-- The resolver is injected, so nothing here touches the network: what is being
-- pinned is the *comparison*, and the exit code it produces. That code is a
-- contract (`--check` is 0 keep / 1 would change / 4 cannot tell), so the
-- difference between "the channel published nothing" and "the API could not
-- answer" has to survive — the first is a state, the second is a failure to
-- answer at all.

local release = require("lib.release")

local M = {}

-- A v2 project whose four pins all agree with what the channels would report.
local function manifest(pins)
  return pins
end

local function resolver(table_of)
  return function(channel)
    local answer = table_of[channel]
    if answer == nil then
      return nil, "the latest release of " .. channel .. " does not exist", 5
    end
    if answer.unreachable then
      return nil, "cannot reach the GitHub API", 4
    end
    return { tag = answer.tag, digest = answer.digest, has_asset = answer.tag ~= nil }
  end
end

local ALL_KEEP = {
  cli = { tag = "v0.1.0" },
  template = { tag = "20260518-1743" },
  plugin = { tag = "20260518-1743", digest = "aa" },
  exporter = { tag = "v0.1.0", digest = "bb" },
}

local PINS = {
  manifestVersion = 2,
  cli = { version = "0.1.0" },
  template = { repo = "r", commit = "49c3676eb6f970e50e52c219540708e4ba2b407f", tag = "20260518-1743" },
  plugin = { repo = "r", tag = "20260518-1743", digest = "aa" },
  exporter = { repo = "r", tag = "v0.1.0", digest = "bb" },
}

local function row_of(rows, channel)
  for _, row in ipairs(rows) do
    if row.channel == channel then
      return row
    end
  end
  return nil
end

function M.test_everything_agreeing_is_exit_zero()
  local rows, worst = release.plan(PINS, { resolve = resolver(ALL_KEEP) })
  lunatest.assert_equal(4, #rows)
  lunatest.assert_equal(0, worst)
  for _, row in ipairs(rows) do
    lunatest.assert_equal("keep", row.action, row.channel .. " should keep")
  end
end

function M.test_a_newer_plugin_is_one_change()
  local answer = {}
  for k, v in pairs(ALL_KEEP) do answer[k] = v end
  answer.plugin = { tag = "20261127-1200", digest = "cc" }

  local rows, worst, counts = release.plan(PINS, { resolve = resolver(answer) })
  lunatest.assert_equal(1, worst)
  lunatest.assert_equal(1, counts.changed)
  local row = row_of(rows, "plugin")
  lunatest.assert_equal("update", row.action)
  lunatest.assert_equal("20261127-1200", row.available)
  lunatest.assert_equal("cc", row.digest)
end

-- ISSUES #23: the same tag with a different digest is a change, because the asset
-- was re-uploaded. Comparing tags alone would call that "keep" and never notice.
function M.test_a_reuploaded_asset_under_the_same_tag_is_a_change()
  local answer = {}
  for k, v in pairs(ALL_KEEP) do answer[k] = v end
  answer.plugin = { tag = "20260518-1743", digest = "dd" }

  local rows, worst = release.plan(PINS, { resolve = resolver(answer) })
  lunatest.assert_equal("update", row_of(rows, "plugin").action)
  lunatest.assert_equal(1, worst)
end

-- A channel with no published release is a state, not an outage.
function M.test_an_unpublished_channel_is_not_an_outage()
  local answer = {}
  for k, v in pairs(ALL_KEEP) do answer[k] = v end
  answer.cli = nil                       -- 404 from the resolver

  local rows, worst, counts = release.plan(PINS, { resolve = resolver(answer) })
  local row = row_of(rows, "cli")
  lunatest.assert_equal("unknown", row.action)
  lunatest.assert_equal("not published", row.reason)
  lunatest.assert_equal(0, worst, "a 404 must not fail --check")
  lunatest.assert_equal(1, counts.unknown)
end

-- ... but an API that cannot answer is exactly what exit 4 is for.
function M.test_an_unreachable_channel_is_exit_four()
  local answer = {}
  for k, v in pairs(ALL_KEEP) do answer[k] = v end
  answer.plugin = { unreachable = true }

  local rows, worst = release.plan(PINS, { resolve = resolver(answer) })
  lunatest.assert_equal("unreachable", row_of(rows, "plugin").reason)
  lunatest.assert_equal(4, worst)
end

-- A channel the project has no pin for at all: a migrated v1 project has no
-- exporter pin until an update fills one in.
function M.test_an_unpinned_channel_is_record()
  local pins = {}
  for k, v in pairs(PINS) do pins[k] = v end
  pins.exporter = nil

  local rows = release.plan(pins, { resolve = resolver(ALL_KEEP) })
  lunatest.assert_equal("record", row_of(rows, "exporter").action)
  lunatest.assert_equal("not pinned", row_of(rows, "exporter").note)
end

function M.test_only_narrows_the_table()
  local rows = release.plan(PINS, { resolve = resolver(ALL_KEEP), only = "plugin" })
  lunatest.assert_equal(1, #rows)
  lunatest.assert_equal("plugin", rows[1].channel)
end

function M.test_the_four_channels_are_always_in_the_same_order()
  local rows = release.plan(PINS, { resolve = resolver(ALL_KEEP) })
  for index, name in ipairs(release.CHANNEL_ORDER) do
    lunatest.assert_equal(name, rows[index].channel)
  end
end

return M
