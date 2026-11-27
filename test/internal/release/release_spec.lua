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

-- The cutover's three failure modes are not interchangeable: 404 means "the new
-- channel has not published yet" (expected, silent fallback), 401/403 means "this
-- client cannot read the channel" (a defect worth saying out loud, because the
-- fallback would otherwise install a stale panel and report success).
function M.test_download_failures_are_classified()
  local d = "download failed: HTTP %s for https://example.invalid/x.ccx"
  lunatest.assert_equal("missing", (release.classify_download(d:format("404 Not Found"))))
  lunatest.assert_equal("unauthorized", (release.classify_download(d:format("401 Unauthorized"))))
  lunatest.assert_equal("unauthorized", (release.classify_download(d:format("403 Forbidden"))))
  lunatest.assert_equal("http", (release.classify_download(d:format("500 Internal Server Error"))))
  lunatest.assert_equal("network", (release.classify_download("download failed: timeout")))
  lunatest.assert_equal("network", (release.classify_download(nil)))

  local kind, status = release.classify_download(d:format("403 Forbidden"))
  lunatest.assert_equal("unauthorized", kind)
  lunatest.assert_equal(403, status)
end

-- §9.6.1's table: four channels, each owned by the repository that builds it.
function M.test_the_four_channels_are_declared()
  lunatest.assert_equal(4, #release.CHANNEL_ORDER)
  for _, name in ipairs({ "cli", "template", "plugin", "exporter" }) do
    local spec, err = release.channel(name)
    lunatest.assert_true(spec ~= nil, name .. ": " .. tostring(err))
    lunatest.assert_true(spec.repo ~= nil, name .. " has no repo")
    lunatest.assert_true(spec.asset ~= nil or spec.asset_pattern ~= nil,
      name .. " declares no asset")
  end
  -- the three that publish an uploaded file name it exactly; `template` is the
  -- exception (its artifact is the tag + a commit), and `cli` depends on the
  -- platform.
  lunatest.assert_equal("kwik5-plugin.tgz", release.channel("plugin").asset)
  lunatest.assert_equal("com.kwiksher.kwik5.exporter_PS.ccx", release.channel("exporter").asset)
  lunatest.assert_equal("source", release.channel("template").asset)
end

function M.test_an_unknown_channel_is_a_clear_error()
  local spec, err = release.channel("nope")
  lunatest.assert_equal(nil, spec)
  lunatest.assert_true(err:find("unknown release channel", 1, true) ~= nil, tostring(err))
  -- the message lists what is available, so a typo is self-correcting
  lunatest.assert_true(err:find("plugin", 1, true) ~= nil, tostring(err))
end

-- The one-release overlap (§9.5 step 3): the plugin and the exporter were
-- published by the template's releases before the split, so the old repository is
-- tried after the new one — and only for those two.
function M.test_repositories_are_tried_primary_then_legacy()
  local plugin = release.repos("plugin")
  lunatest.assert_equal(2, #plugin)
  lunatest.assert_equal(release.channel("plugin").repo, plugin[1])
  lunatest.assert_equal(release.channel("template").repo, plugin[2])

  local exporter = release.repos("exporter")
  lunatest.assert_equal(2, #exporter)
  lunatest.assert_equal(release.channel("exporter").repo, exporter[1])
  lunatest.assert_equal(release.channel("template").repo, exporter[2])

  -- no legacy path for a channel the template never published
  lunatest.assert_equal(1, #release.repos("cli"))
  lunatest.assert_equal(1, #release.repos("template"))
end

function M.test_the_plugin_asset_name_is_the_one_the_releases_publish()
  -- kwik5-plugin's release workflow attaches exactly this name
  -- (.github/workflows/release.yaml, `ASSET`), and `kwik install` looks for it.
  lunatest.assert_equal("kwik5-plugin.tgz", release.ASSET_NAME)
end

return M
