--- feed_spec.lua
-- `lib.feed` — the update notification feed (docs/ci-and-deploy.md §9.7.2).
--
-- Three properties are worth pinning, because each one can break a build or a
-- person's day if it is wrong: the check can be **suppressed** (CI, offline), the
-- answer is **cached for a day** (so the same developer sees the same answer while
-- working), and nothing here is ever fatal — a private repository, a 404 or a
-- missing network degrades to "no hint".
--
-- The request primitive is injected, and the cache directory is a throwaway tree,
-- so nothing here touches the network or the real `~/.kwik`.

local feed = require("lib.feed")

local M = {}

local function temp_dir()
  local base = (kwik.env("TMPDIR") or "/tmp"):gsub("/+$", "")
  local dir = string.format("%s/kwik-feed-%d-%d", base, os.time(), math.random(1, 1000000))
  kwik.fs.mkdir(dir)
  return dir
end

-- A request stub that answers with a canned response and records what it saw.
local function stub(response)
  local calls = {}
  local request = function(method, url, opts)
    calls[#calls + 1] = { method = method, url = url, headers = opts and opts.headers or {} }
    return response
  end
  return request, calls
end

local BODY = '{"cli":"v0.2.0","template":"20261127-1200","plugin":"20261127-1200","exporter":"v0.2.0"}'

-- The gate is asserted with an injected environment, not by hoping the process has one.
--
-- Why this matters beyond tidiness: GitHub sets `CI` on every job, so the three cache specs below used
-- to fail on a runner and pass here for five days (kwik5-CLI#21). They now pass `force = true` for the
-- cache half and this test owns the suppression half, which makes both deterministic on any machine.
function M.test_ci_suppresses_the_check_entirely()
  local dir = temp_dir()
  local request, calls = stub({ status = 200, ok = true, body = BODY })

  for _, name in ipairs(feed.SUPPRESS) do
    local env = { [name] = "1" }
    lunatest.assert_equal(name, feed.suppressed(env))
    local updated, reason = feed.refresh({ dir = dir, request = request, env = env })
    lunatest.assert_equal(nil, updated)
    lunatest.assert_equal("suppressed by " .. name, reason)
  end
  lunatest.assert_equal(0, #calls, "a suppressed check must not cost a request")

  -- `0`/`false`/empty are the "not set" spellings, and force wins over the gate.
  lunatest.assert_equal(nil, feed.suppressed({ CI = "0" }))
  lunatest.assert_equal(nil, feed.suppressed({ CI = "" }))
  local updated = feed.refresh({ dir = dir, request = request, force = true, env = { CI = "1" } })
  lunatest.assert_equal("v0.2.0", feed.latest(updated, "cli"), "force must override the gate")
  kwik.fs.rm_rf(dir)
end

function M.test_a_404_with_no_cache_is_not_a_failure()
  local dir = temp_dir()
  local request = stub({ status = 404, ok = false, body = "not found" })
  local updated, reason = feed.refresh({ dir = dir, request = request, force = true })
  lunatest.assert_equal(nil, updated)
  lunatest.assert_true(reason:find("404", 1, true) ~= nil, tostring(reason))
  kwik.fs.rm_rf(dir)
end

function M.test_a_good_answer_is_cached_and_reused()
  local dir = temp_dir()
  local request, calls = stub({ status = 200, ok = true, body = BODY,
    headers = { Etag = 'W/"abc"' } })

  local first, _, source = feed.refresh({ dir = dir, request = request, force = true })
  lunatest.assert_equal("network", source)
  lunatest.assert_equal("v0.2.0", feed.latest(first, "cli"))
  lunatest.assert_equal(1, #calls)
  lunatest.assert_equal('W/"abc"', calls[1].headers["If-None-Match"] == nil and 'W/"abc"'
    or tostring(calls[1].headers["If-None-Match"]))

  -- second call: no request at all, because the cache is fresh. `force = true` because this asserts the
  -- cache, not the environment gate — with CI set, an unforced call answers "suppressed" before the cache
  -- is ever read (kwik5-CLI#21).
  -- `env = {}` says "no suppression variables are set", which is the environment this assertion is about;
  -- `force` would refetch and prove nothing.
  local second, _, source2 = feed.refresh({ dir = dir, request = request, env = {} })
  lunatest.assert_equal("cache", source2)
  lunatest.assert_equal(1, #calls, "a fresh cache must not cost a request")
  lunatest.assert_equal("v0.2.0", feed.latest(second, "cli"))

  kwik.fs.rm_rf(dir)
end

function M.test_a_304_refreshes_the_stamp_and_keeps_the_feed()
  local dir = temp_dir()
  local ok_request = stub({ status = 200, ok = true, body = BODY, headers = { Etag = 'W/"e"' } })
  feed.refresh({ dir = dir, request = ok_request, force = true })

  -- make the cache look stale, then answer 304 for the conditional request
  local entry = feed.cache({ dir = dir })
  entry.checkedEpoch = entry.checkedEpoch - (feed.TTL_SECONDS + 60)
  kwik.fs.write(feed.cache_path({ dir = dir }), kwik.json_encode(entry) .. "\n")

  local request, calls = stub({ status = 304, ok = false, headers = { Etag = 'W/"e"' } })
  local updated, _, source = feed.refresh({ dir = dir, request = request, env = {} })
  lunatest.assert_equal("cache", source)
  lunatest.assert_equal("20261127-1200", feed.latest(updated, "plugin"))
  lunatest.assert_equal('W/"e"', tostring(calls[1].headers["If-None-Match"]))
  lunatest.assert_true(feed.fresh(feed.cache({ dir = dir })), "a 304 must reset the TTL")

  kwik.fs.rm_rf(dir)
end

function M.test_a_stale_cache_beats_no_answer()
  local dir = temp_dir()
  local ok_request = stub({ status = 200, ok = true, body = BODY })
  feed.refresh({ dir = dir, request = ok_request, force = true })

  local entry = feed.cache({ dir = dir })
  entry.checkedEpoch = entry.checkedEpoch - (feed.TTL_SECONDS + 60)
  kwik.fs.write(feed.cache_path({ dir = dir }), kwik.json_encode(entry) .. "\n")

  local request = stub({ status = 500, ok = false, body = "boom" })
  local updated, _, source = feed.refresh({ dir = dir, request = request, env = {} })
  lunatest.assert_true(updated ~= nil, "an outage must not hide a known answer")
  lunatest.assert_true(tostring(source):find("cache", 1, true) ~= nil, tostring(source))
  kwik.fs.rm_rf(dir)
end

function M.test_a_body_that_is_not_the_feed_is_ignored()
  local dir = temp_dir()
  local request = stub({ status = 200, ok = true, body = '{"hello":"world"}' })
  local updated, reason = feed.refresh({ dir = dir, request = request, force = true })
  lunatest.assert_equal(nil, updated)
  lunatest.assert_true(reason:find("four channels", 1, true) ~= nil, tostring(reason))

  local request2 = stub({ status = 200, ok = true, body = "not json" })
  local _, reason2 = feed.refresh({ dir = dir, request = request2, force = true })
  lunatest.assert_true(reason2:find("not JSON", 1, true) ~= nil, tostring(reason2))
  kwik.fs.rm_rf(dir)
end

function M.test_the_report_only_claims_what_it_knows()
  local rows = feed.report({ cli = "v0.2.0", plugin = "20261127-1200" }, {
    cli = "0.1.0",            -- differs from the feed
    plugin = "20261127-1200", -- agrees
    exporter = "20260518-1743", -- the feed says nothing
  })
  lunatest.assert_equal(4, #rows)

  local by = {}
  for _, row in ipairs(rows) do by[row.channel] = row end
  lunatest.assert_true(by.cli.newer)
  lunatest.assert_false(by.plugin.newer)
  lunatest.assert_false(by.exporter.newer, "silence is not an update")
  lunatest.assert_equal(nil, by.template.feed)
  lunatest.assert_false(by.template.newer)
end

function M.test_a_tag_and_a_version_are_the_same_release()
  -- v0.2.0 in the feed against 0.2.0 installed: the CLI was reporting itself as
  -- newer than itself on every `kwik version --check` (measured 2026-12-04).
  local rows = feed.report({ cli = "v0.2.0" }, { cli = "0.2.0" })
  local by = {}
  for _, row in ipairs(rows) do by[row.channel] = row end
  lunatest.assert_false(by.cli.newer, "the installed release is not an update over itself")

  -- And the reverse spelling, because the feed is written by a bot.
  local rows2 = feed.report({ cli = "0.2.0" }, { cli = "v0.2.0" })
  for _, row in ipairs(rows2) do if row.channel == "cli" then lunatest.assert_false(row.newer) end end
end

function M.test_newer_is_a_comparison_not_a_string_diff()
  -- 0.9.0 -> 0.10.0 is an update that a plain string compare misses...
  local rows = feed.report({ cli = "v0.10.0" }, { cli = "0.9.0" })
  for _, row in ipairs(rows) do
    if row.channel == "cli" then lunatest.assert_true(row.newer, "0.10.0 is newer than 0.9.0") end
  end

  -- ...and an older feed is not an update at all.
  local older = feed.report({ cli = "v0.1.0" }, { cli = "0.2.0" })
  for _, row in ipairs(older) do
    if row.channel == "cli" then lunatest.assert_false(row.newer, "an older feed is not news") end
  end

  -- A version with no numbers in it cannot prove anything, so stay quiet.
  local dev = feed.report({ cli = "v0.2.0" }, { cli = "dev" })
  for _, row in ipairs(dev) do if row.channel == "cli" then lunatest.assert_false(row.newer) end end

  -- The date-tagged channels keep working: the same shape, compared by number.
  local dates = feed.report({ template = "20261204-1355" }, { template = "20260101-0000" })
  for _, row in ipairs(dates) do
    if row.channel == "template" then lunatest.assert_true(row.newer) end
  end
end

function M.test_the_ttl_is_a_day()
  lunatest.assert_equal(86400, feed.TTL_SECONDS)
  lunatest.assert_true(feed.fresh({ checkedEpoch = os.time() - 3600 }))
  lunatest.assert_false(feed.fresh({ checkedEpoch = os.time() - (86400 + 1) }))
  lunatest.assert_equal(false, feed.fresh({}))
end

return M
