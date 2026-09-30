--- dispatch_spec_assert.lua
-- The asserting version of dispatch_spec.lua: the same commands, run against the
-- stub endpoint and checked. dispatch_spec.lua is this file with the
-- `lunatest.assert_*` lines removed. This file is deliberately not named
-- `*_spec.lua`, so `kwik test` does not discover it as a second suite; run it
-- directly for the assertions:
--
--   ./kwik test test/specs/interaction/dispatch_spec_assert.lua
--
-- SPEC_interaction_endpoint.md section 8 is the test plan: T1 (tap fires the tap
-- button), T2 (numTaps is honored), T3 (release fires the widget button), T4
-- (tap on the widget button is silent), T6 (target is injected), T8 (an editor
-- channel carries its table) and T11 (an unknown channel is rejected). The real
-- endpoint is under construction, so the stub records each request and answers
-- like the endpoint does for these two layers. No Simulator.
--
-- `t1` creates the page from scratch — its layers from the plugin's `shape/`
-- templates, its classes from the plugin's defaults, then its action commands —
-- and `S.page_tests` runs it once by the shared build. `asserts = false` because
-- button_spec owns the page's own assertions; this suite only drives its events.
-- `t2` edits a command's action list, as in button_spec.

local S = require("interaction_support")
local D = require("dispatch_stub")
local M = {}

M.props = {
  { command = "animation.play", params = { target = "kwkwitch" } },
}

local t1 = [[
kwik page add interaction button --force --no-layer --project $PROJECT
# The page's commands come first: `layer add --class button --action` binds a
# class's M.actions to a command, and the CLI refuses a binding that does not
# name a page command (SPEC.md §19.9).
kwik command add actEn --book interaction --pages button --project $PROJECT --from $KWIK_SAMPLE_BOOKS/Solar2D/App/interaction/commands/button/actEn.lua
kwik command add actJp --book interaction --pages button --project $PROJECT --from $KWIK_SAMPLE_BOOKS/Solar2D/App/interaction/commands/button/actJp.lua
kwik command add actWitch --book interaction --pages button --project $PROJECT --from $KWIK_SAMPLE_BOOKS/Solar2D/App/interaction/commands/button/actWitch.lua
kwik layer add kwkcover --book interaction --pages button --project $PROJECT --image $GEOM --dummy-color '#202020ff'
kwik layer add kwkwitch --book interaction --pages button --project $PROJECT --image $GEOM --dummy-color '#ffffffff' --class button --action onTap=actWitch
kwik layer add kwkmask --book interaction --pages button --project $PROJECT --image $GEOM --dummy-color '#00c000ff'
kwik layer add readMe --book interaction --pages button --project $PROJECT --image $GEOM --dummy-color '#ff8000ff' --class button --action onTap=actEn
kwik layer add Candice --book interaction --pages button --project $PROJECT --image $GEOM --dummy-color '#3050a080'
kwik layer add langTxt --book interaction --pages button --project $PROJECT --image $GEOM --dummy-color '#ffff00ff'
kwik layer add over --book interaction --pages button --project $PROJECT --image $GEOM --dummy-color '#ff00ffff'
]]

local t2 = [[
kwik command set actEn --book interaction --pages button --project $PROJECT --actions '$PROPS'
]]

S.page_tests(M, "button", t1, t2, { asserts = false })

