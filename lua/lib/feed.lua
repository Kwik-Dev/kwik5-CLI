-- lib.feed — the update notification feed (docs/ci-and-deploy.md §9.7).
--
-- One file, `versions.json`, served from `raw.githubusercontent.com`: **one** GET
-- with an ETag instead of four API calls, which is what lets an update hint exist
-- without making `kwik run` phone home. It is a notification feed, not an install
-- source — the pins a project installs still come from each repository's own
-- release (§9.3), so the feed can be stale without anything being wrong.
--
-- The rules that make it safe, all from §9.7.2:
--
--   * only `doctor`, `version --check` and `update` ever read it; every other
--     command reads nothing and prints nothing;
--   * the cache lives at `~/.kwik/update-check.json` — per machine, because the CLI
--     version is per machine while the four project pins live in `.kwik/project.json`;
--   * it is honoured for 24 hours, so a developer working offline sees the same
--     answer all day;
--   * `KWIK_NO_UPDATE_CHECK`, `CI` and `KWIK_OFFLINE` suppress it entirely, and a
--     passive hint never changes an exit code — a stale feed must not fail a build.
--
-- Nothing here is fatal. A private repository, a missing file, a network that is
-- not there: all of it degrades to "no hint", because a notification that can break
-- a command is worse than no notification.

local log = require("lib.log")
local release = require("lib.release")
local shell = require("lib.shell")

local M = {}

--: Where the feed lives. `kwik5-CLI` publishes it (2.5 in the siteground issue),
--: and `KWIK_FEED_URL` overrides it, which is how the specs run without a network.
-- Served from the CLI's own repository, so it follows the channel table rather than
-- naming an owner a second time.
M.DEFAULT_URL = string.format("https://raw.githubusercontent.com/%s/main/versions.json",
  release.channel("cli").repo)

--: How long a cached answer is trusted (§9.7.2).
M.TTL_SECONDS = 24 * 60 * 60

--: The channels the feed carries, in the order they are reported.
M.CHANNELS = { "cli", "template", "plugin", "exporter" }

--: The env vars that mean "do not check" (§9.7.2). `CI` alone is enough: a build
--: machine has no use for a hint and no patience for the latency.
M.SUPPRESS = { "KWIK_NO_UPDATE_CHECK", "CI", "KWIK_OFFLINE" }

