--- compat_spec.lua
-- The declared contract (§9.6.5 in kwik5-siteground): what each artifact says
-- about itself, and whether this CLI can honour it.
--
-- Three artifacts can declare a floor and, before this, nothing read any of them:
-- the plugin tarball's `version.txt`, the template's, and the panel's (which also
-- declares the mailbox protocol). The runtime heartbeat in `lib/exporter.lua` only
-- notices a protocol mismatch once Photoshop is open — the declared number is what
-- `doctor` can check without the panel running.
--
-- Everything here is pure: a version file is text, a requirement is a string.

local release = require("lib.release")

local M = {}

-- ---------------------------------------------------------------------------
-- the file
-- ---------------------------------------------------------------------------

function M.test_a_version_file_is_key_value_lines()
  local v = release.parse_version_file([['
# a comment
version=20261127-1200
requires.cli=>=0.1.0

protocol=1
]])
  lunatest.assert_true(v ~= nil)
  lunatest.assert_equal("20261127-1200", v.version)
  lunatest.assert_equal(">=0.1.0", v.requires_cli)
  lunatest.assert_equal("1", v.protocol)
end

function M.test_a_version_file_without_a_version_is_not_one()
  local v, err = release.parse_version_file("requires.cli=>=9.9.9\n")
  lunatest.assert_equal(nil, v)
  lunatest.assert_true(err:find("version", 1, true) ~= nil, tostring(err))
end

function M.test_empty_input_is_not_a_version_file()
  lunatest.assert_equal(nil, (release.parse_version_file("")))
  lunatest.assert_equal(nil, (release.parse_version_file(nil)))
end

-- ---------------------------------------------------------------------------
-- comparing versions
-- ---------------------------------------------------------------------------

function M.test_semver_comparison()
  lunatest.assert_true(release.version_at_least("0.1.0", "0.1.0"))
  lunatest.assert_true(release.version_at_least("0.2.0", "0.1.9"))
  lunatest.assert_true(release.version_at_least("1.0.0", "0.9.9"))
  lunatest.assert_false(release.version_at_least("0.1.0", "0.2.0"))
  -- a `v` prefix is not a difference
  lunatest.assert_true(release.version_at_least("v0.1.0", "0.1.0"))
  -- different lengths compare as if padded with zeros
  lunatest.assert_true(release.version_at_least("0.1", "0.1.0"))
  lunatest.assert_false(release.version_at_least("0.1", "0.1.1"))
end

-- An unreadable version is not a wildcard. Comparing the strings would have said
-- "test" >= "99.0.0" (0x74 > 0x39) and let an unreadable floor pass; a dev build
-- with no version must still be allowed through, because refusing it would break
-- every local build.
function M.test_an_unreadable_version_is_not_a_wildcard()
  lunatest.assert_false(release.version_at_least("0.1.0", "dev"))
  lunatest.assert_false(release.version_at_least("0.1.0", "~>0.2"))
  lunatest.assert_true(release.version_at_least("test", "99.0.0"))
end

-- Snapshot tags are not semver, but they sort correctly digit-wise, which is why
-- `plugin >= <tag>` can be compared at all today.
function M.test_snapshot_tags_compare_digit_wise()
  lunatest.assert_true(release.version_at_least("20261127-1200", "20260518-1743"))
  lunatest.assert_false(release.version_at_least("20260518-1743", "20261127-1200"))
end

-- ---------------------------------------------------------------------------
-- requirements
-- ---------------------------------------------------------------------------

function M.test_requirements_are_met_or_reported()
  local ok = release.requirement_met(">=0.1.0", "0.1.0")
  lunatest.assert_true(ok)

  local unmet, detail = release.requirement_met(">=0.2.0", "0.1.0")
  lunatest.assert_false(unmet)
  lunatest.assert_true(detail:find("0.2.0", 1, true) ~= nil, detail)

  -- nothing declared is satisfied by definition, which keeps v1 projects and
  -- pre-3.5 tarballs usable
  lunatest.assert_true((release.requirement_met(nil, nil)))
  lunatest.assert_true((release.requirement_met("", "0.1.0")))
end

-- A floor this CLI cannot parse must not be treated as satisfied.
function M.test_an_unreadable_requirement_is_not_met()
  local ok, detail = release.requirement_met("~>0.1", "0.1.0")
  lunatest.assert_false(ok)
  lunatest.assert_true(detail:find("cannot read", 1, true) ~= nil, detail)
end

-- ---------------------------------------------------------------------------
-- the verdict
-- ---------------------------------------------------------------------------

function M.test_compatible_declarations_pass()
  local rows, ok = release.compat({
    cli = "0.1.0",
    plugin = { version = "20261127-1200", requires_cli = ">=0.1.0" },
    template = { version = "20261125-0912", requires_cli = ">=0.1.0" },
    exporter = { version = "0.1.0", protocol = 1 },
  })
  lunatest.assert_true(ok, "everything declares what the CLI is")
  lunatest.assert_equal(4, #rows)     -- 3 requirement rows + the protocol
  for _, row in ipairs(rows) do
    lunatest.assert_true(row.ok, row.rule .. ": " .. tostring(row.detail))
  end
end

function M.test_a_panel_protocol_mismatch_is_a_failure()
  local rows, ok = release.compat({
    cli = "0.1.0",
    exporter = { version = "0.0.9", protocol = 2 },
  })
  lunatest.assert_false(ok)
  local last = rows[#rows]
  lunatest.assert_equal("panel protocol", last.rule)
  lunatest.assert_false(last.ok)
  lunatest.assert_true(last.detail:find("protocol 2", 1, true) ~= nil, last.detail)
end

function M.test_a_plugin_that_needs_a_newer_cli_is_a_failure()
  local _, ok = release.compat({
    cli = "0.1.0",
    plugin = { version = "20261127-1200", requires_cli = ">=0.9.0" },
  })
  lunatest.assert_false(ok)
end

-- An artifact that declares nothing (every release published before this landed)
-- must not fail the verdict.
function M.test_silent_artifacts_do_not_fail()
  local rows, ok = release.compat({ cli = "0.1.0", plugin = { version = "20260518-1743" } })
  lunatest.assert_true(ok)
  lunatest.assert_equal(3, #rows)
end

return M
