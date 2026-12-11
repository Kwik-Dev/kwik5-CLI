-- commands/cloud — the paid half of the CLI: sign in, spend, watch.
--
-- Text by default, `--json` for agents, one concern per subcommand. Every one of
-- these is also a step inside `kwik tui` (docs/TUI-PLAN.md §3), which is why they
-- are separate commands rather than a wizard: the wizard has no logic of its own.
--
-- Exit codes (SPEC.md §13 taxonomy, extended for the cloud):
--   0 ok · 1 usage · 2 bad key/argument · 3 not signed in · 4 network
--   5 refused (402/409/400) · 6 unknown job · 7 job failed · 8 timeout
-- A 503 from the Worker is 4, not 5: the licence service is busy, so retrying is the answer.
--
-- The key is read from a hidden prompt or stdin, stored 0600, and never printed.

local args = require("lib.args")
local cloud = require("lib.cloud")
local log = require("lib.log")

-- The host's JSON functions, not a Lua module: `kwik.json_decode` raises on bad
-- input, so everything here goes through pcall and treats a bad body as a string.
local function decode(text)
  local ok, value = pcall(kwik.json_decode, text)
  if not ok then return nil, tostring(value) end
  return value, nil
end

local function encode(value) return kwik.json_encode(value) end


local M = {}

local USAGE = [==[
usage: kwik cloud <command>

  login [--key-stdin] [--endpoint URL]   store a Polar licence key (hidden prompt)
  logout                                 forget it
  status                                 endpoint, key fingerprint, balance
  credits                                balance and the price list
  render --book B --page P [--kind flat|plate] [--scene FILE] [--units N]
         [--idempotency-key K] [--dry-run] [--project DIR]
  jobs [--json]                          jobs this machine submitted
  job <id> [--json]                      one job's state and output
  wait <id> [--interval S] [--timeout S] [--download DIR]
]==]

local function usage(message)
  if message then io.stderr:write("kwik: " .. message .. "\n") end
  io.stderr:write(USAGE)
  return 1
end

local function signed_in()
  local cfg = cloud.load()
  if cfg and type(cfg.key) == "string" and cfg.key ~= "" then return cfg end
  return nil
end

local function not_signed_in()
  log.failure(3, "not signed in to Kwik Cloud", "run: kwik cloud login")
end

-- SPEC §13: 4 is "network / try later", 5 is "refused, retrying will not help".
--
-- A 503 `licence_check_unavailable` is the service saying "not now" — Polar allowed 3
-- unauthenticated validations per second and the shared egress pool spent them — so it exits
-- 4. Reporting it as 5 would tell a caller to stop retrying when retrying is exactly right.
local function refusal_code(outcome)
  return outcome.kind == "unavailable" and 4 or 5
end

-- Hidden input: the host owns the terminal (host/prompt.go, `kwik.prompt_secret`).
-- This used to run `stty -echo; IFS= read -r k` through `kwik.exec`, but that child
-- gets /dev/null for stdin (host/exec.go, execFn), so it could never read a key —
-- every interactive login failed with "could not read the key with echo off".
-- Returns (key, err): the caller prints the message, so a non-terminal stdin can be
-- answered with the flag that does work (`--key-stdin`) instead of a bare failure.
local function read_secret()
  local key, err = kwik.prompt_secret("Polar licence key (input hidden): ")
  if key == nil then return nil, err or "cannot read the key" end
  return (key:gsub("%s+$", "")), nil
end

-- ── login / logout / status ─────────────────────────────────────────────────

local function cmd_login(ctx)
  local key
  if args.bool(ctx, "key-stdin") then
    key = io.read("*l")
  else
    local err
    key, err = read_secret()
    if not key then return usage(err) end
  end
  key = (key or ""):gsub("%s+$", "")
  if key == "" then return usage("no key given") end

  local endpoint = args.value(ctx, "endpoint") or cloud.endpoint()
  local res = cloud.credits(key, endpoint)
  local outcome = cloud.classify(res)
  -- A busy licence service is not a bad key: the key was never judged. Keep the two apart, or a
  -- user rotates a perfectly good key because Polar rate-limited the shared pool.
  if outcome.kind == "unavailable" then
    log.failure(4, "cannot check the key right now: " .. outcome.message, outcome.hint)
  end
  if outcome.kind ~= "ok" then
    log.failure(2, "that key was not accepted: " .. outcome.message, outcome.hint)
  end

  local path = cloud.save({
    key = key,
    endpoint = endpoint,
    saved_at = os.date("!%Y-%m-%dT%H:%M:%SZ"),
  })

  local available = (res.body or {}).credits_available
  if args.bool(ctx, "json") then
    print(encode({
      ok = true,
      endpoint = endpoint,
      fingerprint = cloud.fingerprint(key),
      credits_available = available,
      config = path,
    }))
    return 0
  end
  log.ok("signed in as %s", cloud.fingerprint(key))
  log.note("endpoint: %s", endpoint)
  log.note("credits: %s", tostring(available))
  log.note("stored: %s (0600)", path)
  return 0
