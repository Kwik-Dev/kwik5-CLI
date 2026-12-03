--- doctor_spec.lua
-- `kwik doctor` must answer "can I use the cloud?", not only "is the project well-formed".
--
-- The failure this pins: a person with no key ran `render`, got exit 3, ran `doctor` — and doctor said
-- "no problems found". It reported a healthy *local* install, which was true and useless. The check is
-- therefore asserted on three properties, each of which is a way to get it wrong again:
--
--   1. a missing key is a **warn**, never a fail — local generation is first-class (D14), so a healthy
--      local setup keeps exiting 0 and doctor stays useful to everyone who never touches the cloud;
--   2. the endpoint is reported when signed in, because a sandbox (beta) key against the production
--      Worker answers 401 "that key is not a licence key" about a perfectly good key;
--   3. the key itself never appears in the report — the fingerprint is the only form it may take.

local cloud = require("lib.cloud")
local doctor = require("commands.doctor")

local M = {}

local KEY = "polar_oat_0123456789abcdef"

local function joined(status, message, notes)
  local parts = { tostring(status), tostring(message) }
  for _, line in ipairs(notes or {}) do
    parts[#parts + 1] = tostring(line)
  end
  return table.concat(parts, "\n")
end

function M.test_no_key_is_a_warning_with_a_next_step()
  local status, message, notes = doctor.cloud_check(function() return nil end)
  lunatest.assert_equal("warn", status)
  lunatest.assert_true(message:find("not signed in", 1, true) ~= nil, message)
  -- Named, because doctor prints a check's name only in --json: "signed in as …" does not say to what.
  lunatest.assert_true(message:find("Kwik Cloud", 1, true) ~= nil, message)

  local text = joined(status, message, notes)
  lunatest.assert_true(text:find("beta-signup", 1, true) ~= nil, "a seat must be discoverable from doctor")
  lunatest.assert_true(text:find("kwik cloud login", 1, true) ~= nil, "and so must the command")
end

function M.test_signed_in_reports_the_fingerprint_and_the_endpoint()
  local status, message, notes = doctor.cloud_check(function()
    return { key = KEY, endpoint = "https://kwik5-cloud-api-stage.kwiksher.workers.dev" }
  end)
  lunatest.assert_equal("ok", status)
  lunatest.assert_equal("Kwik Cloud: signed in as key:…cdef", message)

  local text = joined(status, message, notes)
  lunatest.assert_true(
    text:find("https://kwik5-cloud-api-stage.kwiksher.workers.dev", 1, true) ~= nil,
    "the endpoint is what explains a 401 about a good key: " .. text
  )
  -- The one thing that must never be printed, not even in `--json`.
  lunatest.assert_true(text:find(KEY, 1, true) == nil, "the key must not appear in doctor's report")
end

function M.test_an_empty_or_malformed_config_is_not_signed_in()
  for _, cfg in ipairs({ {}, { key = "" }, "not a table" }) do
    local status = doctor.cloud_check(function() return cfg end)
    lunatest.assert_equal("warn", status, "config " .. tostring(cfg) .. " must read as not signed in")
  end
end

return M
