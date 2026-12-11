-- lib.cloud — the Kwik Cloud client: where the key lives, what a status code means.
--
-- This is the ONLY module that knows an HTTP status code exists (docs/TUI-PLAN.md
-- §7). Commands and, later, TUI screens ask for an outcome and get back one of
-- five words: ok / unauthorized / refused / offline / failed / unavailable.
-- `unavailable` is the service saying "not now" (Polar rate-limited us, 503): retry, do not
-- re-key. It is kept apart from `unauthorized`, which is a verdict about the key. Uniform refusals are
-- what make the wizard's failure screens possible at all.
--
-- Contract (kwik5-cloud docs, D13 + §5.1):
--   GET  /v1/credits        -> { credits_available, credit_usd, top_up_url, tools[] }
--   POST /v1/jobs           -> 202 { job_id, state, credits_estimated, credits_available }
--                              402 { error="insufficient_credits", estimated_cost, top_up_url }
--   GET  /v1/jobs/<id>      -> { job_id, state, live_state, progress, credits_charged, output_url }
--                              `live_state` is RunPod's answer at read time; `progress` is what the
--                              worker last wrote (`{stage,label,done,total,at}`, null before the
--                              channel's first report). `state` stays the ledger's own.
--   POST /v1/jobs/<id>/settle   (admin only — not used by the CLI)
--
-- The key is never in argv (it lands in `ps` and shell history), never logged, and
-- never placed in a frame: `fingerprint()` is all the UI ever sees.


-- The host's JSON functions, not a Lua module: `kwik.json_decode` raises on bad
-- input, so everything here goes through pcall and treats a bad body as a string.
local function decode(text)
  local ok, value = pcall(kwik.json_decode, text)
  if not ok then return nil, tostring(value) end
  return value, nil
end

local function encode(value) return kwik.json_encode(value) end

local M = {}

-- The deployed Worker's own hostname. `api.kwiksher.com` is NOT it: that name is a route on a
-- Cloudflare zone, and this domain's nameservers are SiteGround's, so it has no DNS answer and no
-- Worker route — defaulting to it made a first `kwik cloud login` fail as "offline" for everyone
-- (kwik5-cloud docs/DEPLOY.md §0.5, Option A). When the zone does move to Cloudflare, this is the
-- one line to change; `kwik cloud login --endpoint` and KWIK_CLOUD_URL stay the overrides.
M.DEFAULT_ENDPOINT = "https://kwik5-cloud-api.kwiksher.workers.dev"

-- Test seams. `_transport` replaces the host socket; `_home` replaces the support
-- directory. Both exist because a spec cannot set environment variables, and a
-- cloud client that can only be tested against the network is not tested.
M._transport = nil
M._home = nil

-- ── where the key lives ──────────────────────────────────────────────────────

function M.support_dir()
  if M._home then return M._home end
  local home = kwik.env("KWIK_HOME")
  if home and home ~= "" then return home end
  local h = kwik.env("HOME") or "/tmp"
  local platform = kwik.platform()
  if platform.os == "darwin" then
    return h .. "/Library/Application Support/kwik"
  end
  local xdg = kwik.env("XDG_CONFIG_HOME")
  if xdg and xdg ~= "" then return xdg .. "/kwik" end
  return h .. "/.config/kwik"
end

function M.config_path() return M.support_dir() .. "/cloud.json" end
function M.jobs_path() return M.support_dir() .. "/jobs.json" end

function M.endpoint()
  local override = kwik.env("KWIK_CLOUD_URL")
  if override and override ~= "" then return (override:gsub("/+$", "")) end
  local cfg = M.load()
  return (cfg and cfg.endpoint) or M.DEFAULT_ENDPOINT
end

function M.load()
  local path = M.config_path()
  if not kwik.fs.exists(path) then return nil end
  local decoded = decode(kwik.fs.read(path))
  if type(decoded) ~= "table" then return nil end
  return decoded
end

function M.save(cfg)
  -- One canonical form on disk: a stored trailing slash would make `cloud.endpoint()` disagree
  -- with the env override (which strips it) and print an endpoint the user never typed.
  if type(cfg.endpoint) == "string" then cfg.endpoint = cfg.endpoint:gsub("/+$", "") end
  kwik.fs.mkdir(M.support_dir())
  local path = M.config_path()
  kwik.fs.write(path, encode(cfg))
  -- 0600: readable by this user only. The chmod is a shell call because the host
  -- fs surface has no mode setter, and a world-readable key is a real incident.
  kwik.exec("chmod 600 '" .. path:gsub("'", "'\\''") .. "'")
  return path
end

function M.clear()
  local path = M.config_path()
  if kwik.fs.exists(path) then
    kwik.fs.write(path, "{}")
    kwik.exec("rm -f '" .. path:gsub("'", "'\\''") .. "'")
  end
  return true
end

function M.fingerprint(key)
  if type(key) ~= "string" or #key < 4 then return "(none)" end
  return "key:…" .. key:sub(-4)
end

-- ── the transport ────────────────────────────────────────────────────────────

local function send(method, url, opts)
  if M._transport then return M._transport(method, url, opts) end
  return kwik.http.request(method, url, opts)
end

-- request(path, opts) -> { status, ok, body, error }
-- `opts` : { method="GET"|"POST", body=<table|string>, key=<string>, timeout=<s> }
function M.request(path, opts)
  opts = opts or {}
  local headers = { ["content-type"] = "application/json" }
  if opts.key and opts.key ~= "" then
    headers["authorization"] = "Bearer " .. opts.key
  end
  -- The ledger refuses a submit without one (it is how a retry avoids paying
  -- twice), so the header is part of the call, not the caller's problem.
  if opts.idempotency_key and opts.idempotency_key ~= "" then
    headers["idempotency-key"] = opts.idempotency_key
  end

  -- `opts.endpoint` exists for one caller: `kwik cloud login --endpoint <url>` must validate the
  -- key against the endpoint it is about to store, not against whatever is stored today (that is
  -- how a login against a fresh deployment reported "cannot reach http://localhost:8787").
  local base = (opts.endpoint and opts.endpoint ~= "" and opts.endpoint) or M.endpoint()
  local res, err = send(opts.method or "GET", (base:gsub("/+$", "")) .. path, {
    headers = headers,
    body = opts.body,
    timeout = opts.timeout or 30,
  })
  if not res then
    return { status = 0, ok = false, offline = true, error = tostring(err or "network error") }
  end

  if opts.raw then
    return { status = res.status, ok = res.ok == true, text = res.body or "" }
  end

  local body = nil
  if type(res.body) == "string" and res.body ~= "" then
    local decoded, derr = decode(res.body)
    body = decoded
    if decoded == nil then body = { raw = res.body, decode_error = tostring(derr) } end
  end

  return { status = res.status, ok = res.ok == true, body = body or {} }
end

-- ── the four outcomes ────────────────────────────────────────────────────────

function M.classify(res)
  if res.offline then
    return { kind = "offline", message = "cannot reach " .. M.endpoint(), hint = res.error }
  end
  local b = res.body or {}
  if res.status == 401 then
    return {
      kind = "unauthorized",
      message = "that key is not a licence key (401)",
      hint = b.message,
    }
  end
  if res.status == 402 then
    return {
      kind = "refused",
      message = string.format(
        "needs %s credits, you have %s",
        tostring(b.estimated_cost or "?"),
        tostring(b.credits_available or 0)
      ),
      hint = b.top_up_url and ("top up: " .. tostring(b.top_up_url)) or nil,
      detail = b,
    }
  end
  if res.status == 409 then
    return { kind = "failed", message = b.message or "conflict", detail = b }
  end
  if res.status == 400 then
    return { kind = "failed", message = b.message or "the request was rejected", detail = b }
  end
  -- 503 `licence_check_unavailable`: Polar could not answer, and this is a fact about the
  -- service, not about the key. Measured 2026-12-10: Polar allows 3 unauthenticated
  -- validations per second and a Worker's egress IP is shared, so the budget can be gone for
  -- a quarter of an hour. Saying "the service returned 503" would leave a user retrying
  -- blindly; `retry_after` is the only number that makes the wait actionable, so it gets its
  -- own kind rather than being folded into `failed`.
  if res.status == 503 then
    local retry = tonumber(b.retry_after)
    local wait = retry and retry > 0 and string.format("retry in %ds", math.ceil(retry)) or "retry shortly"
    return {
      kind = "unavailable",
      message = "the licence service is busy — " .. wait,
      hint = b.message,
      retry_after = retry,
      detail = b,
    }
  end
  if not res.ok then
    return {
      kind = "failed",
      message = string.format("the service returned %d", res.status),
      detail = b,
    }
  end
  return { kind = "ok", detail = b }
end

-- ── the calls the commands need ──────────────────────────────────────────────

function M.credits(key, endpoint)
  return M.request("/v1/credits", { method = "GET", key = key, endpoint = endpoint })
end

-- A key that is stable for one invocation and unique across invocations: a
-- network-level retry of the *same* command must replay (and cost nothing), while
-- running the command again is a deliberate new job.
function M.new_idempotency_key(seed)
  return string.format("kwik-%d-%06d", os.time(), math.floor((os.clock() % 1) * 1e6))
    .. (seed and ("-" .. tostring(seed):sub(1, 8)) or "")
end

function M.submit(key, payload, idempotency_key)
  return M.request("/v1/jobs", {
    method = "POST",
    key = key,
    body = payload,
    idempotency_key = idempotency_key,
  })
end

function M.job(key, id)
  return M.request("/v1/jobs/" .. tostring(id), { method = "GET", key = key })
end

-- ── a local record of what we submitted ──────────────────────────────────────
--
-- The API deliberately has no "list my jobs" endpoint (every read is scoped to one
-- id, so nothing can enumerate a customer's work), so `kwik cloud jobs` reads the
-- ids this machine submitted. Capped: this is a convenience log, not a ledger.

M.JOBS_MAX = 200

local function read_jobs()
  local path = M.jobs_path()
  if not kwik.fs.exists(path) then return {} end
  local decoded = decode(kwik.fs.read(path))
  if type(decoded) ~= "table" then return {} end
  return decoded
end

function M.jobs() return read_jobs() end

function M.record_job(entry)
  local jobs = read_jobs()
  table.insert(jobs, 1, entry)
  while #jobs > M.JOBS_MAX do table.remove(jobs) end
  kwik.fs.mkdir(M.support_dir())
  kwik.fs.write(M.jobs_path(), encode(jobs))
  return entry
end

function M.update_job(id, patch)
  local jobs = read_jobs()
  for _, job in ipairs(jobs) do
    if job.id == id then
      for k, v in pairs(patch) do job[k] = v end
    end
  end
  kwik.fs.write(M.jobs_path(), encode(jobs))
  return jobs
end

-- ── price list, for `cloud credits` and the wizard ───────────────────────────

function M.prices(body)
  local out = {}
  for _, tool in ipairs((body and body.tools) or {}) do
    out[#out + 1] = {
      tool = tool.tool,
      credits = tool.credits_per_unit,
      unit = tool.unit,
    }
  end
  return out
end

-- Credits per unit, offline (decisions.md D13, D15, D17). The server is authoritative
-- and `cloud credits` prints its own list; this table exists so a command can quote a
-- price *before* it can reach the server — a dry run, and the wizard's render screen.
-- Two implementations of "what does a page cost" is how the wizard came to price a
-- render at 0 while the CLI priced it at 2, so both read this one.
--
-- Every entry must equal the decision log, and a spec asserts that (`cloud_price_spec`),
-- because a wrong number here is silent: nothing crashes, the quote is just wrong.
-- `video_clip` was 20 until 2026-11-28 — four times D13's 5, and unread by any command
-- at the time, which is exactly how it would have shipped unnoticed into the first
-- feature that priced a clip offline.
M.CREDITS_PER_UNIT = {
  cast_render = 2,   -- per image (D13)
  tts_speak = 1,     -- per started minute of speech (D13)
  music_bed = 1,     -- per started minute (D15)
  video_clip = 5,    -- per second of output (D13)
  cast_train = 40,   -- per subject, once (D13)
  upscale = 1,       -- per image, cloud engine (D17); local upscale is free
}

-- price(tool, units) -> credits, or nil when the tool is not priced offline.
function M.price(tool, units)
  local per_unit = M.CREDITS_PER_UNIT[tool]
  if not per_unit then return nil end
  return per_unit * (tonumber(units) or 1)
end

return M