end

local function cmd_logout(ctx)
  cloud.clear()
  if args.bool(ctx, "json") then
    print(encode({ ok = true }))
    return 0
  end
  log.ok("signed out")
  return 0
end

local function cmd_status(ctx)
  local cfg = signed_in()
  if not cfg then return not_signed_in() end

  local res = cloud.credits(cfg.key)
  local outcome = cloud.classify(res)
  local body = res.body or {}

  if args.bool(ctx, "json") then
    print(encode({
      endpoint = cloud.endpoint(),
      fingerprint = cloud.fingerprint(cfg.key),
      saved_at = cfg.saved_at,
      reachable = outcome.kind ~= "offline" and outcome.kind ~= "unavailable",
      credits_available = body.credits_available,
      state = outcome.kind,
    }))
    return (outcome.kind == "offline" or outcome.kind == "unavailable") and 4 or 0
  end

  log.note("endpoint: %s", cloud.endpoint())
  log.note("key: %s", cloud.fingerprint(cfg.key))
  if outcome.kind == "offline" then
    log.warn("%s", outcome.message)
    return 4
  elseif outcome.kind ~= "ok" then
    log.warn("%s", outcome.message)
    return refusal_code(outcome)
  end
  log.note("credits: %s", tostring(body.credits_available))
  return 0
end

-- ── credits ─────────────────────────────────────────────────────────────────

local function cmd_credits(ctx)
  local cfg = signed_in()
  if not cfg then return not_signed_in() end

  local res = cloud.credits(cfg.key)
  local outcome = cloud.classify(res)
  if outcome.kind == "offline" then log.failure(4, outcome.message, outcome.hint) end
  if outcome.kind == "unauthorized" then log.failure(2, outcome.message, outcome.hint) end
  if outcome.kind ~= "ok" then log.failure(refusal_code(outcome), outcome.message, outcome.hint) end

  local body = res.body or {}
  local prices = cloud.prices(body)

  if args.bool(ctx, "json") then
    print(encode({
      credits_available = body.credits_available,
      credit_usd = body.credit_usd,
      top_up_url = body.top_up_url,
      tools = prices,
    }))
    return 0
  end

  log.step("Kwik Cloud")
  log.note("credits: %s", tostring(body.credits_available))
  log.note("1 credit = $%s", tostring(body.credit_usd))
  for _, p in ipairs(prices) do
    log.note("%-12s %s cr / %s", p.tool, tostring(p.credits), p.unit)
  end
  if body.top_up_url then log.note("top up: %s", body.top_up_url) end
  return 0
end

-- ── render ──────────────────────────────────────────────────────────────────

local function payload_from(ctx)
  local scene_file = args.value(ctx, "scene")
  local input = { book = args.value(ctx, "book"), page = args.value(ctx, "page") }

  if scene_file then
    local decoded = decode(kwik.fs.read(scene_file))
    if type(decoded) ~= "table" then
      return nil, "cannot read a scene from " .. tostring(scene_file)
    end
    -- A scene file may be the whole `input` (book/page/scene/cast) or just the
    -- scene; accept both so a page.model.md export works unchanged.
    for k, v in pairs(decoded) do input[k] = v end
  end

  input.kind = args.value(ctx, "kind") or input.kind or "flat"
  return {
    tool = "cast_render",
    units = tonumber(args.value(ctx, "units")) or 1,
    input = input,
  }
end