-- suppressed(env) -> reason | nil
--
-- `env` is a seam, not a convenience: Lua cannot set the process environment, so a spec that wants to
-- prove "CI suppresses the check" has to inject one. Without it the rule could only be tested by being
-- inside CI — which is exactly how three specs spent five days red on a runner where `CI` is set
-- (kwik5-CLI#21).
function M.suppressed(env)
  -- A plain table is the convenient seam (`{ CI = "1" }`), a function the general one, and nothing means
  -- the process environment. Reading `kwik.env` stays the default, so the CLI's behaviour is unchanged.
  local get = kwik.env
  if type(env) == "table" then
    get = function(name) return env[name] end
  elseif type(env) == "function" then
    get = env
  end
  for _, name in ipairs(M.SUPPRESS) do
    local value = get(name)
    if value ~= nil and value ~= "" and value ~= "0" and value ~= "false" then
      return name
    end
  end
  return nil
end

-- dir(opts) -> the machine-wide cache directory. `opts.dir` exists so a spec can
-- keep its cache in a throwaway tree instead of the real home directory.
function M.dir(opts)
  if opts and opts.dir then
    return opts.dir
  end
  local home = kwik.env("HOME") or kwik.env("USERPROFILE") or "."
  return home .. "/.kwik"
end

function M.cache_path(opts)
  return M.dir(opts) .. "/update-check.json"
end

-- url() -> the feed's address, honouring the test override.
function M.url()
  local override = kwik.env("KWIK_FEED_URL")
  if override ~= nil and override ~= "" then
    return override
  end
  return M.DEFAULT_URL
end

-- ---------------------------------------------------------------------------
-- the cache
-- ---------------------------------------------------------------------------

-- cache() -> { checkedAt, feed, etag } | nil
function M.cache(opts)
  local raw = kwik.fs.read(M.cache_path(opts))
  if not raw then
    return nil
  end
  local decoded = kwik.json_decode(raw)
  if type(decoded) ~= "table" or type(decoded.feed) ~= "table" then
    return nil
  end
  return decoded
end

-- age_seconds(cache) -> number | nil. `checkedAt` is ISO-8601 UTC, and the clock
-- is asked for through the shell rather than assumed, because Lua's own `os.time`
-- is local time and a timezone would make the TTL lie.
function M.age_seconds(entry)
  local stamp = entry and entry.checkedEpoch
  local now = os.time()
  if type(stamp) ~= "number" then
    return nil
  end
  return now - stamp
end

function M.fresh(entry)
  local age = M.age_seconds(entry)
  return age ~= nil and age >= 0 and age < M.TTL_SECONDS
end

local function save(entry, opts)
  kwik.fs.mkdir(M.dir(opts))
  local encoded = kwik.json_encode(entry)
  if not encoded then
    return false
  end
  return kwik.fs.write(M.cache_path(opts), encoded .. "\n") ~= nil
end

-- ---------------------------------------------------------------------------
-- reading the feed
-- ---------------------------------------------------------------------------

-- refresh(opts) -> feed | nil, reason
--
-- opts.force    ignore the cache's age (still sends If-None-Match)
-- opts.request  the request primitive, injectable for the specs
--
-- Returns the feed as delivered or cached. `reason` explains the absence: a
-- suppression, an unreachable host, a feed that is not there, or a body that is
-- not the shape §9.7.2 describes.
function M.refresh(opts)
  opts = opts or {}

  local suppressed = M.suppressed(opts.env)
  if suppressed and not opts.force then
    return nil, "suppressed by " .. suppressed
  end

  local entry = M.cache(opts)
  if entry and M.fresh(entry) and not opts.force then
    return entry.feed, nil, "cache"
  end

  local request = opts.request or function(method, url, o)
    return kwik.http.request(method, url, o)
  end

  local headers = { ["User-Agent"] = "kwik-cli" }
  if entry and entry.etag then
    headers["If-None-Match"] = entry.etag
  end

  local res, err = request("GET", M.url(), { headers = headers, timeout = 10 })
  if not res then
    -- Keep whatever the cache holds: a stale answer beats no answer, and neither
    -- is worth a warning on a path a person is using to get work done.
    if entry then
      return entry.feed, nil, "cache (offline: " .. tostring(err) .. ")"
    end
    return nil, "cannot reach the feed (" .. tostring(err) .. ")"
  end

  if res.status == 304 and entry then
    entry.checkedEpoch = os.time()
    save(entry, opts)
    return entry.feed, nil, "cache"
  end

  if not res.ok then
    if entry then
      return entry.feed, nil, string.format("cache (feed answered HTTP %d)", res.status)
    end
    return nil, string.format("the feed answered HTTP %d", res.status)
  end

  local decoded = kwik.json_decode(res.body or "")
  if type(decoded) ~= "table" then
    return nil, "the feed is not JSON"
  end
  -- A feed with none of the four keys is not this contract; ignore it rather than
  -- reporting four "unknown" rows.
  local known = false
  for _, channel in ipairs(M.CHANNELS) do
    if decoded[channel] ~= nil then
      known = true
    end
  end
  if not known then
    return nil, "the feed carries none of the four channels"
  end

  save({
    checkedAt = os.date("!%Y-%m-%dT%H:%M:%SZ"),
    checkedEpoch = os.time(),
    etag = res.headers and (res.headers.Etag or res.headers.etag) or nil,
    feed = decoded,
  }, opts)
  return decoded, nil, "network"
end

-- latest(feed, channel) -> tag | nil
function M.latest(feed, channel)
  if type(feed) ~= "table" then
    return nil
  end
  local value = feed[channel]
  if value == nil then
    return nil
  end
  return tostring(value)
end

-- is_newer(available, installed) -> bool
--
-- The feed carries a release **tag** and the project carries a bare version:
-- `v0.2.0` against `0.2.0`. Comparing those as strings made every
-- `kwik version --check` announce the CLI it is running as newer than itself
-- (measured on v0.2.0, the first release after the check shipped), and a string
-- compare would also call 0.9.0 newer than 0.10.0.
--
-- `release.version_at_least` already reads both shapes — the `v`, and the numeric
-- parts rather than their text — so the question is asked as "is the installed
-- version at least what the feed offers". If it is, there is nothing newer, and
-- two different spellings of one release are not an update.
local function is_newer(available, installed)
  if available == nil or installed == nil then
    return false
  end
  if not tostring(available):match("%d") then
    return false -- an unreadable feed value proves nothing
  end
  return not release.version_at_least(tostring(installed), tostring(available))
end

-- report(feed, installed) -> rows
--
-- `installed` is the project's four pins. A row only says "newer" when both sides
-- exist and the feed is ahead of what is installed: the feed has no idea what a
-- project pinned, so silence is the only honest answer when it does not know.
function M.report(feed, installed)
  installed = installed or {}
  local rows = {}
  for _, channel in ipairs(M.CHANNELS) do
    local available = M.latest(feed, channel)
    local have = installed[channel]
    rows[#rows + 1] = {
      channel = channel,
      installed = have,
      feed = available,
      newer = is_newer(available, have),
    }
  end
  return rows
end

return M
