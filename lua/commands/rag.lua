-- commands/rag — ask the local Guaardvark knowledge base about Kwik 5.
--
-- Guaardvark is a self-hosted AI studio that indexes documents and answers from
-- them (RAG). It is OPTIONAL: nothing else in this CLI needs it, and it is
-- usually not running. So this command never assumes it is there — a refusal
-- names the fix instead of failing raw, exactly like `lib/cloud.lua` does for
-- the paid half.
--
-- Why this exists rather than a documented `kwik request` recipe: the endpoint
-- differs per platform (macOS 5055, everything else 5000, because AirPlay owns
-- 5000 on macOS), the backend is often offline, and `search` must not pay for an
-- LLM synthesis step. Those three are conventions, and conventions belong in a
-- module, not in a shell line someone has to remember.
--
--   search  POST /api/rag-debug/retrieve      scored chunks, no model
--   ask     POST /api/docs/query              synthesized answer + sources
--   status  GET  /api/health + /api/rag-debug/system-health
--
-- Exit codes (SPEC.md §13): 0 ok · 1 usage · 4 network · 5 refused.
-- "No results" is 0 with an empty list: the question was asked and answered.

local args = require("lib.args")
local cloud = require("lib.cloud")
local http = require("lib.http")
local log = require("lib.log")

local M = {}

-- Test seam. A spec replaces this with a queue of canned responses instead of
-- opening a socket (test/internal/rag/rag_support.lua); nil means the real host
-- socket. Same shape as `http.request`, so the command cannot tell them apart.
M._transport = nil

