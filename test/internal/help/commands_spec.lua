--- commands_spec.lua
-- `kwik help commands` and `help command <class.verb>` — the action syntax
-- (SPEC.md §24.3, §24.4).
--
-- The catalog is the same `commands/model.lua` `command add --actions` validates
-- against, so these assertions are also what keeps the two from disagreeing.

local S = require("help_support")
local M = {}

S.suite(M)

function M.test_commands_lists_every_verb_with_its_defaults()
  S.need()
  local code, out = S.topic({ "commands" })
  lunatest.assert_equal(0, code)
  -- one row per class.verb, with the catalog's parameter defaults
  lunatest.assert_true(out:find('\n  animation.play%s+_target=""') ~= nil,
    "animation.play should be listed with _target")
  lunatest.assert_true(out:find('\n  animation.playRandom%s+filter=""%s+playOnce=true') ~= nil,
    "animation.playRandom should be listed with its defaults")
  lunatest.assert_true(out:find("\n  audio.muteUnmute%s+%(no params%)") ~= nil,
    "a verb without parameters should say so")
  -- a copy-pasteable example ends the page
  lunatest.assert_true(out:find("--actions '[{\"command\":", 1, true) ~= nil,
    "the page should end with an --actions example")
end

function M.test_commands_json_is_the_specced_shape()
  S.need()
  local code, payload = S.payload({ "commands" })
  lunatest.assert_equal(0, code)

  local by_name = S.by_name(payload)
  local animation = by_name.animation
  lunatest.assert_true(animation ~= nil, "animation is missing from the catalog")

  local verbs = S.verbs(animation)
  lunatest.assert_equal("", verbs.play._target)
  lunatest.assert_equal("", verbs.playRandom.filter)
  lunatest.assert_equal(true, verbs.playRandom.playOnce)
  lunatest.assert_equal(5, #animation.verbs)

  -- `goto` is reserved by the language and renamed around the load (§24.2)
  local web = S.verbs(by_name.web)
  lunatest.assert_true(web["goto"] ~= nil, "web.goto should survive the load")
  lunatest.assert_equal("", web["goto"].url)
  -- …and it is one verb, not two
  lunatest.assert_equal(1, #by_name.web.verbs)

  -- the runtime's parameter name, not the editor's `page`
  lunatest.assert_equal("", S.verbs(by_name.page).gotoPage.pageName)
end

function M.test_command_reports_one_action_and_its_actions_json()
  S.need()
  local code, out = S.topic({ "command", "animation.play" })
  lunatest.assert_equal(0, code)
  lunatest.assert_true(out:find('_target  default ""', 1, true) ~= nil)
  lunatest.assert_true(out:find(
    [[--actions '[{"command":"animation.play","params":{"_target":""}}]']], 1, true) ~= nil,
    "the example should be the JSON --actions takes")
end

function M.test_command_json_is_the_commands_shape_filtered_to_one_verb()
  S.need()
  local code, payload = S.payload({ "command", "animation.play" })
  lunatest.assert_equal(0, code)
  lunatest.assert_equal(1, #payload.classes)
  lunatest.assert_equal("animation", payload.classes[1].name)
  lunatest.assert_equal(1, #payload.classes[1].verbs)
  lunatest.assert_equal("play", payload.classes[1].verbs[1].name)
  lunatest.assert_equal("", payload.classes[1].verbs[1].params._target)
end

function M.test_the_aliases_are_the_same_topics()
  S.need()
  local _, actions = S.topic({ "actions" })
  local _, commands = S.topic({ "commands" })
  lunatest.assert_equal(commands, actions)

  local _, action = S.topic({ "action", "web.goto" })
  local _, command = S.topic({ "command", "web.goto" })
  lunatest.assert_equal(command, action)
end

function M.test_an_unknown_verb_is_exit_3()
  S.need()
  -- `animation.playAll` renders an empty action: `command add` rejects it, and
  -- help must not describe it either (SPEC.md §24.2)
  lunatest.assert_equal(3, (S.topic({ "command", "animation.playAll" })))
  lunatest.assert_equal(3, (S.topic({ "command", "animation.nope" })))
  lunatest.assert_equal(3, (S.topic({ "command", "nope.play" })))
end

function M.test_an_argument_that_is_not_a_class_verb_is_exit_1()
  S.need()
  lunatest.assert_equal(1, (S.topic({ "command", "animation" })))
  lunatest.assert_equal(1, (S.topic({ "command" })))
end

return M
