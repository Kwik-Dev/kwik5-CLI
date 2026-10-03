--- pages_spec.lua
-- E2E: open every page of the project in the **real Simulator**, one at a time,
-- and check that its log has no error.
--
-- Each case patches `Solar2D/main.lua`'s `env.book`/`env.page` to the page, runs
-- `kwik run`, waits for the editor's asset scan (the page has loaded), and fails
-- if the log gained an `ERROR` line or the page never finished loading. The
-- caller's main.lua is restored afterwards.
--
-- It is not part of the default `kwik test` scan: it launches the Simulator once
-- per page. Run it with
--
--     KWIK_TEST_PROJECT=$PWD/test/sample-books ./kwik test test/e2e
--
-- Without a project (or without the Simulator) the spec skips.

local S = require("e2e_support")
local M = {}

if not S.available() then
  M.test_simulator_e2e_is_available = function()
    lunatest.skip(S.reason or "e2e prerequisites not met")
  end
else
  M.suite_setup = function()
    S.remember()
  end

  M.suite_teardown = function()
    S.stop()
    S.restore()
    local rec = S.record_summary()
    if rec then
      print(string.format("recording: %d page(s), %d failed (fps %d, hold %s s)",
        rec.recorded, rec.failed, rec.fps, tostring(rec.hold)))
    end
  end

  -- one case per page, so a broken page names itself in the report
  for _, book in ipairs(S.books()) do
    for _, page in ipairs(S.pages(book)) do
      M["test_open_" .. book .. "_" .. page] = function()
        local log, reason = S.open(book, page)
        local where = book .. "/" .. page
        lunatest.assert_true(log ~= nil, where .. ": " .. tostring(reason))
        if not log then
          return
        end
        local err = S.error(log)
        if err or not S.loaded(log) then
          print("")
          print("---- " .. where .. " — Simulator log tail ----")
          print(log:sub(-1200))
        end
        lunatest.assert_true(err == nil, where .. ": " .. tostring(err))
        lunatest.assert_true(S.loaded(log),
          where .. ": the page never finished loading (no asset scan in the log)")
      end
    end
  end
end

return M
