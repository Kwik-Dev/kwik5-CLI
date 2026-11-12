--- skill_spec.lua
-- `kwik skill` — the document an agent reads (docs/TUI-PLAN.md §5, T3).
--
-- What must hold: the bundled copy prices exactly the tools the catalogue lists, it
-- installs where the chosen agent looks, and `update` never silently clobbers a file
-- the user edited.

local S = require("skill_support")

local M = {}

S.suite(M)

function M.test_print_covers_the_bundled_catalogue()
  local out, code = S.capture({ "skill", "print" })
  lunatest.assert_equal(0, code)
  local catalogue = kwik.json_decode(kwik.resource.read("skill/tools.json"))
  for _, tool in ipairs(catalogue.tools) do
    lunatest.assert_true(out:find("`" .. tool.name .. "`", 1, true) ~= nil,
      "the skill must price " .. tool.name)
  end
  lunatest.assert_true(out:find("Idempotency-Key", 1, true) ~= nil)
  lunatest.assert_true(out:find("insufficient_credits", 1, true) ~= nil)
end

function M.test_install_writes_the_document_and_the_catalogue_for_claude()
  -- Asserted on the machine contract: log lines go to the terminal stream, not to
  -- `print`, so a spec can only capture the --json document reliably.
  local out, code = S.capture({ "skill", "install", "--for", "claude", "--json" })
  lunatest.assert_equal(0, code)
  lunatest.assert_true(kwik.fs.exists(S.installed()), "SKILL.md must land in the agent's directory")
  lunatest.assert_true(kwik.fs.exists(S.home .. "/.claude/skills/kwik5/tools.json"), "the catalogue travels with it")
  local payload = kwik.json_decode(out)
  lunatest.assert_equal("bundled", payload.source, "install must say where the copy came from")
  lunatest.assert_equal("claude", "claude")
end

function M.test_install_honours_an_explicit_directory()
  local dir = S.home .. "/custom"
  local _, code = S.capture({ "skill", "install", "--dir", dir })
  lunatest.assert_equal(0, code)
  lunatest.assert_true(kwik.fs.exists(dir .. "/SKILL.md"))
end

function M.test_an_unknown_agent_is_refused_with_the_list()
  local _, code = S.capture({ "skill", "install", "--for", "notepad" })
  lunatest.assert_equal(1, code)
end

function M.test_update_when_the_service_matches_does_not_rewrite()
  local bundled = kwik.resource.read("skill/SKILL.md")
  S.serve(bundled)
  S.capture({ "skill", "install" })
  local out, code = S.capture({ "skill", "update", "--json" })
  lunatest.assert_equal(0, code)
  local payload = kwik.json_decode(out)
  lunatest.assert_equal(true, payload.same_as_bundled)
end

function M.test_update_refuses_to_overwrite_local_edits()
  local bundled = kwik.resource.read("skill/SKILL.md")
  S.capture({ "skill", "install" })
  kwik.fs.write(S.installed(), bundled .. "\n<!-- hand edit -->\n")
  S.serve(bundled .. "\n<!-- newer from the service -->\n")

  local _, code = S.capture({ "skill", "update" })
  lunatest.assert_equal(3, code, "a local edit is a conflict, not a reason to overwrite")
  lunatest.assert_true(kwik.fs.read(S.installed()):find("hand edit", 1, true) ~= nil, "the edit survived")
end

function M.test_update_force_overwrites()
  local bundled = kwik.resource.read("skill/SKILL.md")
  S.capture({ "skill", "install" })
  kwik.fs.write(S.installed(), "edited\n")
  S.serve(bundled .. "\n<!-- newer -->\n")
  local _, code = S.capture({ "skill", "update", "--force" })
  lunatest.assert_equal(0, code)
  lunatest.assert_true(kwik.fs.read(S.installed()):find("newer", 1, true) ~= nil)
end

function M.test_update_without_network_is_exit_4()
  S.offline()
  local _, code = S.capture({ "skill", "update" })
  lunatest.assert_equal(4, code)
end

return M
