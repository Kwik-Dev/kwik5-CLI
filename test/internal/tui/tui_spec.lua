--- tui_spec.lua
-- `kwik tui` — the reducer as a contract (docs/TUI-PLAN.md §6, T1).
--
-- The screens are asserted headless: `--headless --keys …` is the same reducer the
-- terminal drives, so a golden frame here is the golden screen there. The
-- environment probe is stubbed, because a spec must not depend on whether this
-- machine happens to have Solar2D installed.

local S = require("tui_support")
local cloud = require("lib.cloud")

local M = {}

S.suite(M)

local function payload(argv) return S.payload(argv) end

-- The probe is the one step that touches the machine; a spec replaces it so the
-- frame is the same on a laptop with Solar2D and on a CI runner without it.
local function stub_probe(all_ok)
  require("lib.tui").probe = function()
    return {
      { name = "Solar2D Simulator", ok = all_ok, hint = "install Solar2D" },
      { name = "git", ok = true },
      { name = "curl", ok = true },
    }
  end
end

function M.test_enter_walks_the_three_steps()
  stub_probe(true)
  local result = payload({ "tui", "--headless", "--keys", "j,enter,enter", "--json" })
  lunatest.assert_equal(3, #result.frames)
  lunatest.assert_true(result.frames[1].title:find("Welcome", 1, true) ~= nil)
  lunatest.assert_true(result.frames[2].title:find("Environment", 1, true) ~= nil)
  lunatest.assert_true(result.frames[3].title:find("Sign in", 1, true) ~= nil)
  lunatest.assert_equal(false, result.quit)
end

function M.test_a_missing_tool_is_named_not_hidden()
  stub_probe(false)
  -- one `enter` moves off the welcome screen, so the environment frame is the
  -- first one produced
  local result = payload({ "tui", "--headless", "--keys", "enter,enter", "--json" })
  local environment = result.frames[1]
  lunatest.assert_true(environment.subtitle:find("1 missing", 1, true) ~= nil, environment.subtitle)
  local found = false
  for _, item in ipairs(environment.body) do
    if item.text and item.text:find("install Solar2D", 1, true) then found = true end
  end
  lunatest.assert_true(found, "the fix must be on screen")
end

function M.test_q_quits_from_any_step()
  stub_probe(true)
  local result = payload({ "tui", "--headless", "--keys", "q", "--json" })
  lunatest.assert_equal(1, #result.frames)
  lunatest.assert_equal(true, result.quit)
end

function M.test_nothing_runs_after_quit()
  stub_probe(true)
  local result = payload({ "tui", "--headless", "--keys", "q,enter,enter", "--json" })
  lunatest.assert_equal(1, #result.frames, "no frame may follow the quit frame")
end

function M.test_screen_flag_starts_at_a_step()
  stub_probe(true)
  local result = payload({ "tui", "--headless", "--keys", "enter", "--screen", "signin", "--json" })
  lunatest.assert_true(result.frames[1].title:find("Step 3", 1, true) ~= nil)
end

function M.test_resize_is_carried_in_the_frame()
  stub_probe(true)
  local result = payload({
    "tui", "--headless", "--keys", "j", "--width", "40", "--height", "12", "--json",
  })
  lunatest.assert_equal(40, result.frames[1].width)
  lunatest.assert_equal(12, result.frames[1].height)
end

function M.test_the_key_is_never_in_a_frame()
  kwik.fs.write(cloud.config_path(), kwik.json_encode({ key = "polar_oat_secret_key_9999", endpoint = "http://x" }))
  local out = S.capture({ "tui", "--headless", "--keys", "enter,enter", "--json" })
  lunatest.assert_true(out:find("polar_oat_secret_key_9999", 1, true) == nil, "the frame leaked the key")
  lunatest.assert_true(out:find("key:…9999", 1, true) ~= nil, "the fingerprint should be shown")
end

return M