-- render_refusal(payload) -> one line, or nil when a real render would go ahead.
--
-- The dry run answers "would this work, and what would it cost" without a network
-- call, so the three facts a real render needs are checked here instead of being
-- discovered by the server after the client has already promised a job:
--   1. there is a project to render,          2. the book has that page,
--   3. the page has a scene to render (or --scene was readable).
-- `root` and `scene_given` are arguments rather than reads of argv so a spec can point
-- the same check at a throwaway project; --project is a dry-run-only flag for that reason.
local function render_refusal(payload, root, scene_given)
  -- A readable --scene is self-contained: `payload_from` already parsed it, and a
  -- render from it needs neither the project nor the page it came from.
  if scene_given then return nil end
  root = root or "."
  if not require("lib.project").load(root) then
    return "not a kwik project — a render needs a book with pages, or pass --scene"
  end

  local scaffold = require("lib.scaffold")
  local book, page = payload.input.book, payload.input.page
  local pages = scaffold.list_pages(root, book)
  if #pages == 0 then
    return string.format("book %s has no pages", tostring(book))
  end
  local known = false
  for _, entry in ipairs(pages) do
    if entry.name == page then known = true end
  end
  if not known then
    return string.format("book %s has no page %s", tostring(book), tostring(page))
  end

  -- The derived scene is what `kwik book set` writes, and its absence is the usual
  -- reason a render dies server-side.
  local path = require("commands.book").scene_path(root, book, page)
  if not kwik.fs.is_file(path) then
    return string.format("no scene for %s/%s — write one with: kwik book set %s %s --tags … --action …",
      tostring(book), tostring(page), tostring(book), tostring(page))
  end
  return nil
end

local function cmd_render(ctx)
  local payload, err = payload_from(ctx)
  if not payload then return usage(err) end
  if not payload.input.book or not payload.input.page then
    return usage("render needs --book and --page (and --scene unless the project has one)")
  end
  payload.credits_estimated = cloud.price(payload.tool, payload.units)

  if args.bool(ctx, "dry-run") then
    -- A dry run is the refusal, not the request body: the same three facts a real
    -- render needs are checked here, locally, and nothing is sent when one is
    -- missing. Otherwise the flag was only a way to print JSON and an impossible
    -- render still exited 0.
    local reason = render_refusal(payload, args.value(ctx, "project"), args.value(ctx, "scene") ~= nil)
    if reason then log.failure(3, reason) end
    print(encode(payload))
    return 0
  end

  local cfg = signed_in()
  if not cfg then return not_signed_in() end

  local idem = args.value(ctx, "idempotency-key") or cloud.new_idempotency_key(payload.input.page)
  local res = cloud.submit(cfg.key, payload, idem)
  local outcome = cloud.classify(res)
  if outcome.kind == "offline" then log.failure(4, outcome.message, outcome.hint) end
  if outcome.kind == "unauthorized" then log.failure(2, outcome.message, outcome.hint) end
  if outcome.kind ~= "ok" then log.failure(refusal_code(outcome), outcome.message, outcome.hint) end

  local body = res.body or {}
  cloud.record_job({
    id = body.job_id,
    book = payload.input.book,
    page = payload.input.page,
    kind = payload.input.kind,
    state = body.state,
    credits = body.credits_estimated,
    submitted_at = os.date("!%Y-%m-%dT%H:%M:%SZ"),
  })

  if args.bool(ctx, "json") then
    print(encode(body))
    return 0
  end
  log.ok("queued %s (%s · %s)", tostring(body.job_id), payload.input.book, payload.input.page)
  log.note("idempotency-key: %s", idem)
  log.note("held %s credits · %s available", tostring(body.credits_estimated), tostring(body.credits_available))
  log.note("watch: kwik cloud wait %s", tostring(body.job_id))
  return 0
end

-- ── jobs / job / wait ───────────────────────────────────────────────────────

local function cmd_jobs(ctx)
  local jobs = cloud.jobs()
  if args.bool(ctx, "json") then
    print(encode({ jobs = jobs }))
    return 0
  end
  if #jobs == 0 then
    log.note("no jobs submitted from this machine yet")
    return 0
  end
  for _, job in ipairs(jobs) do
    log.note("%-26s %-12s %-10s %s", tostring(job.id), tostring(job.book), tostring(job.page), tostring(job.state))
  end
  return 0
end

local function fetch_job(cfg, id)
  local res = cloud.job(cfg.key, id)
  local outcome = cloud.classify(res)
  if outcome.kind == "offline" then log.failure(4, outcome.message, outcome.hint) end
  if outcome.kind == "unauthorized" then log.failure(2, outcome.message, outcome.hint) end
  if res.status == 404 then log.failure(6, "no such job: " .. tostring(id)) end
  if outcome.kind ~= "ok" then log.failure(refusal_code(outcome), outcome.message, outcome.hint) end
  return res.body or {}
