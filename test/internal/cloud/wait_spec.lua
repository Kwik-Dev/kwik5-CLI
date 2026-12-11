--- wait_spec.lua
-- `kwik cloud wait` — the one command a customer stares at.
--
-- What must hold: the wait shows what the worker says is happening (stage, step k/N), it
-- falls back to the runner's own state when the API has no progress object, it calls a
-- progress object that has stopped moving stalled, and the machine form is NDJSON, one
-- event per poll plus a final `done`.

local S = require("cloud_support")
local cloud = require("lib.cloud")

local M = {}

S.suite(M)

local function iso(seconds_ago)
  local t = os.time() - (seconds_ago or 0)
  return os.date("!%Y-%m-%dT%H:%M:%SZ", t)
end

local function job(over)
  local base = {
    job_id = "job_7",
    state = "queued",
    live_state = "running",
    tool = "cast_render",
    units = 1,
    credits_estimated = 2,
    credits_charged = nil,
    output_url = nil,
    error = nil,
    created_at = iso(24),
    updated_at = iso(1),
    progress = nil,
  }
  for k, v in pairs(over or {}) do base[k] = v end
  return base
end

-- signed_in() + two polls: one running job, then the settled row.
local function two_polls(first)
  S.reset()
  cloud.save({ key = "k1", endpoint = "http://api.test" })
  S.respond(200, first)
  local settled = job({ state = "settled", credits_charged = 2,
    output_url = "https://cdn.test/art/job_7.png" })
  -- nil is not a value in a Lua table constructor, so the API's `null`s are removed here.
  settled.live_state = nil
  settled.progress = nil
  S.respond(200, settled)
end

function M.test_a_render_shows_the_workers_stage_and_step()
  two_polls(job({
    progress = { stage = "rendering", label = "step", done = 14, total = 30, at = iso(1) },
  }))
  local out, code = S.capture({ "cloud", "wait", "job_7", "--interval", "0" })
  lunatest.assert_equal(0, code)
  lunatest.assert_true(out:find("rendering", 1, true) ~= nil, "stage: " .. out)
  lunatest.assert_true(out:find("step 14/30", 1, true) ~= nil, "count: " .. out)
  -- The settled summary goes through `log.ok` (io.stdout), which this harness does not
  -- capture: the assertion that matters here is that one poll printed and the loop ended.
  lunatest.assert_true(out:find("running", 1, true) == nil, "no stale running line: " .. out)
end

function M.test_a_job_without_progress_still_shows_the_runners_state_and_a_clock()
  -- An API before the progress channel, or a worker image from before it: `progress: null`.
  two_polls(job({ progress = nil }))
  local out = S.capture({ "cloud", "wait", "job_7", "--interval", "0" })
  lunatest.assert_true(out:find("running", 1, true) ~= nil, "live state: " .. out)
  lunatest.assert_true(out:find("·", 1, true) == nil, "nothing to count, so no detail: " .. out)
end

function M.test_a_progress_object_that_stopped_is_called_stalled()
  two_polls(job({
    progress = { stage = "rendering", label = "step", done = 9, total = 30, at = iso(96) },
  }))
  local out = S.capture({ "cloud", "wait", "job_7", "--interval", "0" })
  lunatest.assert_true(out:find("no progress", 1, true) ~= nil, "stall: " .. out)
  lunatest.assert_true(out:find("step 9/30", 1, true) ~= nil, "the last known step survives: " .. out)
end

function M.test_warming_has_no_percentage_but_says_it_is_warming()
  -- `total = 0` is "the worker does not know how long this takes", not "nothing happened".
  two_polls(job({ progress = { stage = "warming", label = "pipeline", done = 0, total = 0, at = iso(2) } }))
  local out = S.capture({ "cloud", "wait", "job_7", "--interval", "0" })
  lunatest.assert_true(out:find("warming", 1, true) ~= nil, "stage: " .. out)
  lunatest.assert_true(out:find("pipeline", 1, true) ~= nil, "label: " .. out)
  lunatest.assert_true(out:find("/", 1, true) == nil, "no invented denominator: " .. out)
end

function M.test_json_is_ndjson_progress_then_done()
  two_polls(job({
    progress = { stage = "rendering", label = "step", done = 14, total = 30, at = iso(1) },
  }))
  local out = S.capture({ "cloud", "wait", "job_7", "--interval", "0", "--json" })
  local events = {}
  for line in out:gmatch("[^\n]+") do
    local decoded = kwik.json_decode(line)
    events[#events + 1] = decoded
  end
  lunatest.assert_equal(2, #events)
  lunatest.assert_equal("progress", events[1].event)
  lunatest.assert_equal("rendering", events[1].stage)
  lunatest.assert_equal(14, events[1].done)
  lunatest.assert_equal(30, events[1].total)
  lunatest.assert_equal("done", events[2].event)
  lunatest.assert_equal("settled", events[2].state)
end

return M
