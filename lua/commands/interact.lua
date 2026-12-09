-- commands/interact — list a project's layer objects and dispatch a synthetic
-- interaction event to the running Kwik interaction endpoint.
--
-- The endpoint is specified in
-- Solar2D/lua_modules/kwiksher/kwik/server/SPEC_interaction_endpoint.md. It
-- receives one event at `POST /api/interaction/dispatch` and synthesizes the
-- pointer/touch event onto a named layer, so the layer's interaction fires
-- exactly as it would from real input.
--
-- `list` reads the local project (the same scenes `kwik layer` reads) so a
-- caller can see what it may dispatch to. `send` builds the request body from
-- flags and posts it. The endpoint is under construction, so every request can
-- be pointed at a stub with `--url`; `--dry-run` prints the body and sends
-- nothing.

local args = require("lib.args")
local editor_tables = require("lib.editor_tables")
local http = require("lib.http")
local log = require("lib.log")
local project = require("lib.project")
local scaffold = require("lib.scaffold")
local scene = require("lib.scene")

local M = {}

local DEFAULT_URL = "http://127.0.0.1:9090"
local DISPATCH_PATH = "/api/interaction/dispatch"
local SEQUENCE_PATH = "/api/interaction/sequence"

local USAGE = table.concat({
  "usage: kwik interact [list] [--book <book>] [--page <page>]",
  "       kwik interact send <layer> [--channel <c>] [--url <base>]",
  "       kwik interact sequence --file <events.json> [--url <base>]",
}, "\n       ")

-- The channels the endpoint accepts (SPEC §1.1 / §9.8). `send` refuses anything
-- else explicitly rather than letting the server guess.
local CHANNELS = {
  tap = true,
  touch = true,
  swipe = true,
  accelerometer = true,
  release = true,
  select = true,
  alt = true,
  control = true,
  rightClick = true,
}

-- Editor channels resolve against an editor table; everything else resolves
-- against UI.sceneGroup (SPEC §1.1).
local EDITOR_CHANNELS = {
  select = true,
  alt = true,
  control = true,
  rightClick = true,
}

-- The editor tables the endpoint can address (SPEC §9.0) are
-- `lib.editor_tables`'s one list, shared with the editor controller, so the two
-- copies cannot drift again (docs/EDITOR.md §4.10). `layerTable` is the default,
-- and the only one the scene channels ignore.

