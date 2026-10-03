--- required_spec.lua
-- The controller's address guards and the one non-raising ask.
--
-- `layer.*`, `class.*`, `command.*` and `asset.link|unlink` used to reach the
-- ops without a name, which was a silent no-op (every page `present=false`) or a
-- raw Lua error mapped to exit 10. They are usage errors (exit 1) now, and
-- `find` is the documented ask that returns nil + a plain error instead of
-- raising (docs/EDITOR.md §4.2.3, §4.4). Reviewer P1 on A.3.

local E = require("editor_support")

local M = {}

E.suite(M)

-- the rows that need an address field, and the field they need
local NEEDS = {
  { "layer", "get", "layer" },
  { "layer", "set", "layer" },
  { "layer", "remove", "layer" },
  { "layer", "diff", "layer" },
  { "layer", "add", "layer" },
  { "command", "add", "command" },
  { "command", "set", "command" },
  { "command", "remove", "command" },
  { "command", "diff", "command" },
  { "asset", "link", "asset" },
  { "asset", "unlink", "asset" },
}

function M.test_a_missing_name_is_a_usage_error_not_exit_10()
  E.reset()
  for _, row in ipairs(NEEDS) do
    local noun, verb, field = row[1], row[2], row[3]
    local err = E.expect(1, function()
      return E.dispatch{ noun = noun, verb = verb }
    end)
    lunatest.assert_match(noun .. "%." .. verb .. " needs " .. field, err.message)
    lunatest.assert_match("address", err.hint)
  end
end

function M.test_class_rows_need_the_layer_and_the_class()
  E.reset()

  local err = E.expect(1, function()
    return E.dispatch{ noun = "class", verb = "get" }
  end)
  lunatest.assert_match("layer the class is on", err.message)

  err = E.expect(1, function()
    return E.dispatch{ noun = "class", verb = "get", target = { layer = "hero" } }
  end)
  lunatest.assert_match("needs a class", err.message)

  err = E.expect(1, function()
    return E.dispatch{ noun = "class", verb = "set", target = { layer = "hero" } }
  end)
  lunatest.assert_match("needs a class", err.message)
end

function M.test_find_returns_the_result_or_nil_and_a_code_3()
  E.reset()
  local ed = E.controller()

  local res = ed:find{ layer = "hero" }
  lunatest.assert_true(res ~= nil and res.ok == true, "an existing layer is found")
  lunatest.assert_equal("layer.get", res.cmd)

  res = ed:find{ layer = "readMe/en" }
  lunatest.assert_true(res ~= nil and res.ok == true, "a nested layer is found")

  res = ed:find{ command = "onTap" }
  lunatest.assert_true(res ~= nil and res.ok == true, "an existing command is found")

  local missing, err = ed:find{ layer = "ghost" }
  lunatest.assert_nil(missing)
  lunatest.assert_equal(3, err.code)

  missing, err = ed:find{ command = "ghost" }
  lunatest.assert_nil(missing)
  lunatest.assert_equal(3, err.code)
end

function M.test_close_is_a_noop_offline()
  E.reset()
  local ed = E.controller()
  lunatest.assert_nil(ed.live)
  ed:close()
  lunatest.assert_nil(ed.live)
end

return M
