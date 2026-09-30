-- commands/screenshot — save a PNG of the running Simulator's screen.
--
-- The capture happens inside the Simulator: its HTTP server has a
-- `GET /api/screenshot` route that does `display.captureScreen` and returns the
-- bytes. The OS-level alternative (`screencapture`) needs Screen Recording
-- permission and a window id, which a CLI often cannot get, and it would include
-- the window chrome; this way the CLI gets exactly the stage pixels.
--
-- The file lands at a fixed path so an agent can find it without being told,
-- like `.kwik/logs/simulator.log`. `--book`/`--page` select and render the page
-- first, because a cold Simulator's screen is the previous page.

local args = require("lib.args")
local http = require("lib.http")
local log = require("lib.log")
local project = require("lib.project")

local M = {}

local DEFAULT_URL = "http://127.0.0.1:9090"
local PNG_MAGIC = "\137PNG\r\n\26\n"

local USAGE = table.concat({
  "usage: kwik screenshot [path] [--out <file>] [--url <base>]",
  "       kwik screenshot [path] --book <book> --page <page> [--out <file>]",
}, "\n       ")

local function base_url(ctx)
  return (args.value(ctx, "url", DEFAULT_URL)):gsub("/+$", "")
end

local function timeout(ctx)
  local raw = args.value(ctx, "timeout")
  if raw == nil then
    return 30
  end
  local n = tonumber(raw)
  if not n then
    log.failure(1, "--timeout needs a number of seconds, got " .. tostring(raw))
  end
  return n
end

-- render_page(ctx, base, book, page) -> ok, err
--
-- The same selection the GET routes do, so the screenshot is of the page asked
-- for. Best effort: a failed selection is reported, and the capture still runs.
local function render_page(ctx, base, book, page)
  if not book or not page then
    return true
  end
  local url = base .. "/" .. book .. "/" .. page
  local response, err = http.request("GET", url, { timeout = timeout(ctx) })
  if not response then
    return false, url .. ": " .. tostring(err)
  end
  if not response.ok then
    return false, string.format("%s: HTTP %d", url, response.status)
  end
  return true
end

function M.run(ctx)
  local root = ctx.positional[1] or args.value(ctx, "project", ".")
  project.require_project(root)

  local out = args.value(ctx, "out") or (root .. "/.kwik/logs/screenshot.png")
  local base = base_url(ctx)

  local book = args.value(ctx, "book")
  local page = args.value(ctx, "page")
  if book and not page then
    log.failure(1, "--book needs --page too", USAGE)
  end

  local rendered, rerr = render_page(ctx, base, book, page)
  if not rendered then
    log.warn("could not select %s/%s before capturing: %s", tostring(book), tostring(page), tostring(rerr))
  end

  local url = base .. "/api/screenshot"
  local response, err = http.request("GET", url, { timeout = timeout(ctx) })
  if not response then
    log.failure(4, "cannot reach " .. url .. ": " .. tostring(err),
      "start it with: kwik run <project> (and env.props.httpServer = true in main.lua)")
  end
  if not response.ok then
    log.failure(3, string.format("screenshot failed: HTTP %d", response.status),
      "response body: " .. tostring(response.body):sub(1, 200))
  end

  local body = response.body or ""
  if body:sub(1, #PNG_MAGIC) ~= PNG_MAGIC then
    log.failure(3, "the server did not return a PNG",
      "response body: " .. tostring(body):sub(1, 200))
  end

  local _, werr = kwik.fs.write(out, body)
  if werr then
    log.failure(10, "cannot write " .. out .. ": " .. tostring(werr))
  end

  if ctx.flags.json == true then
    print(kwik.json_encode({
      path = out,
      bytes = #body,
      book = book,
      page = page,
      url = url,
    }))
    return 0
  end

  log.ok("screenshot: %s (%d bytes)", out, #body)
  if book and page and rendered then
    log.note("%s/%s", book, page)
  end
  return 0
end

return M
