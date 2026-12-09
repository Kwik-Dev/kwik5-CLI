--- dispatch_spec.lua
-- `kwik interact` — listing the project's layer objects and the dispatch request
-- it builds. The running endpoint is stubbed in the Go tests; these specs pin
-- the CLI side: what it reads, what it sends, and its exit codes.

local S = require("interact_support")
local M = {}

S.suite(M)

function M.test_list_reports_the_projects_layer_objects()
  local out, code = S.list()
  lunatest.assert_equal(0, code)

  local payload = kwik.json_decode(out)
  lunatest.assert_equal("B", payload.book)
  lunatest.assert_equal(2, #payload.pages)
  lunatest.assert_equal("page1", payload.pages[1].page)
  lunatest.assert_equal("bg", payload.pages[1].layers[1].name)
  lunatest.assert_equal("kwkwitch", payload.pages[1].layers[2].name)
  lunatest.assert_equal("button", payload.pages[1].layers[2].classes[1])
  lunatest.assert_equal("mask", payload.pages[2].layers[1].name)
end

function M.test_list_can_narrow_to_one_page()
  local out, code = S.list({ "--page", "page2" })
  lunatest.assert_equal(0, code)

  local payload = kwik.json_decode(out)
  lunatest.assert_equal(1, #payload.pages)
  lunatest.assert_equal("page2", payload.pages[1].page)
end

function M.test_list_refuses_a_page_that_does_not_exist()
  local _, code = S.list({ "--page", "nope" })
  lunatest.assert_equal(1, code)
end

function M.test_dry_run_prints_the_request_and_sends_nothing()
  local out, code = S.send({ "kwkwitch", "--channel", "tap", "--dry-run", "--json" })
  lunatest.assert_equal(0, code)

  local plan = kwik.json_decode(out)
  lunatest.assert_equal("http://127.0.0.1:9090/api/interaction/dispatch", plan.url)
  lunatest.assert_equal("kwkwitch", plan.body.layer)
  lunatest.assert_equal("tap", plan.body.channel)
  lunatest.assert_equal(1, plan.body.numTaps)
  lunatest.assert_equal(true, plan.body.target)
end

function M.test_send_resolves_the_page_from_the_layer()
  local out, code = S.send({ "mask", "--dry-run", "--json" })
  lunatest.assert_equal(0, code)

  local plan = kwik.json_decode(out)
  lunatest.assert_equal("page2", plan.body.page)
end

function M.test_send_carries_the_touch_fields()
  local out, code = S.send({
    "bg", "--channel", "touch", "--phase", "began",
    "--x", "12", "--y", "34", "--id", "7", "--no-target",
    "--dry-run", "--json",
  })
  lunatest.assert_equal(0, code)

  local body = kwik.json_decode(out).body
  lunatest.assert_equal("touch", body.channel)
  lunatest.assert_equal("began", body.phase)
  lunatest.assert_equal(12, body.x)
  lunatest.assert_equal(34, body.y)
  lunatest.assert_equal(7, body.id)
  lunatest.assert_equal(false, body.target)
end

function M.test_an_unknown_channel_is_a_usage_error()
  local _, code = S.send({ "kwkwitch", "--channel", "mouse", "--dry-run" })
  lunatest.assert_equal(1, code)
end

function M.test_an_unreachable_endpoint_is_a_network_failure()
  -- 127.0.0.1:1 refuses immediately; no timeout, no stub needed
  local _, code = S.send({ "kwkwitch", "--url", "http://127.0.0.1:1" })
  lunatest.assert_equal(4, code)
end

-- docs/EDITOR.md §4.10 rule 1 keeps the props table a side effect of selecting an
-- actionCommand, so the CLI has no address for it and the endpoint resolves no
-- table by that name. `interact send` is the raw passthrough (§4.7): it still
-- sends the table, and warns with the spelling that does reach the row.
function M.test_send_warns_about_the_props_table_but_still_sends_it()
  local out, warnings, code = S.send_warnings({ "kwkwitch", "--table", "actionCommandPropsTable",
    "--dry-run", "--json" })
  lunatest.assert_equal(0, code)
  lunatest.assert_equal("actionCommandPropsTable", kwik.json_decode(out).body.table)
  lunatest.assert_match("actionCommandPropsTable", warnings)
  lunatest.assert_match("%-%-command", warnings)

  -- a table the endpoint does serve travels without a word about it
  local _, served, served_code = S.send_warnings({ "kwkwitch", "--table", "layerTable",
    "--dry-run", "--json" })
  lunatest.assert_equal(0, served_code)
  lunatest.assert_equal("", served)
end

function M.test_sequence_needs_a_body()
  local _, code = S.capture(function()
    return S.run({ "interact", "sequence", "--project", S.root })
  end)
  lunatest.assert_equal(1, code)
end

function M.test_sequence_rejects_an_unknown_channel()
  local _, code = S.capture(function()
    return S.run({
      "interact", "sequence", "--project", S.root, "--dry-run",
      "--events", '{"events":[{"layer":"bg","channel":"mouse"}]}',
    })
  end)
  lunatest.assert_equal(1, code)
end

return M
