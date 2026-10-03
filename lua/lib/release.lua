-- lib.release — the kwik5-project-template release channel.
--
-- Two halves live here. `latest()` and `diagnose_install_failure()` are what the
-- template's own update_kwik script needs: a tag and a reason for its failure.
-- `resolve()` is the native installer's (SPEC.md §27.2): the newest release that
-- actually publishes a usable `kwik5-plugin.tgz`, with the asset's url, size and
-- `sha256:` digest, so `kwik install` can pin and verify the download (D-L).
--
-- Note the asset name history: releases up to 20260214-1509 published
-- `plugin-kwik.tgz`, later ones publish `kwik5-plugin.tgz`.

local shell = require("lib.shell")

local M = {}

M.REPO = "kwiksher/kwik5-project-template"
M.API = "https://api.github.com"
M.EXPORTER_NAME = "com.kwiksher.kwik5.exporter_PS.ccx"
M.EXPORTER_URL = "https://github.com/" .. M.REPO .. "/releases/latest/download/" .. M.EXPORTER_NAME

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
-- re-uploaded asset under the same tag is visible (ISSUES #23). `has_plugin`
-- stays the plain name check — the fallback script installer verifies no digest,
-- so a release without one is still installable by it.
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

-- installer_command() -> the shell command that installs the modules, or nil + reason.
--
-- The fallback installer (SPEC.md §27.2 `--installer script`, SPEC.md D-E as
-- revised): the native path is `lib.install`, this picks the template's own
-- script. Windows has no script fallback — the template's `.bat` was removed
-- once the native installer covered Windows (Q5) — so this returns nil there and
-- `lib.install.check` refuses `--installer script` before it is reached.
function M.installer_command()
  if kwik.platform().os == "windows" then
    return nil, "the template's update_kwik.bat is gone; Windows uses the native installer"
  end
  if shell.available("bash") then
    return "bash update_kwik.sh"
  end
  return "sh update_kwik.sh"
end

-- diagnose_install_failure(root) -> explanation, advice, code | nil
--
-- The scripts report an empty download URL as "check your internet
-- connection", which sends people down the wrong path. This inspects the
-- project's own script and the release metadata to name the real cause, and
-- returns the exit code the cause deserves (SPEC.md §13):
--
--   4  the GitHub API could not be reached (network failure)
--   5  the release has no usable plugin asset
--   8  everything else — the installer itself failed
--
-- A nil explanation means there is nothing to add; the caller falls back to 8.
function M.diagnose_install_failure(root)
  local script_wants = nil
  for _, name in ipairs({ "update_kwik.sh" }) do
    local data = kwik.fs.read(root .. "/" .. name)
    if data then
      if data:find("kwik5%-plugin%.tgz") then
        script_wants = "kwik5-plugin.tgz"
      elseif data:find("plugin%-kwik%.tgz") then
        script_wants = "plugin-kwik.tgz"
      end
      if script_wants then
        break
      end
    end
  end

  local latest, err = M.latest()
  if not latest then
    return err, "check your network access; the installer downloads the plugin from GitHub", 4
  end

  local published = latest.has_plugin and "kwik5-plugin.tgz" or nil

  if script_wants == "plugin-kwik.tgz" and published == "kwik5-plugin.tgz" then
    return string.format(
      "the template's update_kwik script looks for 'plugin-kwik.tgz' but release %s publishes '%s'",
      tostring(latest.tag), published
    ), "this is the known asset-name mismatch (SPEC.md B1); update_kwik.sh must be fixed in kwik5-project-template", 8
  end

  if not latest.has_plugin then
    return string.format("release %s has no kwik5-plugin.tgz asset", tostring(latest.tag)),
      "this is SPEC.md B2: the release was published without the plugin tarball", 5
  end

  return nil
end

return M
