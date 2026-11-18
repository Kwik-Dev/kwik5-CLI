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

-- A runner whose exit code depends on the subcommand, so a spec can make the asset
-- gate fail without making everything fail.
function stub_run_with(codes)
  local tui = require("lib.tui")
  local calls = {}
  tui.run_cmd = function(argv)
    calls[#calls + 1] = argv
    return codes[argv[1]] or 0
  end
  return calls
end

function stub_run(code)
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
  -- five enters: the fifth runs page add, so the walk has reached scenes
  lunatest.assert_true(last.title:find("Scenes", 1, true) ~= nil, last.title)
end

-- ── the spending step ───────────────────────────────────────────────────────
-- "Cost shown and confirmed before each spend" is the contract; these assert the
-- three ways that can go: nothing to spend, not signed in, and the real thing.

local ADVANCE = "enter,enter,enter,enter,enter" -- welcome..pages
-- scenes skips itself when every page has a scene file, so one more enter reaches
-- render; named so the render specs do not encode the step count.
local TO_RENDER = ADVANCE .. ",enter"

local function frame_titled(result, needle)
  for _, frame in ipairs(result.frames) do
    if frame.title and frame.title:find(needle, 1, true) then return frame end
  end
  return nil
end

local function signed_in(state_on)
  local cloud = require("lib.cloud")
  if state_on then
    kwik.fs.write(cloud.config_path(), kwik.json_encode({ key = "polar_test_key_1234", endpoint = "http://x" }))
  else
    kwik.exec("rm -f '" .. cloud.config_path() .. "'")
  end
end

local function stub_render(scenes, balance)
  local tui = require("lib.tui")
  tui.project = function() return { project = "MyBook" } end
  tui.balance = function() return balance end
  tui.scenes = scenes
  return stub_run(0)
end

local function cloud_calls(calls)
  local n = 0
  for _, argv in ipairs(calls) do
    if argv[1] == "cloud" then n = n + 1 end
  end
  return n
end

function M.test_render_says_nothing_to_spend_when_no_page_has_a_scene()
  local tui = require("lib.tui")
  local calls = stub_render({}, 100)
  signed_in(true)
  -- started at the screen itself: with no scene files the scenes step would (rightly)
  -- insist on input first, so the walk cannot reach render that way
  -- `j` is a no-op, so this is the render screen itself; `y` here would only
  -- advance the walk, because there is nothing to submit.
  local result = payload({ "tui", "--headless", "--screen", "render", "--keys", "j,y", "--json" })
  local frame = result.frames[1]
  lunatest.assert_true(frame.subtitle:find("nothing to spend", 1, true) ~= nil, frame.subtitle)
  lunatest.assert_equal(0, cloud_calls(calls), "no scene file means no cloud render")
end

function M.test_render_refuses_to_spend_when_signed_out()
  local tui = require("lib.tui")
  local calls = stub_render({ p1 = "s1.json", p2 = "s2.json", p3 = "s3.json" }, 100)
  signed_in(false)
  local result = payload({ "tui", "--headless", "--keys", TO_RENDER .. ",y", "--json" })
  local frame = frame_titled(result, "Render")
  lunatest.assert_equal(0, cloud_calls(calls), "nothing may be submitted while signed out")
  local saw_warning = false
  for _, item in ipairs(frame.body) do
    if item.text and item.text:find("not signed in", 1, true) then saw_warning = true end
  end
  lunatest.assert_true(saw_warning, "the screen must say why it cannot spend")
end

function M.test_render_shows_the_cost_and_runs_one_command_per_page()
  local tui = require("lib.tui")
  local calls = stub_render({ p1 = "s1.json", p2 = "s2.json", p3 = "s3.json" }, 100)
  signed_in(true)
  local result = payload({ "tui", "--headless", "--keys", TO_RENDER .. "," .. "y", "--json" })
  -- the render screen as it appears *before* `y`: the price must be visible then
  local frame = frame_titled(result, "Render")
  lunatest.assert_true(frame.subtitle:find("6 credits", 1, true) ~= nil, frame.subtitle)
  local showed_arithmetic = false
  for _, item in ipairs(frame.body) do
    if item.text and item.text:find("3 pages x 2 credits = 6 credits", 1, true) then showed_arithmetic = true end
  end
  lunatest.assert_true(showed_arithmetic, "the price must be spelled out before the key is pressed")
  lunatest.assert_equal(3, cloud_calls(calls), "one render per page")
  local last
  for _, argv in ipairs(calls) do
    if argv[1] == "cloud" then last = argv end
  end
  lunatest.assert_equal("cloud", last[1])
  lunatest.assert_equal("render", last[2])
  local page_args = 0
  for _, arg in ipairs(last) do
    if arg == "--page" then page_args = page_args + 1 end
  end
  lunatest.assert_equal(1, page_args)
end

function M.test_run_step_gates_on_the_asset_check()
  local tui = require("lib.tui")
  tui.project = function() return { project = "MyBook" } end
  local calls = stub_run_with({ asset = 0, run = 0 })
  local result = payload({ "tui", "--headless", "--keys", TO_RENDER .. ",s,enter", "--json" })
  local frame = result.frames[#result.frames]
  lunatest.assert_true(frame.subtitle:find("gate passed", 1, true) ~= nil, frame.subtitle)
  local ran = false
  for _, argv in ipairs(calls) do
    if argv[1] == "run" then ran = true end
  end
  lunatest.assert_true(ran, "run should be invoked once the gate passes")
end

function M.test_run_step_offers_run_anyway_on_a_failed_gate()
  -- The gate reports; it does not veto. The stock template ships demo assets its own
  -- model.lua does not describe, so a brand-new project fails this check — refusing
  -- to launch there would make the wizard unusable out of the box.
  local tui = require("lib.tui")
  tui.project = function() return { project = "MyBook" } end
  local calls = stub_run_with({ asset = 3 })
  local result = payload({ "tui", "--headless", "--keys", TO_RENDER .. ",s,j", "--json" })
  local frame = frame_titled(result, "Build & run")
  lunatest.assert_true(frame.subtitle:find("gate failed", 1, true) ~= nil, frame.subtitle)
  lunatest.assert_true(frame.footer:find("run anyway", 1, true) ~= nil, frame.footer)

  -- and pressing enter does run, with the failure recorded on the state
  local second = payload({ "tui", "--headless", "--keys", TO_RENDER .. ",s,enter", "--json" })
  local ran = false
  for _, argv in ipairs(calls) do
    if argv[1] == "run" then ran = true end
  end
  lunatest.assert_true(ran, "an explicit enter must launch even after a failed gate")
  lunatest.assert_true(second.frames[#second.frames] ~= nil)
end

-- ── the scenes step: text input without a prompt frame ──────────────────────
-- Typing is one character per key event, so a headless run can fill a form. Only
-- pages without a scene file are asked about, and nothing is written until every
-- field is filled: a half-typed page must never reach disc.

local function stub_scenes(existing)
  local tui = require("lib.tui")
  tui.project = function() return { project = "MyBook" } end
  tui.scenes = existing or {}
  return stub_run(0)
end

local function book_set_calls(calls)
  local out = {}
  for _, argv in ipairs(calls) do
    if argv[1] == "book" and argv[2] == "set" then out[#out + 1] = argv end
  end
  return out
end

function M.test_scenes_asks_only_for_pages_without_one_and_writes_them()
  -- p2 and p3 already have scenes, so only p1 is asked about: tags then action.
  local calls = stub_scenes({ p2 = "s2.json", p3 = "s3.json" })
  local keys = ADVANCE .. ",e,enter,@,e,enter"
  local result = payload({ "tui", "--headless", "--keys", keys, "--json" })
  local set = book_set_calls(calls)
  lunatest.assert_equal(1, #set, "one page was missing a scene")
  lunatest.assert_equal("MyBook", set[1][3])
  lunatest.assert_equal("p1", set[1][4])
  lunatest.assert_equal("e", set[1][6], "tags come from the typed buffer")
  lunatest.assert_equal("@e", set[1][8], "action comes from the typed buffer")
  local last = result.frames[#result.frames]
  lunatest.assert_true(last.title:find("Render", 1, true) ~= nil, last.title)
end

function M.test_scenes_shows_the_buffer_while_typing()
  stub_scenes({ p2 = "s2.json", p3 = "s3.json" })
  local result = payload({ "tui", "--headless", "--keys", ADVANCE .. ",e,l", "--json" })
  local frame = result.frames[#result.frames]
  local saw_prompt = false
  for _, item in ipairs(frame.body) do
    if item.text and item.text:find("tags: el_", 1, true) then saw_prompt = true end
  end
  lunatest.assert_true(saw_prompt, "the field and its buffer must be visible")
end

function M.test_backspace_erases()
  stub_scenes({ p2 = "s2.json", p3 = "s3.json" })
  local result = payload({ "tui", "--headless", "--keys", ADVANCE .. ",e,l,backspace", "--json" })
  local frame = result.frames[#result.frames]
  local saw = false
  for _, item in ipairs(frame.body) do
    if item.text and item.text:find("tags: e_", 1, true) then saw = true end
  end
  lunatest.assert_true(saw, "backspace must remove the last character")
end

function M.test_scenes_skips_when_every_page_has_one()
  local calls = stub_scenes({ p1 = "s1.json", p2 = "s2.json", p3 = "s3.json" })
  local result = payload({ "tui", "--headless", "--keys", ADVANCE .. ",j", "--json" })
  local frame = result.frames[#result.frames]
  lunatest.assert_true(frame.subtitle:find("every page has a scene", 1, true) ~= nil, frame.subtitle)
  lunatest.assert_equal(0, #book_set_calls(calls), "nothing to write")
end

-- ── line mode: the wizard without a full-screen renderer ────────────────────
-- `kwik.tui.run` is a host primitive that not every build has, and it refuses on a
-- non-TTY. Line mode is the fallback: print the frame, read a line, feed it to the
-- same reducer. These assert it is the same wizard, not a different one.

function M.test_line_mode_prints_a_frame_and_reads_a_line()
  local tui = require("lib.tui")
  tui.probe = function() return { { name = "git", ok = true } } end
  local out, code = S.capture_with_input({ "tui", "--screen", "welcome" }, { "q" })
  lunatest.assert_equal(0, code)
  lunatest.assert_true(out:find("Step 1 of", 1, true) ~= nil, out)
  lunatest.assert_true(out:find("Welcome", 1, true) ~= nil, out)
end

function M.test_line_mode_quits_on_q()
  local tui = require("lib.tui")
  tui.probe = function() return {} end
  local out = S.capture_with_input({ "tui", "--screen", "welcome" }, { "q" })
  lunatest.assert_true(out:find("q quit", 1, true) ~= nil or out:find("Welcome", 1, true) ~= nil)
end

function M.test_line_mode_ends_when_input_runs_out()
  local tui = require("lib.tui")
  tui.probe = function() return {} end
  local _, code = S.capture_with_input({ "tui", "--screen", "environment" }, {})
  lunatest.assert_equal(0, code, "a closed stdin is not an error")
end

-- ── a success is not a failure ──────────────────────────────────────────────
-- `cond and nil or msg` cannot express nil, so every successful command used to be
-- announced as a red error ("kwik page add exited 0") and the message survived into the
-- next screen. The message is the frame's first body line, so its absence is visible.

local function error_line(frame)
  for _, item in ipairs(frame.body or {}) do
    if item.style == "error" then return item.text end
  end
  return nil
end

function M.test_a_successful_step_leaves_no_error_on_screen()
  local tui = require("lib.tui")
  stub_probe(true)
  tui.project = function() return nil end
  stub_run(0)
  -- welcome -> environment -> sign-in -> project, create it, then pages
  local result = payload({ "tui", "--headless", "--keys", "enter,enter,enter,c,enter", "--json" })
  for i, frame in ipairs(result.frames) do
    lunatest.assert_equal(nil, error_line(frame), string.format("frame %d carried an error: %s", i, tostring(frame.title)))
  end
  local out = S.capture({ "tui", "--headless", "--keys", "enter,enter,enter,c,enter", "--json" })
  lunatest.assert_true(out:find("exited 0", 1, true) == nil, "a successful command must not be reported as a failure")
end

function M.test_a_failed_step_still_reports_its_exit_code()
  local tui = require("lib.tui")
  stub_probe(true)
  tui.project = function() return nil end
  stub_run(6)
  local result = payload({ "tui", "--headless", "--keys", "enter,enter,enter,c", "--json" })
  lunatest.assert_equal("kwik new exited 6", error_line(result.frames[#result.frames]))
end

function M.test_a_successful_scene_write_does_not_leak_into_render()
  -- the second observed instance: "0 scene(s) were refused" painted on the next screen
  local tui = require("lib.tui")
  stub_probe(true)
  tui.project = function() return { project = "MyBook" } end
  tui.balance = function() return 100 end
  tui.scenes = { p2 = "s2.json", p3 = "s3.json" }
  stub_run(0)
  signed_in(true)
  local result = payload({ "tui", "--headless", "--keys", ADVANCE .. ",e,enter,@,e,enter", "--json" })
  local last = result.frames[#result.frames]
  lunatest.assert_true(last.title:find("Render", 1, true) ~= nil, last.title)
  lunatest.assert_equal(nil, error_line(last), "the render screen inherited a scenes-step success message")
end

return M
