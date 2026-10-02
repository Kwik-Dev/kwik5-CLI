-- `kwik update` — the argv surface after the module step moved to the native
-- installer (SPEC.md §27.2, ROADMAP 7.4). Everything here is offline: the flag
-- combinations one installer cannot honour are refused before anything runs, a
-- dry run resolves nothing at all (no release API), and the approval prompt is
-- `lib.install.ask`, which reads no stdin when `--yes` answers it.
--
-- The install itself — digest verification, the plugin-tree swap, the skins,
-- the manifest — is `test/go/install_test.go`'s, against a stub release API; a
-- spec here must not reach the network. The fixture and the runner (a throwaway
-- project, `lib.install.skins_dir` pointed at a scratch directory, `print`
-- captured) live in `install_support.lua`, the `kwik install` specs' support
-- module.

local S = require("install_support")
local M = {}

S.suite(M)

-- ---------------------------------------------------------------------------
-- the flag surface
-- ---------------------------------------------------------------------------

-- The template's script always takes /releases/latest, always writes the skins
-- and cannot skip the modules, so `update` refuses those combinations rather
-- than silently doing something else (the same rule `kwik install` enforces).
function M.test_the_script_installer_cannot_honour_a_pin_or_skip_a_half()
  local cases = {
    { "update", S.root, "--installer", "script", "--tag", "20260518-1743" },
    { "update", S.root, "--installer", "script", "--no-skins" },
    { "update", S.root, "--installer", "script", "--force" },
  }
  for _, argv in ipairs(cases) do
    lunatest.assert_equal(1, (S.capture(argv)), table.concat(argv, " "))
  end
end

function M.test_an_unknown_installer_is_exit_1()
  lunatest.assert_equal(1, (S.capture({ "update", S.root, "--installer", "wat" })))
end

function M.test_a_tag_that_cannot_be_a_tag_is_exit_1()
  lunatest.assert_equal(1, (S.capture({ "update", S.root, "--tag", "../../etc" })))
end

function M.test_updating_outside_a_project_is_exit_9()
  lunatest.assert_equal(9, (S.capture({ "update", S.NOPROJ, "--dry-run" })))
end

-- ---------------------------------------------------------------------------
-- --dry-run
-- ---------------------------------------------------------------------------

-- A dry run writes nothing — and resolves nothing, which is what lets the
-- preview run offline (`kwik install --dry-run` is the preview that does look
-- the release up and shows its digest).
function M.test_dry_run_reports_the_plan_and_writes_nothing()
  local before = S.tree(S.root)

  local code, out = S.capture({ "update", S.root, "--dry-run", "--json" })
  lunatest.assert_equal(0, code)

  local report = kwik.json_decode(out)
  lunatest.assert_equal(true, report.dryRun)
  lunatest.assert_equal(false, report.updated)
  lunatest.assert_equal(report.before, report.after)
  lunatest.assert_equal(S.root, report.project)

  lunatest.assert_equal(before, S.tree(S.root), "a dry run changed the project")
  lunatest.assert_false(kwik.fs.exists(S.SKINS), "a dry run created the Skins directory")
end

-- ---------------------------------------------------------------------------
-- the approval prompt (SPEC.md §27.2 step 0)
-- ---------------------------------------------------------------------------

-- `ask` is what `kwik update` hands the installer as its approve callback, so
-- these three cases are the command's prompt behaviour, tested without an
-- install to prompt for.
local function plan()
  return {
    project = S.root,
    tag = "20260518-1743",
    digest = string.rep("a", 64),
    plugin = S.root .. "/Solar2D/lua_modules/kwiksher",
    modules = true,
    skins = true,
    skinsDir = S.SKINS,
  }
end

-- ask_with(reply, argv) -> approved, reads: the answer `reply` gives, with
-- stdin counted and the prompt's own output swallowed.
local function ask_with(reply, argv)
  local args = require("lib.args")
  local install = require("lib.install")

  local reads = 0
  local real_read, real_err = io.read, io.stderr
  io.read = function()
    reads = reads + 1
    return reply
  end
  io.stderr = { write = function() end }

  local ok, approved = pcall(install.ask, args.parse(argv), plan())

  io.read, io.stderr = real_read, real_err
  lunatest.assert_true(ok, tostring(approved))
  return approved, reads
end

function M.test_yes_answers_without_touching_stdin()
  local approved, reads = ask_with(nil, { "update", S.root, "--yes" })
  lunatest.assert_equal(true, approved)
  lunatest.assert_equal(0, reads)
end

function M.test_an_answer_of_y_installs_and_anything_else_declines()
  lunatest.assert_equal(true, (ask_with("y\n", { "update", S.root })))
  lunatest.assert_equal(true, (ask_with("  Y\n", { "update", S.root })))
  lunatest.assert_equal(false, (ask_with("n\n", { "update", S.root })))
  lunatest.assert_equal(false, (ask_with("\n", { "update", S.root })))
end

function M.test_a_stdin_that_cannot_answer_assumes_yes()
  local approved, reads = ask_with(nil, { "update", S.root })
  lunatest.assert_equal(true, approved)
  lunatest.assert_equal(1, reads)
end

return M
