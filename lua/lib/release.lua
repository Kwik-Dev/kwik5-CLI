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

-- The GitHub account every release channel lives under. This is the single place
-- an owner is written (docs/ci-and-deploy.md §4 in kwik5-siteground): moving the
-- repositories to another organisation is a change to this line, plus the module
-- path in go.mod, which is an identity rather than a coordinate.
M.OWNER = "Kwik-Dev"

M.REPO = M.OWNER .. "/kwik5-project-template"
M.API = "https://api.github.com"
M.EXPORTER_NAME = "com.kwiksher.kwik5.exporter_PS.ccx"

-- The exporter is its own release channel (docs/ci-and-deploy.md §9.3 in
-- kwik5-siteground): `kwik5-exporter` builds the panel and publishes it, so the
-- tag names the panel's version instead of borrowing the template's snapshot.
-- The template's releases carried the `.ccx` until that split, and a project
-- updating across the cutover must not fail, so its URL stays as a fallback for
-- one release (§9.5 step 3 — "the old path stays as a fallback").
M.EXPORTER_REPO = M.OWNER .. "/kwik5-exporter"
M.EXPORTER_URL = "https://github.com/" .. M.EXPORTER_REPO .. "/releases/latest/download/" .. M.EXPORTER_NAME
M.EXPORTER_FALLBACK_URL = "https://github.com/" .. M.REPO .. "/releases/latest/download/" .. M.EXPORTER_NAME

-- The plugin tarball every install (native or scripted) needs.
M.ASSET_NAME = "kwik5-plugin.tgz"

-- ---------------------------------------------------------------------------
-- the four channels (docs/ci-and-deploy.md §9.3 and §9.6.1 in kwik5-siteground)
-- ---------------------------------------------------------------------------
--
-- One producer, one release, one fetch per artifact. This table is the single
-- place a coordinate lives: the move to `Kwik-Dev` (Phase 5) rewrites `repo` here
-- and nowhere else, which is the whole reason it exists.
--
--   tag    the shape a release tag has, so "latest" skips a channel's noise
--   asset  the file name inside the release, or a pattern when the name depends
--          on the platform (`cli`)
--
-- `template` publishes the skeleton (cloned, not downloaded) and `cli` is
-- resolved by the install scripts rather than by the CLI itself; both are in the
-- table because four channels that only partly exist is how the drift started.
M.CHANNELS = {
  cli = {
    name = "cli",
    repo = M.OWNER .. "/kwik5-CLI",
    tag = "^v%d",
    -- resolved per platform: kwik_<version>_<os>_<arch>.tar.gz (SPEC.md §16)
    asset_pattern = "^kwik_[^_]+_[^_]+_[^_]+\.tar\.gz$",
  },
  template = {
    name = "template",
    repo = M.OWNER .. "/kwik5-project-template",
    tag = "^%d%d%d%d%d%d%d%d%-",
    asset = "source",           -- GitHub's own archive; never an uploaded file
  },
  plugin = {
    name = "plugin",
    repo = M.OWNER .. "/kwik5-plugin",
    tag = "^%d%d%d%d%d%d%d%d%-",
    asset = "kwik5-plugin.tgz",
  },
  exporter = {
    name = "exporter",
    repo = M.OWNER .. "/kwik5-exporter",
    tag = "^v%d",
    asset = "com.kwiksher.kwik5.exporter_PS.ccx",
  },
}

--: The order `resolve` walks, per channel.
M.CHANNEL_ORDER = { "cli", "template", "plugin", "exporter" }

-- The one-release overlap (§9.5 step 3): until Phase 2 the template's releases
-- carried the plugin tarball and the panel, because no other repository published
-- them. A project created before the split must keep updating, so the old
-- repository stays as a *fallback* — reported, not silent (see
-- `download_exporter`), and removed one release after the new channels publish.
M.LEGACY_REPOS = {
  plugin = M.REPO,
  exporter = M.REPO,
}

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

