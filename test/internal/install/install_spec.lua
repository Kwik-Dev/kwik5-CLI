-- `kwik install` — the argv surface and the "never writes by accident" contract
-- (SPEC.md §27.2). Everything here is offline: a dry run with a local `--plugin`
-- needs no release API, and the download, the digest verification and the tree
-- swap are `test/go/install_test.go`'s, against a stub.

local S = require("install_support")
local M = {}

S.suite(M)

-- ---------------------------------------------------------------------------
-- --help
-- ---------------------------------------------------------------------------

function M.test_help_prints_the_usage_and_needs_no_project()
  local code, out = S.capture({ "install", "--help" })
  lunatest.assert_equal(0, code)
  lunatest.assert_true(out:find("usage: kwik install", 1, true) ~= nil, out)
  lunatest.assert_true(out:find("--installer native|script", 1, true) ~= nil, out)
  lunatest.assert_true(out:find("--plugin <file.tgz>", 1, true) ~= nil, out)
end

-- ---------------------------------------------------------------------------
-- --dry-run
-- ---------------------------------------------------------------------------

function M.test_dry_run_with_a_local_plugin_writes_nothing()
  local before = S.tree(S.root)

  local code, out = S.capture({
    "install", S.root, "--plugin", S.PLUGIN, "--dry-run", "--json",
  })
  lunatest.assert_equal(0, code)

  local report = kwik.json_decode(out)
  lunatest.assert_equal(true, report.dryRun)
  lunatest.assert_equal(false, report.changed)
  lunatest.assert_equal("plugin", report.source)
  lunatest.assert_equal(64, #report.digest)
  lunatest.assert_equal(S.root .. "/Solar2D/lua_modules/kwiksher", report.plugin)

  -- a dry run is a plan, not a partial install
  lunatest.assert_equal(before, S.tree(S.root), "the project changed")
  lunatest.assert_false(kwik.fs.exists(S.SKINS), "the Skins directory was created")
end

function M.test_a_dry_run_never_prompts()
  -- the prompt reads io.read; a dry run must not reach it at all (SPEC.md §27.2
  -- step 0). A prompt would turn this into exit 10 (the raised error escapes as
  -- an internal error), so 0 is the assertion.
  local real_read = io.read
  io.read = function()
    error("kwik install prompted during --dry-run")
  end
  local ok, code = pcall(S.capture, { "install", S.root, "--plugin", S.PLUGIN, "--dry-run", "--json" })
  io.read = real_read

  lunatest.assert_true(ok, tostring(code))
  lunatest.assert_equal(0, code)
end

-- ---------------------------------------------------------------------------
-- usage errors
-- ---------------------------------------------------------------------------

function M.test_bad_flags_are_exit_1()
  local cases = {
    { "install", S.root, "--installer", "wat" },
    { "install", S.root, "--tag", "20260518-1743", "--plugin", S.PLUGIN },
    { "install", S.root, "--tag", "../../etc" },
    { "install", S.root, "--installer", "script", "--tag", "20260518-1743" },
    { "install", S.root, "--installer", "script", "--plugin", S.PLUGIN },
    { "install", S.root, "--installer", "script", "--no-skins" },
    { "install", S.root, "--installer", "script", "--no-modules" },
    { "install", S.root, "--plugin", S.root .. "/nope.tgz" },
  }
  for _, argv in ipairs(cases) do
    lunatest.assert_equal(1, (S.capture(argv)), table.concat(argv, " "))
  end
end

function M.test_installing_outside_a_project_is_exit_9()
  lunatest.assert_equal(9, (S.capture({ "install", S.NOPROJ, "--plugin", S.PLUGIN, "--dry-run" })))
end

return M
