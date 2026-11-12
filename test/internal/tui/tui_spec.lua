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
  -- `j` is a no-op on this step, so the frame is the starting screen itself
  local result = payload({ "tui", "--headless", "--keys", "j", "--screen", "signin", "--json" })
  lunatest.assert_true(result.frames[1].title:find("Step 3 of %d+ · Sign in") ~= nil or
    result.frames[1].title:find("Sign in", 1, true) ~= nil, result.frames[1].title)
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

-- ── the command-backed steps (T2) ───────────────────────────────────────────
-- A step is a front-end for a command (plan rule 3), so the assertion is on the
-- argv it runs and on whether the step advances — never on a reimplementation.

local function stub_run(code)
  local tui = require("lib.tui")
  local calls = {}
  tui.run_cmd = function(argv)
    calls[#calls + 1] = argv
    return code or 0
  end
  return calls
end

function M.test_project_step_creates_a_project_then_advances()
  local tui = require("lib.tui")
  tui.project = function() return nil end
  local calls = stub_run(0)
  -- welcome -> environment -> sign-in -> project, then `c`
  local result = payload({ "tui", "--headless", "--keys", "enter,enter,enter,c", "--json" })
  local last = result.frames[#result.frames]
  lunatest.assert_equal(1, #calls)
  lunatest.assert_equal("new", calls[1][1])
  lunatest.assert_true(last.title:find("Pages", 1, true) ~= nil, "a created project moves to pages: " .. last.title)
end

function M.test_project_step_stays_put_when_the_command_fails()
  local tui = require("lib.tui")
  tui.project = function() return nil end
  stub_run(6) -- git clone failed
  local result = payload({ "tui", "--headless", "--keys", "enter,enter,enter,c", "--json" })
  local last = result.frames[#result.frames]
  lunatest.assert_true(last.title:find("Project", 1, true) ~= nil, "a failure must not advance: " .. last.title)
end

function M.test_pages_step_runs_page_add_and_advances()
  local tui = require("lib.tui")
  tui.project = function() return { project = "MyBook" } end
  local calls = stub_run(0)
  -- three advances to reach pages, a fourth to leave the project step (it exists),
  -- a fifth to run page add
  local result = payload({ "tui", "--headless", "--keys", "enter,enter,enter,enter,enter", "--json" })
  local last = result.frames[#result.frames]
  lunatest.assert_equal("page", calls[1][1])
  lunatest.assert_equal("add", calls[1][2])
  lunatest.assert_equal(5, #calls[1], "argv is page add p1 p2 p3")
  lunatest.assert_true(last.title:find("Pages", 1, true) ~= nil, last.title)
end

return M
