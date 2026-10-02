--- invariants_spec.lua
-- The controller invariants of docs/EDITOR.md §4.2, as the named tests of
-- docs/EDITOR-TESTING.md §3.3.
--
-- The ones that already had a test keep it where it belongs, and §3.3's table
-- names that test; this file adds the ones that had none:
--
--   * context injected, no module state -- controller_spec.test_two_editors_do_not_share_state
--   * structural addressing             -- controller_spec.test_a_row_label_is_stripped_before_addressing
--                                          and test_a_bare_child_alias_resolves_to_the_scene_path
--   * idempotent writes                 -- matrix_spec.test_every_write_row_is_idempotent_or_conflicts_the_second_time
--   * --dry-run                         -- matrix_spec.test_every_write_row_honours_dry_run
--   * one writer                        -- equality_spec.lua and cli_spec.lua
--
-- so this file is "no fixed timers", "result-or-raise" and the write/failure
-- half of "no print" (the read-only half is controller_spec's
-- `test_dispatch_never_prints`).

local E = require("editor_support")

local M = {}

E.suite(M)

-- ---------------------------------------------------------------------------
-- no fixed timers (docs/EDITOR.md §4.2.5)
-- ---------------------------------------------------------------------------

function M.test_offline_dispatch_is_synchronous_and_never_sleeps()
  E.reset()
  local ed = E.controller()
  ed:dispatch{ noun = "state" } -- warm the module cache: `require` is not the thing under test

  -- Only the live adapter is asynchronous (docs/EDITOR.md §4.5), and this VM has
  -- no `timer` to defer through: an offline command that waited would have to
  -- spin or shell out. `helper.lua`'s shortest defer was 500 ms (Appendix B.7),
  -- an order of magnitude above the bound below; twenty reads that parse two
  -- files are microseconds.
  lunatest.assert_nil(rawget(_G, "timer"), "no timer library to defer with")

  local rounds = 20
  local started = os.clock()
  for _ = 1, rounds do
    ed:dispatch{ noun = "layer", verb = "get", target = { layer = "hero" } }
  end
  local elapsed = os.clock() - started
  lunatest.assert_lt(0.5, elapsed, rounds .. " offline dispatches took " .. tostring(elapsed) .. "s")

  -- `await` is not a sleep either: the HTTP client is synchronous, so the handle
  -- *is* the result (docs/EDITOR.md §4.6)
  local handle = ed:get{ layer = "hero" }
  local before = os.clock()
  lunatest.assert_equal(handle, ed:await(handle), "await returns the handle it was given")
  lunatest.assert_lt(0.5, os.clock() - before, "await does not wait")
end

-- ---------------------------------------------------------------------------
-- a result or a raise (docs/EDITOR.md §4.2.3, §4.6)
-- ---------------------------------------------------------------------------

function M.test_every_entry_point_returns_a_table_or_raises()
  E.reset()
  local ed = E.controller()

  local calls = {
    { "state", function() return ed:state() end, "state" },
    { "list", function() return ed:list("layer") end, "layer.list" },
    { "get", function() return ed:get({ layer = "hero" }) end, "layer.get" },
    { "set", function() return ed:set({ layer = "hero", page = "page1" }, { width = 200 }) end, "layer.set" },
    { "remove", function() return ed:remove({ layer = "hero", page = "page1" }) end, "layer.remove" },
    { "dispatch", function() return ed:dispatch({ noun = "command", verb = "list" }) end, "command.list" },
  }
  for _, call in ipairs(calls) do
    local result = call[2]()
    lunatest.assert_equal("table", type(result), call[1] .. " returns a table")
    lunatest.assert_equal(true, result.ok, call[1] .. " returns ok")
    lunatest.assert_equal(call[3], result.cmd, call[1] .. " names its row")
    lunatest.assert_equal("table", type(result.target), call[1] .. " returns the normalized target")
    lunatest.assert_equal("table", type(result.data), call[1] .. " returns data")
    lunatest.assert_equal("table", type(result.warnings), call[1] .. " returns warnings")
  end

  -- `await` hands back the result; `close` returns nil by design and a live row
  -- without a session raises 4 (required_spec.lua, test/go/editor_live_test.go)
  lunatest.assert_equal("table", type(ed:await(ed:state())), "await returns a table")

  -- a miss is a raise, never nil
  local err = E.expect(1, function() return ed:get({}) end)
  lunatest.assert_match("needs a layer, class or asset", err.message)
  E.expect(1, function() return ed:dispatch("state") end)
  E.expect(1, function() return ed:await(nil) end)

  -- the one ask: `find` answers `nil, err` instead of raising (docs/EDITOR.md §4.2.3)
  local value, miss = ed:find{ layer = "ghost" }
  lunatest.assert_nil(value, "find returns nil for a miss")
  lunatest.assert_equal(3, miss.code, "find answers the miss's own code")
  lunatest.assert_equal("string", type(miss.message), "find explains the miss")
end

-- ---------------------------------------------------------------------------
-- no print (docs/EDITOR.md §4.2.4)
-- ---------------------------------------------------------------------------

function M.test_no_print_across_a_write_and_a_diagnosed_failure()
  E.reset()
  local out = {}
  local real_print = print
  print = function(...) out[#out + 1] = table.concat({ ... }, "\t") end

  local ok, err = pcall(function()
    local ed = E.controller()
    ed:dispatch{ noun = "layer", verb = "set", target = { layer = "hero", page = "page1" }, args = { width = 200 } }
    ed:dispatch{ noun = "asset", verb = "sync", target = { book = "B" } }
    -- the failure path too: a diagnosed miss is a raise, not a line of output
    return ed:dispatch{ noun = "asset", verb = "list", target = { book = "Nope" } }
  end)
  print = real_print

  lunatest.assert_equal(false, ok, "the miss raised")
  lunatest.assert_equal(3, err.code, "the miss is exit 3")
  lunatest.assert_equal("", table.concat(out, "\n"), "the controller printed something")
end

-- An empty page is an empty list, not an error (docs/EDITOR-TESTING.md section 3.1).
function M.test_an_empty_page_is_an_empty_list()
  E.reset()
  kwik.fs.write(E.scene_path("page2"), table.concat({
    "local scene = {",
    "  components = { layers = { } },",
    "  commands = { },",
    "}",
    "return scene",
    "",
  }, "\n"))

  local res = E.dispatch{ noun = "layer", verb = "list", target = { page = "page2" } }
  lunatest.assert_equal(0, #res.data.pages[1].layers, "an empty page lists no layers")

  local got = E.dispatch{ noun = "layer", verb = "get", target = { layer = "hero", page = "page2" } }
  lunatest.assert_equal(false, got.data.pages[1].present, "a layer is absent, not an error")
end

-- The files a write row produces compile (docs/EDITOR-TESTING.md section 3.2).
function M.test_the_files_a_write_row_produces_compile()
  E.reset()
  E.dispatch{ noun = "layer", verb = "set", target = { layer = "hero", page = "page1" },
    args = { width = 200 } }

  for _, path in ipairs({ E.layer_path("hero"), E.layer_path("hero_properties") }) do
    local chunk, err = loadfile(path)
    lunatest.assert_true(chunk ~= nil, path .. " does not compile: " .. tostring(err))
  end
end

return M