local USAGE = [==[
usage: kwik rag <command>

  search <query...> [--limit N]        passages from the knowledge base (no model)
  ask <query...>                       a written answer with its sources
  status                                is the backend running, is the index real

options:
  --url URL                            backend to ask (default: GUAARDVARK_URL, then
                                       http://localhost:5055 on macOS, :5000 elsewhere)
  --json                               machine-readable output

Guaardvark is optional and separate. Start it from its checkout with ./start.sh,
and index the Kwik 5 manual once (see the guaardvark `knowledge` skill).
]==]

local DEFAULT_PORT_MACOS = 5055
local DEFAULT_PORT = 5000
local DEFAULT_LIMIT = 5
local TIMEOUT = 60

local function usage(message)
  if message then io.stderr:write("kwik: " .. message .. "\n") end
  io.stderr:write(USAGE)
  return 1
end

-- ── where the backend is ─────────────────────────────────────────────────────
--
-- Precedence: --url, then GUAARDVARK_URL, then a stored rag.json, then the
-- platform default. The stored value exists because a second machine, a docker
-- port map or a LAN host is a per-install fact; an env var alone would have to be
-- exported in every shell that uses it.

function M.config_path() return cloud.support_dir() .. "/rag.json" end

function M.default_url()
  local port = DEFAULT_PORT
  local platform = kwik.platform()
  if platform.os == "darwin" then port = DEFAULT_PORT_MACOS end
  return "http://localhost:" .. port
end

local function stored_url()
  local raw = kwik.fs.read(M.config_path())
  if not raw or raw == "" then return nil end
  local ok, cfg = pcall(kwik.json_decode, raw)
  if not ok or type(cfg) ~= "table" then return nil end
  local url = cfg.url
  if type(url) ~= "string" or url == "" then return nil end
  return url
end

local function endpoint(ctx)
  local flag = args.value(ctx, "url")
  if flag and flag ~= "" then return (flag:gsub("/+$", "")) end
  local env = kwik.env("GUAARDVARK_URL")
  if env and env ~= "" then return (env:gsub("/+$", "")) end
  local stored = stored_url()
  if stored then return (stored:gsub("/+$", "")) end
  return M.default_url()
end

-- ── the exchange ────────────────────────────────────────────────────────────

-- call(base, method, path, body) -> decoded | nil, failure-table
--
-- One shape for every endpoint. A non-2xx answer is a *result* on the wire, so
-- it is turned into a diagnosis here rather than thrown: the caller decides
-- whether a 404 is fatal.
local function call(base, method, path, body)
  local opts = { timeout = TIMEOUT, headers = {} }
  if body then opts.body = body end

  local res, err
  local send = M._transport or http.request
  res, err = send(method, base .. path, opts)
  if not res then
    return nil, {
      kind = "offline",
      message = "cannot reach " .. base,
      hint = tostring(err or "network error")
        .. " — start Guaardvark with ./start.sh in its checkout, or pass --url",
    }
  end

  -- A 404 means the backend answered but not with this route: an older (or
  -- newer) Guaardvark, or something else occupying the port. Say which.
  if res.status == 404 then
    return nil, {
      kind = "refused",
      message = method .. " " .. path .. " is not there (404)",
      hint = "a Guaardvark may be on " .. base
        .. ", but not this route — check its version at /api/health",
    }
  end

  if not res.ok then
    local detail = nil
    local decoded = select(1, http.decode(res))
    if type(decoded) == "table" then
      detail = decoded.error or decoded.message
      if type(detail) == "table" then detail = detail.message end
    end
    return nil, {
      kind = "refused",
      message = string.format("%s %s returned %d", method, path, res.status),
      hint = detail and tostring(detail) or nil,
    }
  end

  local value, decode_err = http.decode(res)
  if value == nil then
    return nil, {
      kind = "failed",
      message = "the response was not JSON",
      hint = tostring(decode_err),
    }
  end
  return value, nil
end

local function refuse(failure)
  -- 4 for "cannot reach it", 5 for "it answered and said no".
  local code = failure.kind == "offline" and 4 or 5
  log.failure(code, failure.message, failure.hint)
end

-- ── shapes ──────────────────────────────────────────────────────────────────
--
-- The two endpoints nest their payload differently (`data.detailed_nodes` vs
-- `sources`), so each gets a reader that yields ONE row shape. Everything above
-- this line is transport; everything below is presentation.

local function chunk_rows(doc)
  local data = doc.data or {}
  local nodes = data.detailed_nodes or {}
  local rows = {}
  for _, node in ipairs(nodes) do
    local meta = node.metadata or {}
    rows[#rows + 1] = {
      score = node.score,
      source = meta.source_filename or meta.file_path or node.node_id,
      text = node.content_preview or node.text or "",
      chunk = meta.chunk_position,
      node_id = node.node_id,
    }
  end
  return rows, data.metrics or {}
end

local function answer_rows(doc)
  local rows = {}
  for _, hit in ipairs(doc.sources or {}) do
    local meta = hit.metadata or {}
    rows[#rows + 1] = {
      score = hit.score,
      source = meta.source_filename or meta.file_path or hit.doc_id,
      text = hit.text or "",
      chunk = meta.chunk_position,
      node_id = hit.doc_id,
    }
  end
  return rows, doc.response
end

-- ── commands ────────────────────────────────────────────────────────────────

-- The subcommand is already removed by M.run, so the query is every remaining
-- positional. Joining them means `rag search blend mode` and `rag search "blend
-- mode"` are the same question.
local function question(ctx)
  local words = {}
  for i = 1, #ctx.positional do
    words[#words + 1] = ctx.positional[i]
  end
  if #words == 0 then return nil end
  return table.concat(words, " ")
end

local COMMANDS = {}

function COMMANDS.search(ctx)
  local query = question(ctx)
  if not query then return usage("kwik rag search needs a query") end

  local limit = tonumber(args.value(ctx, "limit")) or DEFAULT_LIMIT
  if limit < 1 then return usage("--limit must be at least 1") end

  local base = endpoint(ctx)
  local doc, failure = call(base, "POST", "/api/rag-debug/retrieve", {
    query = query,
    top_k = limit,
  })
  if not doc then refuse(failure) end

  local rows, metrics = chunk_rows(doc)

  if args.bool(ctx, "json") then
    log.set_quiet(true)
    print(kwik.json_encode({
      query = query,
      endpoint = base,
      results = rows,
      count = #rows,
      top_score = metrics.top_score,
      retrieval_time = metrics.retrieval_time,
    }))
    return 0
  end

  if #rows == 0 then
    log.warn("no passages for %q", query)
    log.note("if the manual is not indexed yet, the knowledge base is empty, not wrong")
    return 0
  end

  for i, row in ipairs(rows) do
    log.step("%d. %s  (score %.3f)", i, tostring(row.source), row.score or 0)
    -- One line per passage, wrapped, so `kwik rag search` stays readable in a
    -- terminal while the full text is one --json away.
    local text = (row.text or ""):gsub("%s+", " ")
    if #text > 240 then text = text:sub(1, 240) .. "…" end
    log.note("%s", text)
  end
  log.note("%d passage(s) from %s", #rows, base)
  return 0
end

function COMMANDS.ask(ctx)
  local query = question(ctx)
  if not query then return usage("kwik rag ask needs a question") end

  local base = endpoint(ctx)
  local doc, failure = call(base, "POST", "/api/docs/query", { question = query })
  if not doc then refuse(failure) end

  local rows, answer = answer_rows(doc)

  if args.bool(ctx, "json") then
    log.set_quiet(true)
    print(kwik.json_encode({
      question = query,
      endpoint = base,
      answer = answer,
      sources = rows,
      count = #rows,
    }))
    return 0
  end

  if answer and answer ~= "" then
    print(answer)
  else
    log.warn("the backend returned no answer")
  end

  if #rows > 0 then
    log.note("")
    log.note("sources:")
    for _, row in ipairs(rows) do
      log.note("  %s  (score %.3f)", tostring(row.source), row.score or 0)
    end
  end
  return 0
end

function COMMANDS.status(ctx)
  local base = endpoint(ctx)

  local health, health_failure = call(base, "GET", "/api/health")
  if not health then refuse(health_failure) end

  -- The index probe is separate: a healthy process with an empty index is the
  -- failure this command exists to catch, and /api/health will not say so.
  local index, index_failure = call(base, "GET", "/api/rag-debug/system-health")

  local report = {
    endpoint = base,
    status = health.status,
    version = health.version,
    uptime_seconds = health.uptime_seconds,
    index_ok = index ~= nil,
  }

  if index then
    local stats = (index.data or {}).index_stats or {}
    local cached = stats.cached_indexes or {}
    local global = cached.global or {}
    local store = global.vector_store or {}
    report.vectors = store.rows
    report.chunks = store.chunks
    report.documents = store.documents
    report.embed_dim = store.embed_dim
    report.health_score = (index.data or {}).health_score
    report.issues = (index.data or {}).health_issues
  else
    report.index_error = index_failure and index_failure.message
  end

  if args.bool(ctx, "json") then
    log.set_quiet(true)
    print(kwik.json_encode(report))
    return 0
  end

  log.step("Guaardvark %s at %s", tostring(report.version), base)
  log.note("uptime: %s", tostring(report.uptime_seconds) .. "s")

  if not report.index_ok then
    log.warn("no index report: %s", tostring(report.index_error))
    return 5
  end

  -- `rows` is the only honest number: health_score reported 1.0 while the
  -- vector table held a single chunk.
  log.note("vectors: %s  documents: %s  dims: %s",
    tostring(report.vectors), tostring(report.documents), tostring(report.embed_dim))

  if (tonumber(report.vectors) or 0) < 10 then
    log.warn("the knowledge base is effectively empty (%s chunks)", tostring(report.vectors))
    log.note("index documents in the Studio's Library page, or POST /api/index/bulk")
    return 5
  end

  log.ok("knowledge base has content")
  return 0
end

function M.run(ctx)
  local sub = ctx.positional[1]
  if not sub then return usage() end
  local fn = COMMANDS[sub]
  if not fn then return usage("unknown rag command " .. sub) end
  table.remove(ctx.positional, 1)
  return fn(ctx)
end

return M