end

local function cmd_job(ctx)
  local cfg = signed_in()
  if not cfg then return not_signed_in() end
  local id = ctx.positional[1]
  if not id then return usage("job needs an id") end

  local job = fetch_job(cfg, id)
  cloud.update_job(id, { state = job.state })
  if args.bool(ctx, "json") then
    print(encode(job))
    return 0
  end
  log.note("job: %s", tostring(job.job_id))
  log.note("state: %s", tostring(job.state))
  log.note("charged: %s cr", tostring(job.credits_charged))
  if job.output_url then log.note("output: %s", tostring(job.output_url)) end
  if job.error then log.note("error: %s", tostring(job.error)) end
  return 0
end

local TERMINAL = { settled = true, failed = true, canceled = true }

-- ── progress while a job runs ────────────────────────────────────────────────
--
-- `kwik cloud wait` is the one command a customer stares at, so it answers the two
-- questions there are: *is it working* and *how far along*. Both come from the `progress`
-- object the render worker writes as it goes (`workers/render/progress.py`), surfaced by
-- `GET /v1/jobs/<id>` (`api/src/progress.ts`). An older API, or a worker image from before
-- that channel, sends `progress: null` — then the line falls back to the state and a clock,
-- which is still better than the silence this command used to print.

--: A progress object older than this is reported as stalled. Two heartbeats of slack over the
--: worker's own write throttle: long enough not to cry wolf, short enough to answer "is it
--: stuck" before the customer closes the terminal.
local STALL_SECONDS = 30

-- utc_offset() -> seconds this process's local zone is ahead of UTC.
--
-- `os.time` reads a table as local time, so converting a UTC timestamp needs the offset. It is
-- computed rather than passed in because the CLI runs in whatever zone the user has.
local function utc_offset()
  return os.time(os.date("!*t")) - os.time()
end