local function channel_names()
  local names = {}
  for name in pairs(CHANNELS) do
    names[#names + 1] = name
  end
  table.sort(names)
  return table.concat(names, ", ")
end

-- ---------------------------------------------------------------------------
-- project layer objects
-- ---------------------------------------------------------------------------

local function scene_path(root, book, page)
  return root .. "/Solar2D/App/" .. book .. "/" .. page .. ".lua"
end

local function page_layers(root, book, page)
  local src = kwik.fs.read(scene_path(root, book, page))
  if not src then
    return nil, scene_path(root, book, page) .. " does not exist"
  end
  local entries, reason = scene.parse(src)
  if not entries then
    return nil, scene_path(root, book, page) .. ": " .. reason
  end
  local out = {}
  for _, e in ipairs(entries) do
    out[#out + 1] = { name = e.name, classes = e.classes }
  end
  return out
end

-- project_layers(root, book) -> { { page=, layers={ {name, classes} } } }
local function project_layers(root, book)
  local out = {}
  for _, entry in ipairs(scaffold.list_pages(root, book)) do
    local layers, reason = page_layers(root, book, entry.name)
    if not layers then
      layers = {}
      -- A malformed scene is reported, not fatal for `list`: the other pages
      -- may still be dispatchable.
      log.warn("%s", reason)
    end
    out[#out + 1] = { page = entry.name, layers = layers }
  end
  return out
end

-- find_layer(root, book, name) -> { pages }, classes
--
-- Every page of the book that declares the layer, so `send` can pick a page
-- when the caller did not name one.
local function find_layer(root, book, name)
  local pages, classes = {}, {}
  for _, p in ipairs(project_layers(root, book)) do
    for _, l in ipairs(p.layers) do
      if l.name == name then
        pages[#pages + 1] = p.page
        classes = l.classes
        break
      end
    end
  end
  return pages, classes
end

-- ---------------------------------------------------------------------------
-- list
-- ---------------------------------------------------------------------------

local function list_layers(ctx, root)
  local book, source = scaffold.resolve_book(root, { flag = args.value(ctx, "book") })
  if not book then
    log.failure(3, "cannot tell which book to use: " .. source,
      "pass --book <book>, or run this inside a project with one book")
  end

  local wanted = args.value(ctx, "page")
  local pages = project_layers(root, book)
  if wanted then
    local filtered = {}
    for _, p in ipairs(pages) do
      if p.page == wanted then
        filtered[#filtered + 1] = p
      end
    end
    if #filtered == 0 then
      log.failure(1, "book " .. book .. " has no page " .. wanted,
        "see `kwik interact list --book " .. book .. "`")
    end
    pages = filtered
  end

  local out = { book = book, source = source, pages = pages }
  if ctx.flags.json == true then
    print(kwik.json_encode(out))
    return 0
  end

  log.step("%s", book)
  for _, p in ipairs(pages) do
    log.note("%s", p.page)
    if #p.layers == 0 then
      log.note("  (no layers)")
    end
    for _, l in ipairs(p.layers) do
      local suffix = #l.classes > 0 and ("  class= " .. table.concat(l.classes, ",")) or ""
      log.note("  %s%s", l.name, suffix)
    end
  end
  return 0
end

-- ---------------------------------------------------------------------------
-- request building
-- ---------------------------------------------------------------------------

local function number_flag(ctx, name)
  local raw = args.value(ctx, name)
  if raw == nil then
    return nil
  end
  local n = tonumber(raw)
  if not n then
    log.failure(1, "--" .. name .. " needs a number, got " .. tostring(raw))
  end
  return n
end

local function endpoint(ctx, path)
  local base = args.value(ctx, "url", DEFAULT_URL)
  base = base:gsub("/+$", "")
  local explicit = args.value(ctx, "path")
  if explicit then
    if explicit:sub(1, 1) ~= "/" then
      explicit = "/" .. explicit
    end
    return base .. explicit
  end
  -- A --url that already names a route is used as it stands, so a caller can
  -- point at a stub path without --path.
  if base:match("/api/") then
    return base
  end
  return base .. path
end

-- payload_for(ctx, layer) -> table. The endpoint's request body (SPEC §3.2).
local function payload_for(ctx, layer)
  local channel = args.value(ctx, "channel", "tap")
  if not CHANNELS[channel] then
    log.failure(1, "unknown channel " .. tostring(channel),
      "one of: " .. channel_names())
  end

  local payload = { layer = layer, channel = channel }

  local book = args.value(ctx, "book")
  if book then payload.book = book end

  local page = args.value(ctx, "page")
  if page then payload.page = page end

  local class = args.value(ctx, "class")
  if class then payload.class = class end

  local editor_table = args.value(ctx, "table")
  if editor_table then
    if not editor_tables.has(editor_table) then
      log.failure(1, "unknown table " .. tostring(editor_table),
        "one of: " .. editor_tables.names())
    end
    -- The payload is the request body (§4.7), so a table the endpoint's own list
    -- does not hold is still sent — and the server answers `unknown table:
    -- <name>`, a generic exit 3 with no route forward. Say so before sending,
    -- and name the spelling that does reach the row (§4.10).
    local by_design = editor_tables.by_design(editor_table)
    local issue = editor_tables.issue(editor_table)
    if by_design then
      log.warn("%s is not a table the endpoint resolves; %s", editor_table, by_design)
    elseif issue then
      log.warn("%s is not a table the endpoint resolves yet"
        .. "; kwik5-plugin#%d grows its list (it serves %s today)",
        editor_table, issue, editor_tables.served_names())
    end
    payload.table = editor_table
  end

  -- A tap must carry numTaps: the button class filters on it (SPEC §2.1).
  local num_taps = number_flag(ctx, "num-taps")
  if num_taps == nil and channel == "tap" then
    num_taps = 1
  end
  if num_taps ~= nil then payload.numTaps = num_taps end

  local phase = args.value(ctx, "phase")
  if phase then payload.phase = phase end

  local x, y = number_flag(ctx, "x"), number_flag(ctx, "y")
  if x ~= nil then payload.x = x end
  if y ~= nil then payload.y = y end

  local dx, dy = number_flag(ctx, "delta-x"), number_flag(ctx, "delta-y")
  if dx ~= nil then payload.deltaX = dx end
  if dy ~= nil then payload.deltaY = dy end

  local direction = args.value(ctx, "direction")
  if direction then payload.direction = direction end

  local id = number_flag(ctx, "id")
  if id ~= nil then payload.id = id end

  -- `target` is injected by default because dispatchEvent never fills it in and
  -- the interaction classes resolve their props through it (SPEC §2.2).
  payload.target = not args.bool(ctx, "no-target")

  local settle = number_flag(ctx, "settle-ms")
  if settle ~= nil then payload.settleMs = settle end

  return payload, channel
end

-- ---------------------------------------------------------------------------
-- send
-- ---------------------------------------------------------------------------

-- resolve_page(root, book, layer, requested) -> page | nil, pages
local function resolve_page(root, book, layer, requested)
  if requested then
    return requested
  end
  if not book then
    return nil
  end
  local pages = find_layer(root, book, layer)
  if #pages == 1 then
    return pages[1]
  end
  if #pages > 1 then
    log.warn("%s appears on %d pages of %s; using %s",
      layer, #pages, book, pages[1])
    return pages[1]
  end
  return nil
end

-- The endpoint reports the scene event it relayed as `params.name`, so a class
-- whose action is bound to an empty string comes back as `sceneEvents = [""]`.
-- A nameless entry is not evidence that anything fired, so it does not count as
-- an event in either direction (a bug where a generated button with no
-- `--action` read as success). The raw response is still reported verbatim.
local function fired_events(decoded)
  local out = {}
  for _, e in ipairs(decoded.sceneEvents or {}) do
    local name = tostring(e)
    if name ~= "" then out[#out + 1] = name end
  end
  return out
end

local function print_response(ctx, response, decoded)
  if ctx.flags.json == true then
    print(kwik.json_encode(decoded))
    return
  end
  log.step("%s %s", decoded.channel or "event", decoded.layer or "")
  if decoded.route then log.note("route: %s", tostring(decoded.route)) end
  local events = fired_events(decoded)
  if #events == 0 then
    log.note("scene events: (none)")
  else
    log.note("scene events: %s", table.concat(events, ", "))
  end
  if #(decoded.sceneEvents or {}) > #events then
    log.warn("the endpoint reported a scene event with no name; it cannot fire anything")
  end
  for _, w in ipairs(decoded.warnings or {}) do
    log.warn("%s", tostring(w))
  end
  if decoded.success then
    log.ok("dispatched (HTTP %d, %s)", response.status, tostring(decoded.route or ""))
  end
end

local function send(ctx, root)
  local layer = args.value(ctx, "layer") or ctx.positional[2]
  if layer == nil or layer == "" then
    log.failure(1, "kwik interact send needs a layer name", USAGE)
  end

  local book = args.value(ctx, "book")
  if not book then
    book = scaffold.resolve_book(root, {})
  end

  local page = args.value(ctx, "page")
  if not page then
    page = resolve_page(root, book, layer, nil)
  end

  -- Report a layer the project does not know about, but still send: the
  -- endpoint is authoritative, and nested/editor names are not all in the scene.
  if book and page then
    local layers = page_layers(root, book, page)
    local found = false
    for _, l in ipairs(layers or {}) do
      if l.name == layer then
        found = true
        break
      end
    end
    if not found then
      log.warn("%s is not a layer of %s/%s; sending anyway", layer, book, page)
    end
  end

  local payload = payload_for(ctx, layer)
  payload.book = payload.book or book
  payload.page = payload.page or page

  local url = endpoint(ctx, DISPATCH_PATH)

  if args.bool(ctx, "dry-run") then
    if ctx.flags.json == true then
      print(kwik.json_encode({ url = url, body = payload }))
    else
      log.step("would POST %s", url)
      log.note("%s", kwik.json_encode(payload))
    end
    return 0
  end

  local response, err = http.post_json(url, payload, { timeout = number_flag(ctx, "timeout") })
  if not response then
    log.failure(4, "cannot reach " .. url .. ": " .. tostring(err),
      "start the simulator's HTTP server (main.lua: env.props.httpServer = true) or point --url at a stub")
  end
  if not response.ok then
    log.failure(3, string.format("endpoint returned HTTP %d", response.status),
      "response body: " .. tostring(response.body):sub(1, 200))
  end

  local decoded, derr = http.decode(response)
  if not decoded then
    log.failure(3, "endpoint did not return JSON: " .. tostring(derr),
      "response body: " .. tostring(response.body):sub(1, 200))
  end
  if decoded.success == false then
    log.failure(3, "dispatch failed: " .. tostring(decoded.error or "unknown error"),
      "layer " .. layer .. ", channel " .. tostring(decoded.channel or payload.channel))
  end

  -- Silence is the endpoint's silent-failure mode (SPEC §5.1), so it must be
  -- asked for explicitly, in either direction.
  local events = fired_events(decoded)
  if args.bool(ctx, "expect-events") and #events == 0 then
    log.failure(3, "no scene events fired; the dispatch was accepted but silent",
      "check the channel: a tap-type button ignores channel=touch")
  end
  if args.bool(ctx, "expect-no-events") and #events > 0 then
    log.failure(3, "expected no scene events, got " .. #events,
      "drop --expect-no-events if the interaction should fire")
  end

  print_response(ctx, response, decoded)
  return 0
end

-- ---------------------------------------------------------------------------
-- sequence
-- ---------------------------------------------------------------------------

local function read_events(ctx)
  local text = args.value(ctx, "events")
  local path = args.value(ctx, "file")
  if path then
    local data = kwik.fs.read(path)
    if not data then
      log.failure(1, "cannot read " .. path, "pass --file <events.json>")
    end
    text = data
  end
  if not text then
    log.failure(1, "kwik interact sequence needs --file <events.json> or --events '<json>'",
      USAGE)
  end

  local decoded, err = kwik.json_decode(text)
  if decoded == nil then
    log.failure(1, "events are not valid JSON: " .. tostring(err))
  end

  local events = decoded
  local step = nil
  if type(decoded) == "table" and decoded.events ~= nil then
    events = decoded.events
    step = decoded.stepMs
  end
  if type(events) ~= "table" then
    log.failure(1, "events must be a list, or an object with an `events` list")
  end

  for i, event in ipairs(events) do
    local channel = event.channel
    if channel == nil or not CHANNELS[channel] then
      log.failure(1, string.format("event %d has no valid channel: %s",
        i, tostring(channel)), "one of: " .. channel_names())
    end
  end

  local body = { events = events }
  if step ~= nil then body.stepMs = step end
  return body
end

local function sequence(ctx, root)
  local body = read_events(ctx)
  local url = endpoint(ctx, SEQUENCE_PATH)

  if args.bool(ctx, "dry-run") then
    if ctx.flags.json == true then
      print(kwik.json_encode({ url = url, body = body }))
    else
      log.step("would POST %s", url)
      log.note("%s", kwik.json_encode(body))
    end
    return 0
  end

  local response, err = http.post_json(url, body, { timeout = number_flag(ctx, "timeout") })
  if not response then
    log.failure(4, "cannot reach " .. url .. ": " .. tostring(err),
      "start the simulator's HTTP server or point --url at a stub")
  end
  if not response.ok then
    log.failure(3, string.format("endpoint returned HTTP %d", response.status),
      "response body: " .. tostring(response.body):sub(1, 200))
  end

  local decoded, derr = http.decode(response)
  if not decoded then
    log.failure(3, "endpoint did not return JSON: " .. tostring(derr))
  end
  if decoded.success == false then
    log.failure(3, "sequence failed: " .. tostring(decoded.error or "unknown error"))
  end

  if ctx.flags.json == true then
    print(kwik.json_encode(decoded))
  else
    log.ok("dispatched %d events (HTTP %d)", #body.events, response.status)
  end
  return 0
end

-- ---------------------------------------------------------------------------

function M.run(ctx)
  local root = args.value(ctx, "project", ".")
  project.require_project(root)

  local sub = ctx.positional[1]

  if sub == nil or sub == "list" or sub == "ls" then
    return list_layers(ctx, root)
  end
  if sub == "send" or sub == "dispatch" or sub == "tap" or sub == "mouse" then
    return send(ctx, root)
  end
  if sub == "sequence" or sub == "seq" then
    return sequence(ctx, root)
  end

  -- `kwik interact <layer>` is a shorthand for `send`. A layer name is never a
  -- reserved word here, so this cannot shadow a subcommand.
  if not CHANNELS[sub] and sub:sub(1, 1) ~= "-" then
    ctx.flags.layer = sub
    return send(ctx, root)
  end

  log.failure(1, "unknown interact subcommand " .. tostring(sub), USAGE)
end

return M
