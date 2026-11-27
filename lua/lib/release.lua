-- lib.release — the kwik5-project-template release channel.
--
-- `latest()` reports the newest release's tag and plugin asset for `doctor` and
-- for a `--no-modules` `kwik new`. `resolve()` is the native installer's
-- (SPEC.md §27.2): the newest release that actually publishes a usable
-- `kwik5-plugin.tgz`, with the asset's url, size and `sha256:` digest, so
-- `kwik install` can pin and verify the download (D-L).
--
-- Note the asset name history: releases up to 20260214-1509 published
-- `plugin-kwik.tgz`, later ones publish `kwik5-plugin.tgz`.

local shell = require("lib.shell")

local M = {}

M.REPO = "kwiksher/kwik5-project-template"
M.API = "https://api.github.com"
M.EXPORTER_NAME = "com.kwiksher.kwik5.exporter_PS.ccx"

-- The exporter is its own release channel (docs/ci-and-deploy.md §9.3 in
-- kwik5-siteground): `kwik5-exporter` builds the panel and publishes it, so the
-- tag names the panel's version instead of borrowing the template's snapshot.
-- The template's releases carried the `.ccx` until that split, and a project
-- updating across the cutover must not fail, so its URL stays as a fallback for
-- one release (§9.5 step 3 — "the old path stays as a fallback").
M.EXPORTER_REPO = "kwiksher/kwik5-exporter"
M.EXPORTER_URL = "https://github.com/" .. M.EXPORTER_REPO .. "/releases/latest/download/" .. M.EXPORTER_NAME
M.EXPORTER_FALLBACK_URL = "https://github.com/" .. M.REPO .. "/releases/latest/download/" .. M.EXPORTER_NAME

-- The plugin tarball every install (native or scripted) needs.
M.ASSET_NAME = "kwik5-plugin.tgz"

-- Releases walked per API call. The newest releases come first, so the guard
-- only ever needs the first page.
M.API_PAGE = 100

-- The env var that replaces api.github.com, so a test can serve the release
-- metadata from a stub server. **Test-only**: nothing in the CLI's usage, help
-- or README mentions it, and an unset variable leaves the real API alone.
M.BASE_ENV = "KWIK_TEST_RELEASE_API"

M.TEMPLATE_URL = "https://github.com/" .. M.REPO .. ".git"
M.TEMPLATE_REF = "develop"

