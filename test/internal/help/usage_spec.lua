--- usage_spec.lua
-- `kwik help` — the static usage page and its topic dispatch (SPEC.md §24.3).
--
-- A runner returns (exit code, stdout); wrapping a call in parentheses when it
-- is the last argument of an assertion keeps the captured page from being read
-- as the assertion's message.

local S = require("help_support")
local M = {}

S.suite(M)

function M.test_bare_help_is_the_static_page_and_needs_no_project()
  -- no --project at all: the usage page is project-free, so this passes anywhere
  local code, out = S.capture({ "help" })
  lunatest.assert_equal(0, code)
  lunatest.assert_true(out:find("usage: kwik <command> [options]", 1, true) ~= nil,
    "the usage line should be there")
  lunatest.assert_true(out:find("help commands", 1, true) ~= nil)
  lunatest.assert_true(out:find("help class <name>", 1, true) ~= nil)
end

-- the topic is rejected before the project is resolved, so no fixture is needed
function M.test_an_unknown_topic_is_exit_1()
  lunatest.assert_equal(1, (S.capture({ "help", "bogus" })))
end

return M
