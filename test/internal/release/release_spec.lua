--- release_spec.lua
-- The release channels: which repository publishes what, and in which order the
-- CLI tries them (docs/ci-and-deploy.md §9.3 and §9.5 steps 2-3 in
-- kwik5-siteground).
--
-- Phase 2 split the artifacts onto their own channels: `kwik5-exporter` builds
-- and publishes the Photoshop panel, and the template's releases stopped carrying
-- it. A project updating across that cutover must not fail, so the template's URL
-- is kept as a *fallback* for one release — and the fallback only works if it is
-- tried in that order and after the new one. That is what this pins.
--
-- Pure functions only: no network, no python, no project.

local release = require("lib.release")

local M = {}

function M.test_the_exporter_has_its_own_channel()
  lunatest.assert_equal("kwiksher/kwik5-exporter", release.EXPORTER_REPO)
  lunatest.assert_true(release.EXPORTER_REPO ~= release.REPO,
    "the exporter is not published by the template any more")
  lunatest.assert_true(release.EXPORTER_URL:find("kwiksher/kwik5-exporter/releases/latest/download/", 1, true) ~= nil,
    "EXPORTER_URL should point at the exporter's own latest release")
end

function M.test_the_exporter_falls_back_to_the_template()
  local urls = release.exporter_urls()
  lunatest.assert_equal(2, #urls)
  lunatest.assert_equal(release.EXPORTER_URL, urls[1])
  lunatest.assert_equal(release.EXPORTER_FALLBACK_URL, urls[2])
  lunatest.assert_true(urls[2]:find(release.REPO .. "/releases/latest/download/", 1, true) ~= nil,
    "the fallback is the template's release, for one release of overlap")
  -- both must name the same asset, or one of them can never satisfy a caller
  lunatest.assert_true(urls[1]:sub(-#release.EXPORTER_NAME) == release.EXPORTER_NAME)
  lunatest.assert_true(urls[2]:sub(-#release.EXPORTER_NAME) == release.EXPORTER_NAME)
end

function M.test_the_plugin_asset_name_is_the_one_the_releases_publish()
  -- kwik5-plugin's release workflow attaches exactly this name
  -- (.github/workflows/release.yaml, `ASSET`), and `kwik install` looks for it.
  lunatest.assert_equal("kwik5-plugin.tgz", release.ASSET_NAME)
end

return M