-- exporter_urls() -> { primary, fallback } — in the order they are tried.
function M.exporter_urls()
  local urls = { M.EXPORTER_URL }
  if M.EXPORTER_FALLBACK_URL ~= M.EXPORTER_URL then
    urls[#urls + 1] = M.EXPORTER_FALLBACK_URL
  end
  return urls
end

-- classify_download(err) -> "unauthorized" | "missing" | "http" | "network", status
--
-- The download primitive reports "download failed: HTTP 404 Not Found for <url>"
-- (host/http.go), so the status is the part that carries meaning. The three
-- outcomes are not interchangeable during the channel cutover:
--
--   * `missing` (404) — the new channel has not published the artifact yet. The
--     fallback is the designed path across the overlap, so it is silent.
--   * `unauthorized` (401/403) — the channel exists and this client cannot read
--     it. That is a defect, not a transition: the CLI downloads anonymously, so a
--     private release repository can never serve it. It is worth saying out loud,
--     because the fallback would otherwise install a stale artifact and report
--     success.
function M.classify_download(err)
  local text = tostring(err or "")
  local status = tonumber(text:match("HTTP%s+(%d%d%d)") or "")
  if status == 401 or status == 403 then
    return "unauthorized", status
  end
  if status == 404 then
    return "missing", status
  end
  if status then
    return "http", status
  end
  return "network", nil
end

-- download_exporter(dest) -> result, nil, info | nil, err
--
-- Both call sites (`kwik new`, `kwik update`) go through here so the cutover is
-- handled once: the panel's own release first, the template's last (§9.5 step 3).
--
-- `info` is `{ url, channel, status }` for the source that answered, so a caller
-- can record where the panel came from. Only the fallback path reports anything:
-- the primary is silent because that is the goal state.
function M.download_exporter(dest)
  local log = require("lib.log")
  local attempts = {}

  for index, url in ipairs(M.exporter_urls()) do
    local result, err = kwik.http.download(url, dest)
    if result then
      local legacy = index > 1
      if legacy then
        local kind, status = M.classify_download(attempts[1] and attempts[1].err)
        if kind == "unauthorized" then
          -- The interesting case: the artifact moved to a repository this client
          -- cannot read. Say so — silently installing the template's copy would
          -- look like a successful update.
          log.warn("the panel's own release answered HTTP %d: this client cannot read it, "
            .. "so the template's copy is being installed instead", status or 403)
        end
      end
      return result, nil, { url = url, channel = legacy and "template" or "exporter" }
    end

    attempts[#attempts + 1] = { url = url, err = err }
  end

  -- Nothing answered. Name every URL and its status, and say which failure is a
  -- defect rather than a transition.
  local lines = { "no " .. M.EXPORTER_NAME .. " could be downloaded:" }
  local unauthorized = false
  for _, attempt in ipairs(attempts) do
    local kind, status = M.classify_download(attempt.err)
    unauthorized = unauthorized or kind == "unauthorized"
    lines[#lines + 1] = string.format("  %s — %s", attempt.url,
      status and ("HTTP " .. status) or tostring(attempt.err))
  end
  if unauthorized then
    lines[#lines + 1] = "a 401/403 means the release repository is private and this client cannot "
      .. "authenticate; the asset must be publicly downloadable"
  end
  return nil, table.concat(lines, "\n")
end

-- api(path) -> the API base (the test override, or api.github.com) + path
local function api(path)
  local override = kwik.env(M.BASE_ENV)
  if override == nil or override == "" then
    return M.API .. path
  end
  return (override:gsub("/+$", "")) .. path
end

-- asset_of(release) -> {name, url, digest, size} | nil
--
-- An asset is usable only when it carries a `sha256:` digest: D-L verifies
-- every download, so an asset the CLI cannot check is not an asset it can
-- install. An older release without the digest is simply skipped.
local function asset_of(release)
  for _, asset in ipairs(release.assets or {}) do
    if asset.name == M.ASSET_NAME then
      local hex = tostring(asset.digest or ""):match("^sha256:([0-9a-fA-F]+)$")
      if hex then
        return {
          name = asset.name,
          url = tostring(asset.browser_download_url),
          digest = hex:lower(),
          size = tonumber(asset.size),
        }
      end
    end
  end
  return nil
end

-- latest() -> { tag, has_plugin, digest } | nil, err
--
-- `digest` is the sha256 the release publishes for `kwik5-plugin.tgz`, when it
-- publishes one: `doctor` compares it with the manifest's recorded digest, so a
-- re-uploaded asset under the same tag is visible (ISSUES #23).
function M.latest()
  if not shell.available("curl") then
    return nil, "curl is not installed, so the release channel cannot be checked"
  end

  local code, body = shell.run("curl -fsSL --max-time 15 "
    .. shell.quote(api("/repos/" .. M.REPO .. "/releases/latest")))
  if code ~= 0 then
    return nil, "cannot reach the GitHub API for " .. M.REPO
  end

  local tag = body:match('"tag_name"%s*:%s*"([^"]+)"')
  local has_plugin = body:find("kwik5%-plugin%.tgz") ~= nil

  local digest = nil
  local release = kwik.json_decode(body)
  if release then
    local asset = asset_of(release)
    digest = asset and asset.digest or nil
  end

  return { tag = tag, has_plugin = has_plugin, digest = digest }
end

-- ---------------------------------------------------------------------------
-- resolve() — the native installer's release lookup (SPEC.md §27.2 step 1)
-- ---------------------------------------------------------------------------

-- get(path, what) -> decoded | nil, message, hint, code
--
-- `what` names the request, so a 404 can say "<what> does not exist". A 404 is
-- 5 (there is nothing to install); every other failure is 4 — the API could not
-- answer (network, rate limit) or answered something the CLI cannot read.
local function get(path, what)
  local res, err = kwik.http.request("GET", api(path), {
    headers = {
      Accept = "application/vnd.github+json",
      ["User-Agent"] = "kwik-cli",
    },
  })
  if not res then
    return nil, "cannot reach the GitHub API for " .. M.REPO .. " (" .. tostring(err) .. ")",
      "check your network access, then retry", 4
  end
  if res.status == 404 then
    return nil, what .. " does not exist", "check the tag name, or install --plugin <file.tgz>", 5
  end
  if not res.ok then
    return nil, string.format("the GitHub API answered HTTP %d for %s", res.status, what),
      res.status == 403 and "the unauthenticated rate limit is per IP address; wait a few minutes and retry"
        or "try again; if it persists, the release API contract may have changed",
      4
  end

  local decoded, derr = kwik.json_decode(res.body)
  if decoded == nil then
    return nil, "the GitHub API returned unreadable JSON for " .. what .. ": " .. tostring(derr),
      "try again; if it persists, the release API contract may have changed", 4
  end
  return decoded
end

-- resolve(opts) -> {tag, asset, tarball_url, source, considered} | nil, message, hint, code
--
-- opts.tag pins one release. Otherwise the **newest release that publishes a
-- usable kwik5-plugin.tgz** wins, by walking `/releases` (the B2 guard: a
-- `/releases/latest` release can be the one published without the tarball).
-- Drafts and prereleases are not candidates; `--tag` accepts any release that
-- has a usable asset, because the pin is the user's own choice.
function M.resolve(opts)
  opts = opts or {}

  if opts.tag then
    local path = "/repos/" .. M.REPO .. "/releases/tags/" .. opts.tag
    local release, message, hint, code = get(path, "release " .. opts.tag)
    if not release then
      return nil, message, hint, code
    end
    local asset = asset_of(release)
    if not asset then
      return nil, string.format("release %s has no usable %s asset", tostring(release.tag_name or opts.tag), M.ASSET_NAME),
        "a usable asset carries a sha256 digest; pick another tag, or install --plugin <file.tgz>", 5
    end
    return {
      tag = release.tag_name or opts.tag,
      asset = asset,
      tarball_url = release.tarball_url,
      source = "tag",
      considered = 1,
    }
  end

  local releases, message, hint, code = get("/repos/" .. M.REPO .. "/releases?per_page=" .. M.API_PAGE,
    "the release list")
  if not releases then
    return nil, message, hint, code
  end
  if type(releases) ~= "table" then
    return nil, "the GitHub API returned no release list for " .. M.REPO,
      "try again; if it persists, the release API contract may have changed", 4
  end

  local considered = 0
  for _, release in ipairs(releases) do
    if not release.draft and not release.prerelease then
      considered = considered + 1
      local asset = asset_of(release)
      if asset then
        return {
          tag = release.tag_name,
          asset = asset,
          tarball_url = release.tarball_url,
          source = "newest",
          considered = considered,
        }
      end
    end
  end

  return nil, string.format("no release of %s publishes a usable %s asset (%d release(s) checked)",
      M.REPO, M.ASSET_NAME, considered),
    "this is SPEC.md B2: releases published without the plugin tarball; install a local one with --plugin <file.tgz>",
    5
end

return M
