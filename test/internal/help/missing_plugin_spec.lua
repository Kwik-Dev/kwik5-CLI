--- missing_plugin_spec.lua
-- The two ways a syntax topic cannot be answered (SPEC.md §24.4): a directory
-- that is not a kwik project at all, and a project whose plugin tree is missing.

local S = require("help_support")
local M = {}

S.suite(M)

-- the fixture's second project: a manifest and nothing else
function M.test_a_project_without_the_plugin_tree_is_exit_3()
  S.need()
  lunatest.assert_equal(3, (S.topic_at(S.NOPLUGIN, { "commands" })))
  lunatest.assert_equal(3, (S.topic_at(S.NOPLUGIN, { "classes" })))
end

-- the hint is what the user acts on, so assert it where it is built
function M.test_the_missing_plugin_hint_names_kwik_update()
  S.need()
  local ok, err = pcall(require("commands.help").run,
    { flags = { project = S.NOPLUGIN }, positional = { "classes" } })
  lunatest.assert_true(ok == false and type(err) == "table" and err.kwikError == true,
    "a missing plugin should raise a structured failure, got " .. tostring(err))
  lunatest.assert_equal(3, err.code)
  lunatest.assert_true(tostring(err.hint):find("kwik update", 1, true) ~= nil,
    "hint should name kwik update, got " .. tostring(err.hint))
end

-- a topic resolves a project like every other noun, so a directory without a
-- manifest is exit 9, not 3
function M.test_a_directory_that_is_not_a_project_is_exit_9()
  S.need()
  lunatest.assert_equal(9, (S.topic_at(S.root .. "/absent", { "commands" })))
  lunatest.assert_equal(9, (S.topic_at(S.root .. "/absent", { "class", "linear" })))
end

return M