-- matches(asset_name, spec) -> bool: exact name, or the channel's pattern when
-- the name depends on the platform (`cli`).
local function matches(asset_name, spec)
  if spec.asset then
    return asset_name == spec.asset
  end
  if spec.asset_pattern then
    return asset_name:match(spec.asset_pattern) ~= nil
  end
  return false
end

-- asset_of(release, spec) -> {name, url, digest, size} | nil
--
-- An asset is usable only when it carries a `sha256:` digest: D-L verifies every
-- download, so an asset the CLI cannot check is not an asset it can install. An
-- older release without the digest is simply skipped.
local function asset_of(release, spec)
  for _, asset in ipairs(release.assets or {}) do
    if matches(tostring(asset.name), spec) then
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

-- channel(name) -> spec | nil, err
function M.channel(name)
  local spec = M.CHANNELS[name]
  if not spec then
    return nil, string.format("unknown release channel %q (have: %s)",
      tostring(name), table.concat(M.CHANNEL_ORDER, ", "))
  end
  return spec
end

-- repos(channel) -> { primary, fallback? } — the repositories to try, in order.
function M.repos(channel)
  local spec = M.channel(channel)
  if not spec then
    return {}
  end
  local out = { spec.repo }
  local legacy = M.LEGACY_REPOS[channel]
  if legacy and legacy ~= spec.repo then
    out[#out + 1] = legacy
  end
  return out
end

-- api(path) -> the API base (the test override, or api.github.com) + path
local function api(path)
  local override = kwik.env(M.BASE_ENV)
  if override == nil or override == "" then
    return M.API .. path
  end
  return (override:gsub("/+$", "")) .. path
end

-- get(repo, path, what, opts) -> decoded | nil, message, hint, code
--
-- `what` names the request, so a 404 can say what does not exist. A 404 is 5
-- (there is nothing to install); every other failure is 4 — the API could not
-- answer (network, rate limit) or answered something the CLI cannot read.
--
-- `opts.etag` sends `If-None-Match`; a 304 comes back as `{ notModified = true,
-- etag = … }` rather than as an error, because "nothing changed" is the answer
-- the update cache wants (§9.7). A conditional request is only ever made by
-- `latest()`, i.e. by `doctor` / `version --check` / `update` — never by `run`.
local function get(repo, path, what, opts)
  opts = opts or {}
  local headers = {
    Accept = "application/vnd.github+json",
    ["User-Agent"] = "kwik-cli",
  }
  if opts.etag then
    headers["If-None-Match"] = opts.etag
  end

  local res, err = kwik.http.request("GET", api(path), { headers = headers })
  if not res then
    return nil, "cannot reach the GitHub API for " .. repo .. " (" .. tostring(err) .. ")",
      "check your network access, then retry", 4
  end
  if res.status == 304 then
    local h = res.headers or {}
    return { notModified = true, etag = h.Etag or h.etag }, nil, nil, nil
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

-- latest(channel, opts) -> { channel, repo, tag, has_asset, has_plugin, digest, etag } | nil, err
--
-- One release lookup for `doctor`, `version --check` and `new`'s recorded tag.
-- `has_plugin` is kept as an alias of `has_asset` because `doctor` asks that
-- question by that name for the plugin channel.
--
-- `opts.etag` makes it a conditional request (§9.7): an unchanged feed answers
-- 304 and costs no quota, which is what the 24-hour cache is built on.
function M.latest(channel, opts)
  if type(channel) == "table" then
    channel, opts = "plugin", channel
  end
  channel = channel or "plugin"
  opts = opts or {}

  local spec, cerr = M.channel(channel)
  if not spec then
    return nil, tostring(cerr)
  end

  local repo = spec.repo
  local release, message, hint, code = get(repo,
    "/repos/" .. repo .. "/releases/latest", "the latest release of " .. repo,
    { etag = opts.etag })

  -- The channel has not published anything yet: fall back to the repository that
  -- used to carry it, exactly like `resolve` does.
  if not release and #M.repos(channel) > 1 and code ~= 4 then
    local legacy = M.repos(channel)[2]
    release, message, hint, code = get(legacy,
      "/repos/" .. legacy .. "/releases/latest", "the latest release of " .. legacy)
    if release then
      repo = legacy
    end
  end
  if not release then
    -- The code matters to `plan()`: 5 means "this channel has not published
    -- anything" (benign, the project simply has no pin yet), 4 means the API could
    -- not answer (an outage or the rate limit), which is the one worth failing on.
    return nil, tostring(message), code
  end
  if release.notModified then
    return {
      channel = channel,
      repo = repo,
      notModified = true,
      etag = release.etag or opts.etag,
    }
  end

  local asset = asset_of(release, spec)
  local h = release.headers or {}

  return {
    channel = channel,
    repo = repo,
    tag = release.tag_name,
    has_asset = asset ~= nil,
    has_plugin = asset ~= nil,
    digest = asset and asset.digest or nil,
    etag = h.Etag or h.etag,
  }
end

-- ---------------------------------------------------------------------------
-- resolve() — one channel's installable release (SPEC.md §27.2 step 1)
-- ---------------------------------------------------------------------------

-- asset_of_any(release, spec) -> asset | the release itself for `source`
--
-- The template channel has no uploaded asset: its "artifact" is the tag plus a
-- commit (§9.6.3 pins the template by commit, not by digest), so the release is
-- what a caller needs, not a file inside it.
local function asset_of_any(release, spec)
  if spec.asset == "source" then
    return {
      name = "source",
      url = release.zipball_url or release.tarball_url,
      digest = nil,
      size = nil,
      source = true,
    }
  end
  return asset_of(release, spec)
end

-- resolve(channel, spec) -> { channel, repo, tag, asset, tarball_url, source, considered } | nil, msg, hint, code
--
-- `channel` is one of M.CHANNEL_ORDER; `resolve({tag = …})` still means the
-- plugin channel, which is what the installer and the existing specs call.
--
-- `spec.tag` pins one release. Otherwise the **newest release that publishes a
-- usable asset for that channel** wins, by walking `/releases` (the B2 guard: a
-- `/releases/latest` release can be the one published without the asset). Drafts
-- and prereleases are not candidates; `--tag` accepts any release that has the
-- asset, because the pin is the user's own choice.
--
-- When the channel's own repository has nothing usable, the repository that used
-- to publish it is tried (§9.5 step 3) and `source` says so. The version *inside*
-- the artifact is not read here — that happens after the download, where the
-- digest and the version file are verified together (§9.6.4 step 4).
function M.resolve(channel, spec)
  -- `resolve({ tag = … })` is the shape the installer has always used, so a table
  -- in the first position means "the plugin channel, these options".
  if type(channel) == "table" then
    local opts = channel
    channel = "plugin"
    spec = opts
  end
  channel = channel or "plugin"
  spec = spec or {}

  local chan, cerr = M.channel(channel)
  if not chan then
    return nil, tostring(cerr), nil, 1
  end

  local repos_to_try = M.repos(channel)
  local primary = repos_to_try[1]
  local failures = {}

  for index, repo in ipairs(repos_to_try) do
    local found, message, hint, code

    if spec.tag then
      local release, m, h, c = get(repo, "/repos/" .. repo .. "/releases/tags/" .. tostring(spec.tag),
        "release " .. tostring(spec.tag) .. " of " .. repo)
      if not release then
        found, message, hint, code = nil, m, h, c
      else
        local asset = asset_of_any(release, chan)
        if asset then
          return {
            channel = channel,
            repo = repo,
            tag = release.tag_name or spec.tag,
            asset = asset,
            tarball_url = release.tarball_url,
            source = index == 1 and "tag" or "tag-legacy",
            considered = 1,
          }
        end
        found = nil
        message = string.format("release %s of %s has no usable %s",
          tostring(release.tag_name or spec.tag), repo,
          chan.asset or chan.asset_pattern or "asset")
        hint = "a usable asset carries a sha256 digest; pick another tag, or install --plugin <file.tgz>"
        code = 5
      end
    else
      local releases, m, h, c = get(repo, "/repos/" .. repo .. "/releases?per_page=" .. M.API_PAGE,
        "the release list of " .. repo)
      if not releases then
        found, message, hint, code = nil, m, h, c
      elseif type(releases) ~= "table" then
        found = nil
        message = "the GitHub API returned no release list for " .. repo
        hint = "try again; if it persists, the release API contract may have changed"
        code = 4
      else
        local considered = 0
        for _, release in ipairs(releases) do
          if not release.draft and not release.prerelease then
            considered = considered + 1
            local asset = asset_of_any(release, chan)
            if asset then
              return {
                channel = channel,
                repo = repo,
                tag = release.tag_name,
                asset = asset,
                tarball_url = release.tarball_url,
                source = index == 1 and "newest" or "newest-legacy",
                considered = considered,
              }
            end
          end
        end
        found = nil
        message = string.format("no release of %s publishes a usable %s asset (%d release(s) checked)",
          repo, chan.asset or chan.asset_pattern or "matching", considered)
        hint = "this is SPEC.md B2: releases published without the asset; install a local one with --plugin <file.tgz>"
        code = 5
      end
    end

    failures[#failures + 1] = { repo = repo, message = message, hint = hint, code = code }
  end

  -- Nothing worked. The primary's diagnosis is the answer; if a fallback was
  -- tried, say so, because "no release of <new repo> has the asset" and "and the
  -- old repository did not either" are different states.
  local first = failures[1] or {}
  local lines = { tostring(first.message) }
  if #failures > 1 then
    lines[#lines + 1] = string.format("(the fallback %s did not have it either: %s)",
      tostring(failures[2].repo), tostring(failures[2].message))
  end
  return nil, table.concat(lines, " "), first.hint, first.code or 5
end

-- ---------------------------------------------------------------------------
-- plan() — the four channels, side by side (§9.6.4 steps 1-2)
-- ---------------------------------------------------------------------------

--: What an action means in the table `kwik update --check` prints.
--:
--:   keep     installed and available agree
--:   update   the channel publishes something else
--:   record   the project has no pin for it yet (a migrated v1 exporter, say)
--:   unknown  the channel could not be read; the row says why
M.ACTIONS = { "keep", "update", "record", "unknown" }

-- installed_of(channel, manifest) -> { pin, note } — what this project records.
local function installed_of(channel, manifest)
  local pin = manifest[channel]
  if type(pin) ~= "table" then
    -- v1 projects had no exporter pin and a string `cli`; the migration fixes the
    -- latter, and the former stays missing until an update fills it in.
    return nil, "not pinned"
  end
  if channel == "cli" then
    return pin.version, nil
  end
  if channel == "template" then
    -- the template is pinned by commit; a tag is only recorded once a v2 write
    -- has happened, so the commit is the readable identity
    return pin.commit or pin.tag, pin.tag and nil or "commit only"
  end
  return pin.tag, pin.digest
end

-- plan(manifest, opts) -> rows, worst
--
-- One row per channel: what the project has, what the channel publishes, and the
-- action between them. `opts.resolve(channel)` is injectable so the table can be
-- tested without a network; by default it is `latest()`.
--
-- `worst` is the exit-code half of §9.6.7: 0 when nothing would change, 1 when
-- something would, 4 when a channel could not be read at all. `--check` reports it
-- and never writes.
function M.plan(manifest, opts)
  opts = opts or {}
  manifest = manifest or {}
  local resolver = opts.resolve or function(channel, spec)
    return M.latest(channel, spec)
  end
  local only = opts.only

  local rows = {}
  local worst, changed, unknown = 0, 0, 0

  for _, channel in ipairs(M.CHANNEL_ORDER) do
    if not only or only == channel then
      local installed, note = installed_of(channel, manifest)
      local available, err, code = resolver(channel)
      local row = {
        channel = channel,
        installed = installed,
        note = note,
        available = available and (channel == "cli" and tostring(available.tag):gsub("^v", "")
          or (channel == "template" and available.tag or available.tag)) or nil,
        digest = available and available.digest or nil,
        pinned = type(manifest[channel]) == "table" and manifest[channel].digest or nil,
      }

      if not available then
        row.action = "unknown"
        unknown = unknown + 1
        if code == 4 then
          -- the API could not answer: that is an outage, not a state
          row.reason = "unreachable"
          row.detail = tostring(err or "")
          worst = 4
        else
          -- nothing published on that channel yet (404), which is a fact about the
          -- channel rather than a failure of this command
          row.reason = "not published"
          row.detail = tostring(err or "")
        end
      elseif installed == nil then
        row.action = "record"
        changed = changed + 1
      elseif channel == "cli" then
        row.action = tostring(row.available) == tostring(installed) and "keep" or "update"
      elseif channel == "template" then
        -- the skeleton is not installed by `update`: it is the tag the project was
        -- created from, so a different tag means "recreate", which is 3.x policy
        -- and not something this table performs
        row.action = "keep"
      else
        -- a re-uploaded asset under the same tag is the ISSUES #23 case, so equal
        -- tags with different digests still counts as a change
        if tostring(row.available) == tostring(installed)
          and (row.pinned == nil or row.digest == nil or row.pinned == row.digest) then
          row.action = "keep"
        else
          row.action = "update"
        end
      end

      if row.action == "update" then
        changed = changed + 1
        worst = math.max(worst, 1)
      end

      rows[#rows + 1] = row
    end
  end

  return rows, worst, { changed = changed, unknown = unknown }
end

-- ---------------------------------------------------------------------------
-- the declared contract (§9.6.5): what an artifact says about itself
-- ---------------------------------------------------------------------------
--
-- Three artifacts can declare a floor, and until now nothing read any of them:
--
--   plugin    version.txt **inside the tarball**  -> version, requires.cli
--   template  version.txt as a release asset      -> version, requires.cli
--   exporter  version.txt as a release asset      -> version, protocol, requires.cli
--
-- The mailbox protocol is the sharp case: `lib/exporter.lua` already compares the
-- *running* panel's heartbeat with `M.PROTOCOL`, but an old panel and a new CLI
-- could sit in a project together for days before anyone opened Photoshop. The
-- declared number is what `doctor` can check without the panel running.
--
-- Format (one `key=value` per line, `#` comments, unknown keys ignored):
--
--   version=20261127-1200
--   requires.cli=>=0.1.0
--   protocol=1

--: The requirement forms this CLI understands. Anything else is reported, not
--: guessed at: a floor it cannot parse is a floor it cannot honour.
M.REQUIREMENT_OPS = { ">=", "==", ">" }

local function op_supported(op)
  for _, known in ipairs(M.REQUIREMENT_OPS) do
    if known == op then
      return true
    end
  end
  return false
end

-- parse_version_file(text) -> table | nil, err
--
-- Keys are normalised so `requires.cli` is reachable as `requires_cli`.
function M.parse_version_file(text)
  local out = {}
  for line in tostring(text or ""):gmatch("[^\r\n]+") do
    local body = line:gsub("^%s+", "")
    if body ~= "" and body:sub(1, 1) ~= "#" then
      local key, value = body:match("^([%w%._%-]+)%s*=%s*(.-)%s*$")
      if key then
        out[(key:gsub("%.", "_"))] = value
      end
    end
  end
  if out.version == nil then
    return nil, "no version= line"
  end
  return out
end

-- version_at_least(actual, floor) -> bool
--
-- Semver-ish, because two of the four channels use snapshot tags rather than
-- semver: compare numeric parts in order, and fall back to the string comparison
-- when a part is not a number. `v` prefixes are stripped, so `v0.1.0` == `0.1.0`.
function M.version_at_least(actual, floor)
  local function parts(v)
    local out = {}
    for n in tostring(v or ""):gsub("^v", ""):gmatch("%d+") do
      out[#out + 1] = tonumber(n)
    end
    return out
  end

  local a, b = parts(actual), parts(floor)

  -- A floor with no numbers in it cannot be honoured, and an *actual* version with
  -- none cannot prove anything: comparing the strings would have said
  -- "test" >= "99.0.0" (0x74 > 0x39) and let an unreadable floor pass. A dev build
  -- with no version has to be allowed through — refusing it would break every local
  -- build — so the two cases are deliberately different.
  if #b == 0 then
    return false
  end
  if #a == 0 then
    return true
  end
  for i = 1, math.max(#a, #b) do
    local x, y = a[i] or 0, b[i] or 0
    if x ~= y then
      return x > y
    end
  end
  return true
end

-- requirement_met(requirement, actual) -> ok, detail
--
-- `requirement` is the value of `requires.cli`, e.g. `>=0.1.0`. Only a floor is
-- understood (`>=`, `>`, `==`, or a bare version meaning "at least this one"):
-- a ceiling like `<0.2` would be a different promise, and silently treating it as
-- a floor is worse than saying it cannot be honoured.
function M.requirement_met(requirement, actual)
  if requirement == nil or requirement == "" then
    return true, "nothing required"
  end

  local text = tostring(requirement):gsub("^%s+", ""):gsub("%s+$", "")
  local op, floor = text:match("^(%>=)(.*)$")
  if not op then
    op, floor = text:match("^(==)(.*)$")
  end
  if not op then
    op, floor = text:match("^(>)(.*)$")
  end
  if op then
    floor = floor:gsub("^%s+", ""):gsub("%s+$", "")
  elseif text:match("^v?%d") then
    -- a bare version is the historical way of saying "at least"
    op, floor = ">=", text
  else
    return false, string.format("cannot read the requirement %q", text)
  end

  if not op_supported(op) then
    return false, string.format("cannot honour the requirement %q (only a floor)", text)
  end
  if actual == nil then
    return false, string.format("requires %s%s, and none is recorded", op, floor)
  end
  if op == ">" then
    local greater = M.version_at_least(actual, floor) and tostring(actual) ~= tostring(floor)
    return greater, string.format("requires >%s", floor)
  end
  return M.version_at_least(actual, floor), string.format("requires %s%s", op, floor)
end

-- compat(env) -> rows, ok
--
-- `env` is what the project has: { cli, plugin, template, exporter }, each either
-- a parsed version table (from parse_version_file) or a plain version string. The
-- protocol is checked against `lib.exporter`'s, which is the CLI's side of the
-- mailbox and already used by the runtime heartbeat.
function M.compat(env)
  env = env or {}
  local rows = {}
  local ok = true

  local function as_table(v)
    if type(v) == "table" then
      return v
    end
    return { version = v }
  end

  local cli = tostring(env.cli or "")
  local checks = {
    { rule = "plugin needs kwik", declared = as_table(env.plugin).requires_cli, actual = cli },
    { rule = "template needs kwik", declared = as_table(env.template).requires_cli, actual = cli },
    {
      rule = "template needs plugin",
      declared = as_table(env.template).requires_plugin,
      actual = type(env.plugin) == "table" and env.plugin.version or nil,
    },
  }

  for _, check in ipairs(checks) do
    local met, detail = M.requirement_met(check.declared, check.actual)
    rows[#rows + 1] = {
      rule = check.rule,
      declared = check.declared,
      actual = check.actual,
      ok = met,
      detail = detail,
    }
    if check.declared ~= nil and not met then
      ok = false
    end
  end

  -- The mailbox protocol is an equality, not a floor: two versions of one wire
  -- format either agree or they do not.
  local declared_protocol = tonumber(as_table(env.exporter).protocol)
  local cli_protocol = require("lib.exporter").PROTOCOL
  if declared_protocol ~= nil then
    local same = declared_protocol == cli_protocol
    rows[#rows + 1] = {
      rule = "panel protocol",
      declared = declared_protocol,
      actual = cli_protocol,
      ok = same,
      detail = same and string.format("protocol %d agrees", cli_protocol)
        or string.format("the panel speaks protocol %d, this CLI speaks %d",
          declared_protocol, cli_protocol),
    }
    if not same then
      ok = false
    end
  end

  return rows, ok
end

return M