-- The stub starts after the page build (page_tests' suite_setup) and is killed
-- by suite_teardown, so it cannot outlive the suite.
local page_setup = M.suite_setup
M.suite_setup = function()
  if page_setup then
    page_setup()
  end
  D.start()
end
M.suite_teardown = D.stop

-- `kwik interact list` reads the project's layer objects, so a caller can see
-- what it may dispatch to before sending anything.
function M.test_dispatch_lists_the_button_layers()
  D.need_project()
  local out, code = D.run([[
kwik interact list --book interaction --page button --project $PROJECT --json
]])
  lunatest.assert_equal(0, code)

  local kwkwitch, page = D.layer_named(out, "kwkwitch")
  lunatest.assert_true(kwkwitch ~= nil, "kwkwitch is not in the button page")
  lunatest.assert_equal("button", page.page)
  lunatest.assert_equal("button", kwkwitch.classes[1])
end

-- T1 — tap fires the tap button.
function M.test_dispatch_tap_fires_the_tap_button()
  D.need()
  local out, code = D.run([[
# tap the kwkwitch button on the reference interaction/button page
kwik interact send kwkwitch --book interaction --page button --project $PROJECT --url $URL --json
]])
  lunatest.assert_equal(0, code)

  local req = D.last_request()
  lunatest.assert_equal("POST", req.method)
  lunatest.assert_equal("/api/interaction/dispatch", req.path)
  lunatest.assert_equal("application/json", req.contentType)

  local body = kwik.json_decode(req.body)
  lunatest.assert_equal("kwkwitch", body.layer)
  lunatest.assert_equal("tap", body.channel)
  lunatest.assert_equal(1, body.numTaps)
  lunatest.assert_equal(true, body.target)
  lunatest.assert_equal("button", body.page)

  local response = kwik.json_decode(out)
  lunatest.assert_equal("scene:dispatchEvent:tap", response.route)
  lunatest.assert_equal("actWitch", response.sceneEvents[1])
end

-- T2 — `kwkwitch_button.lua` sets btaps = 1, so a double tap is filtered out.
function M.test_dispatch_num_taps_is_honored()
  D.need()
  local out, code = D.run([[
kwik interact send kwkwitch --book interaction --page button --project $PROJECT \
  --channel tap --num-taps 2 --url $URL --json
]])
  lunatest.assert_equal(0, code)

  local body = kwik.json_decode(D.last_request().body)
  lunatest.assert_equal(2, body.numTaps)

  local response = kwik.json_decode(out)
  lunatest.assert_equal(0, #(response.sceneEvents or {}))
end

-- T3 — `readMe/en` is a widget button: its action is wired to obj.on, so the
-- release channel is the one that fires it.
function M.test_dispatch_release_fires_the_touch_button()
  D.need()
  local out, code = D.run([[
kwik interact send readMe/en --book interaction --page button --project $PROJECT \
  --channel release --url $URL --json
]])
  lunatest.assert_equal(0, code)

  local body = kwik.json_decode(D.last_request().body)
  lunatest.assert_equal("readMe/en", body.layer)
  lunatest.assert_equal("release", body.channel)

  local response = kwik.json_decode(out)
  lunatest.assert_equal("scene:obj.on", response.route)
  lunatest.assert_equal("actEn", response.sceneEvents[1])
end

-- T4 — the mistake the endpoint exists to catch. The dispatch is accepted and
-- the response is still success, but nothing fired; `--expect-events` turns that
-- silence into exit 3.
function M.test_dispatch_tap_on_the_touch_button_is_silent()
  D.need()
  local out, code = D.run([[
kwik interact send readMe/en --book interaction --page button --project $PROJECT \
  --channel tap --url $URL --json
]])
  lunatest.assert_equal(0, code)

  local response = kwik.json_decode(out)
  lunatest.assert_equal(true, response.success)
  lunatest.assert_equal(0, #(response.sceneEvents or {}))

  local _, guarded = D.run([[
kwik interact send readMe/en --book interaction --page button --project $PROJECT \
  --channel tap --expect-events --url $URL
]])
  lunatest.assert_equal(3, guarded)
end

-- T6 — target is injected by default; `--no-target` opts out, and the
-- alert-only tap button still fires.
function M.test_dispatch_target_is_injected_and_can_be_opted_out()
  D.need()
  local out, code = D.run([[
kwik interact send kwkwitch --book interaction --page button --project $PROJECT \
  --channel tap --no-target --url $URL --json
]])
  lunatest.assert_equal(0, code)

  local body = kwik.json_decode(D.last_request().body)
  lunatest.assert_equal(false, body.target)

  local response = kwik.json_decode(out)
  lunatest.assert_equal("actWitch", response.sceneEvents[1])
end

-- T8 at the request level: an editor channel names its table, and a dry run
-- shows the body without reaching the endpoint.
function M.test_dispatch_editor_select_carries_the_table()
  D.need_project()
  local out, code = D.run([[
kwik interact send kwkwitch --book interaction --page button --project $PROJECT \
  --channel select --table layerTable --url $URL --dry-run --json
]])
  lunatest.assert_equal(0, code)

  local plan = kwik.json_decode(out)
  lunatest.assert_equal("select", plan.body.channel)
  lunatest.assert_equal("layerTable", plan.body.table)
  lunatest.assert_equal("kwkwitch", plan.body.layer)
end

-- T11 — the channel mapping is fixed, so an unknown channel is a usage error
-- and nothing reaches the endpoint.
function M.test_dispatch_unknown_channel_is_rejected_without_sending()
  D.need()
  local before = D.request_count()

  local _, code = D.run([[
kwik interact send kwkwitch --book interaction --page button --project $PROJECT \
  --channel mouse --url $URL
]])
  lunatest.assert_equal(1, code)
  lunatest.assert_equal(before, D.request_count())
end

-- The sequence route: a drag/swipe is an ordered list of events.
function M.test_dispatch_sequence_posts_the_list()
  D.need()
  local out, code = D.run([[
kwik interact sequence --book interaction --project $PROJECT --url $URL --json \
  --events '{"events":[{"layer":"kwkwitch","channel":"touch","phase":"began"},{"layer":"kwkwitch","channel":"touch","phase":"ended"}],"stepMs":50}'
]])
  lunatest.assert_equal(0, code)

  local req = D.last_request()
  lunatest.assert_equal("/api/interaction/sequence", req.path)
  local body = kwik.json_decode(req.body)
  lunatest.assert_equal(2, #body.events)
  lunatest.assert_equal(50, body.stepMs)

  local response = kwik.json_decode(out)
  lunatest.assert_equal(true, response.success)
end

return M