-- epoch_from_iso("2026-12-11T02:14:05Z") -> epoch, or nil for anything else.
local function epoch_from_iso(iso)
  if type(iso) ~= "string" then return nil end
  local y, mo, d, h, mi, s = iso:match("^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
  if not y then return nil end
  local fields = {
    year = tonumber(y), month = tonumber(mo), day = tonumber(d),
    hour = tonumber(h), min = tonumber(mi), sec = tonumber(s), isdst = false,
  }
  local as_local = os.time(fields)
  if not as_local then return nil end
  return as_local - utc_offset()
end

-- clock_text(seconds) -> "0:07", "1:42", "1:02:07".
local function clock_text(seconds)
  seconds = math.max(0, math.floor(seconds or 0))
  local h = math.floor(seconds / 3600)
  local m = math.floor((seconds % 3600) / 60)
  local s = seconds % 60
  if h > 0 then return string.format("%d:%02d:%02d", h, m, s) end
  return string.format("%d:%02d", m, s)
end

-- progress_fields(job) -> the flat fields a --json consumer reads (and the human line uses).
local function progress_fields(job, now)
  local progress = job.progress or {}
  local created = epoch_from_iso(job.created_at)
  local at = epoch_from_iso(progress.at)
  local total = tonumber(progress.total) or 0
  local done = tonumber(progress.done) or 0
  return {
    -- The ledger's state and RunPod's, kept apart on purpose: a queued row can be rendering.
    state = job.state,
    live_state = job.live_state,
    stage = progress.stage,
    label = progress.label,
    done = done,
    total = total,
    at = progress.at,
    elapsed_s = (created and now) and math.max(0, now - created) or nil,
    stalled_s = (at and now) and math.max(0, now - at) or nil,
  }
end

-- progress_line(job, now) -> the one line a person reads: "rendering 0:24 · step 14/30".
local function progress_line(fields)
  local head = fields.stage or fields.live_state or fields.state or "waiting"
  local line = head
  if fields.elapsed_s then line = line .. " " .. clock_text(fields.elapsed_s) end
  if fields.stage then
    -- An empty label with no total means "the worker is busy, nothing to count" — a stage and a
    -- clock are the whole truth there, so do not invent a `· progress` to fill the space.
    local label = fields.label or ""
    if fields.total > 0 then
      line = line .. string.format(" · %s%d/%d", label ~= "" and (label .. " ") or "", fields.done, fields.total)
    elseif label ~= "" then
      line = line .. " · " .. label
    end
    if fields.stalled_s and fields.stalled_s >= STALL_SECONDS then
      line = line .. string.format(" (no progress %ds)", fields.stalled_s)
    end
  end
  return line
end

local function cmd_wait(ctx)
  local cfg = signed_in()
  if not cfg then return not_signed_in() end
  local id = ctx.positional[1]
  if not id then return usage("wait needs an id") end

  local interval = tonumber(args.value(ctx, "interval")) or 1
  local timeout = tonumber(args.value(ctx, "timeout")) or 300
  local deadline = os.time() + timeout
  local as_json = args.bool(ctx, "json")
  -- In place only for a person at a terminal: piped into `tee`, a log file or a CI capture,
  -- carriage returns and erases would land as garbage mid-line, so the same command prints
  -- one line per change instead.
  local interactive = (not as_json) and kwik.stdout_tty()
  local shown = nil
  local job

  while true do
    job = fetch_job(cfg, id)
    local fields = progress_fields(job, os.time())
    -- A terminal poll is not progress: the summary below reports it. Printing it here would
    -- show the finished state as if it were still happening, and add an event to --json.
    if TERMINAL[job.state] then break end
    if as_json then
      local event = { event = "progress", job_id = job.job_id or id }
      for k, v in pairs(fields) do event[k] = v end
      print(encode(event))
    else
      -- What changed is the work, not the clock: a piped wait prints one line per *stage or
      -- step*, so a 30-step render is 30 lines in a log rather than one per second. At a
      -- terminal the same line is rewritten every poll, so the elapsed time ticks.
      local line = progress_line(fields)
      local signature = table.concat({ tostring(fields.stage), tostring(fields.label),
        tostring(fields.done), tostring(fields.total) }, "|")
      if interactive then
        if line ~= shown then
          io.write("\r\27[K" .. tostring(id) .. "  " .. line)
          io.flush()
        end
        shown = line
      elseif signature ~= shown then
        print(tostring(id) .. "  " .. line)
        shown = signature
      end
    end
    if os.time() >= deadline then
      if interactive then io.write("\r\27[K") io.flush() end
      log.failure(8, string.format("%s was still %s after %ds", id, fields.live_state or job.state, timeout),
        "keep waiting with: kwik cloud wait " .. id)
    end
    os.execute(string.format("sleep %d", interval))
  end
  -- The one line we have been rewriting is about to be replaced by ordinary output.
  if interactive then io.write("\r\27[K") io.flush() end

  cloud.update_job(id, { state = job.state, credits = job.credits_charged })
  if job.state ~= "settled" then
    log.failure(7, string.format("%s %s", id, job.state), job.error)
  end

  local dir = args.value(ctx, "download")
  if dir and job.output_url then
    kwik.fs.mkdir(dir)
    local target = dir .. "/" .. tostring(id) .. ".png"
    local ok, err = kwik.http.download(job.output_url, target)
    if not ok then log.failure(4, "could not download the output", tostring(err)) end
    log.ok("wrote %s", target)
  end

  if as_json then
    local done = { event = "done" }
    for k, v in pairs(job) do done[k] = v end
    print(encode(done))
    return 0
  end
  local elapsed = progress_fields(job, os.time()).elapsed_s
  local took = elapsed and (" in " .. clock_text(elapsed)) or ""
  log.ok("%s settled%s · %s credits", id, took, tostring(job.credits_charged))
  if job.output_url then log.note("output: %s", job.output_url) end
  return 0
end

-- ── dispatch ────────────────────────────────────────────────────────────────

local COMMANDS = {
  login = cmd_login,
  logout = cmd_logout,
  status = cmd_status,
  credits = cmd_credits,
  render = cmd_render,
  jobs = cmd_jobs,
  job = cmd_job,
  wait = cmd_wait,
}

function M.run(ctx)
  local sub = ctx.positional[1]
  if not sub then return usage() end
  local fn = COMMANDS[sub]
  if not fn then return usage("unknown cloud command " .. sub) end
  table.remove(ctx.positional, 1)

  -- `endpoint` is only meaningful as it is set: the login flag wins, everything
  -- else reads the stored value through cloud.endpoint().
  return fn(ctx)
end

return M
