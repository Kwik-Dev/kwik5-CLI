-- commands/recording — record the running Simulator to a video (SPEC.md §25).
--
-- The capture happens **inside** the Simulator: its HTTP server has
-- `/api/recording/{start,stop,status}` (and `DELETE /api/recording`), and a
-- timer in the Simulator writes `<id>-frame-%05d.png` into the Simulator's own
-- temporary directory (SPEC §25.2–§25.5). The CLI starts the loop, waits, stops
-- it, reads the frames off disk and assembles them with `ffmpeg` — no Screen
-- Recording permission, no window chrome, no per-frame HTTP round trip.
--
-- This is the CLI half (ROADMAP 3.2). `kwik test test/e2e --record` is 3.3.

local args = require("lib.args")
local http = require("lib.http")
local log = require("lib.log")
local project = require("lib.project")
local shell = require("lib.shell")

local M = {}

local DEFAULT_URL = "http://127.0.0.1:9090"
local DEFAULT_FPS = 15
local DEFAULT_SECONDS = 5
-- The route caps any recording at this many frames (SPEC §25.3); the CLI clamps
-- before asking so the cap the server applies is never a surprise.
local MAX_FRAMES = 1800
-- Seconds between `status` polls while waiting. The route's timer parks itself
-- at `maxFrames`, so polling stops the wait as soon as the frames are done.
local POLL_SECONDS = 0.5
local HTTP_TIMEOUT = 30

local USAGE = table.concat({
  "usage: kwik record [path] [--out <file>] [--url <base>]",
  "[--book <b> --page <p>] [--fps <n>] [--seconds <s> | --frames <n>]",
  "[--keep-frames] [--timeout <s>] [--force] [--stop] [--json]",
}, "\n       ")

local function base_url(ctx)
  return (args.value(ctx, "url", DEFAULT_URL)):gsub("/+$", "")
end

-- number(ctx, name, default) -> a number, or a usage error
local function number(ctx, name, default)
  local raw = args.value(ctx, name)
  if raw == nil then
    return default
  end
  local n = tonumber(raw)
  if not n then
    log.failure(1, "--" .. name .. " needs a number, got " .. tostring(raw), USAGE)
  end
  return n
end

-- get_json(ctx, base, path) -> value
--
-- The recording routes carry failures either as a non-2xx status or as an
-- `{error=…}` body on a 200 (SPEC §25.3), so both are diagnosed here. An
-- unreachable server is exit 4, a bad response exit 3.
local function get_json(ctx, base, path)
  local url = base .. path
  local response, err = http.request("GET", url, { timeout = HTTP_TIMEOUT })
  if not response then
    log.failure(4, "cannot reach " .. url .. ": " .. tostring(err),
      "start it with: kwik run <project> (and env.props.httpServer = true in main.lua)")
  end
  if not response.ok then
    log.failure(3, string.format("%s: HTTP %d", url, response.status),
      "response body: " .. tostring(response.body):sub(1, 200))
  end
  local value, derr = http.decode(response)
  if value == nil then
    log.failure(3, url .. ": " .. tostring(derr))
  end
  return value
end

-- ffmpeg_available() -> bool
--
-- `lib.shell.available` probes with `<name> --version`, but ffmpeg only accepts
-- the single-dash `-version` (it exits 8 on `--version`), so the generic probe
-- reports a false negative. Ask the shell where ffmpeg is instead.
local function ffmpeg_available()
  -- lib.shell.which exists for exactly this: `available` probes `--version`,
  -- which ffmpeg rejects, and the probe then reports a false negative.
  return shell.which("ffmpeg")
end

-- remove_frames(ctx, base) -> bool
--
-- `DELETE /api/recording` removes the frame files. Best effort: a failure to
-- remove them is not a recording failure (the frames are already assembled).
local function remove_frames(ctx, base)
  local response, _ = http.request("DELETE", base .. "/api/recording", { timeout = HTTP_TIMEOUT })
  return response ~= nil and response.ok
end

-- render_page(ctx, base, book, page) -> ok, err
--
-- The same page selection `screenshot` does, so the recording is of the page
-- asked for. Best effort: a failed selection is reported, and the recording
-- still runs.
local function render_page(ctx, base, book, page)
  local url = base .. "/" .. book .. "/" .. page
  local response, err = http.request("GET", url, { timeout = HTTP_TIMEOUT })
  if not response then
    return false, url .. ": " .. tostring(err)
  end
  if not response.ok then
    return false, string.format("%s: HTTP %d", url, response.status)
  end
  return true
end

-- build_ffmpeg(dir, pattern, fps, out) -> the shell command (SPEC §25.8)
--
-- `libx264` + `yuv420p` needs even dimensions, so the `scale` filter is
-- required; `-framerate` is the input rate, kept equal to the recording fps so
-- playback is real-time even when the Simulator drops frames.
local function build_ffmpeg(dir, pattern, fps, out)
  local format = ""
  if out:lower():sub(-4) == ".mov" then
    format = " -f mov"
  end
  return string.format(
    "ffmpeg -y -framerate %d -i %s -c:v libx264 -pix_fmt yuv420p "
      .. "-vf \"scale=trunc(iw/2)*2:trunc(ih/2)*2\"%s %s",
    math.floor(fps + 0.5), shell.quote(dir .. "/" .. pattern), format, shell.quote(out))
end

-- wait_for(ctx, base, seconds, hard_timeout, maxFrames)
--
-- Wait `seconds`, but stop early once the Simulator reports the recording
-- parked (its timer finishes at `maxFrames`, so `recording` goes false) or has
-- written every frame. `hard_timeout` bounds a recording whose timer never
-- finishes.
local function wait_for(ctx, base, seconds, hard_timeout, maxFrames)
  local start = os.time()
  while true do
    local status = get_json(ctx, base, "/api/recording/status")
    if status.recording == false then
      return
    end
    local frame = tonumber(status.frame)
    if maxFrames and frame and frame >= maxFrames then
      return
    end
    local elapsed = os.time() - start
    if elapsed >= seconds then
      return
    end
    if elapsed >= hard_timeout then
      log.warn("--timeout reached; stopping the recording")
      return
    end
    -- `lib.editor` uses the same shell sleep; there is no `kwik.sleep` host.
    shell.run("sleep " .. POLL_SECONDS)
  end
end

-- stop_only(ctx, base) — `kwik record --stop`: find and stop a hand-run
-- recording, print the frame info, and assemble nothing (SPEC §25.7).
local function stop_only(ctx, base)
  local status = get_json(ctx, base, "/api/recording/status")
  local stop = get_json(ctx, base, "/api/recording/stop")
  local frames = tonumber(stop.frames) or 0

  if args.bool(ctx, "json") then
    print(kwik.json_encode({
      id = stop.id,
      frames = frames,
      fps = stop.fps,
      dir = stop.dir,
      pattern = stop.pattern,
      wasRecording = status.recording == true,
    }))
    return 0
  end

  if status.recording == true then
    log.ok("stopped the recording (%d frames)", frames)
  else
    log.note("no recording was running; the last one had %d frames", frames)
  end
  if stop.dir then
    log.note("frames: %s/%s", stop.dir, tostring(stop.pattern))
  end
  return 0
end

function M.run(ctx)
  local root = ctx.positional[1] or args.value(ctx, "project", ".")
  project.require_project(root)

  local base = base_url(ctx)
  if args.bool(ctx, "stop") then
    return stop_only(ctx, base)
  end

  local out = args.value(ctx, "out") or (root .. "/.kwik/logs/recording.mp4")

  local book = args.value(ctx, "book")
  local page = args.value(ctx, "page")
  if book and not page then
    log.failure(1, "--book needs --page too", USAGE)
  end
  if book and page then
    local ok, err = render_page(ctx, base, book, page)
    if not ok then
      log.warn("could not select %s/%s before recording: %s", book, page, tostring(err))
    end
  end

  local requested_fps = number(ctx, "fps", DEFAULT_FPS)
  if requested_fps < 1 then
    log.failure(1, "--fps must be a positive number", USAGE)
  end

  local seconds, maxFrames
  if args.value(ctx, "frames") then
    maxFrames = math.floor(number(ctx, "frames", 1))
    seconds = maxFrames / requested_fps
  else
    seconds = number(ctx, "seconds", DEFAULT_SECONDS)
    maxFrames = math.floor(seconds * requested_fps + 0.5)
  end
  if seconds < 0 then
    log.failure(1, "--seconds must not be negative", USAGE)
  end
  if maxFrames < 1 then
    maxFrames = 1
  end
  if maxFrames > MAX_FRAMES then
    maxFrames = MAX_FRAMES
    log.warn("the recording is capped at %d frames (SPEC.md §25.3)", MAX_FRAMES)
  end

  local hard_timeout = number(ctx, "timeout", seconds + 10)
  if hard_timeout < seconds then
    hard_timeout = seconds
  end

  local query = string.format("/api/recording/start?fps=%d&maxFrames=%d",
    math.floor(requested_fps + 0.5), maxFrames)
  if args.bool(ctx, "force") then
    query = query .. "&force=1"
  end
  local start = get_json(ctx, base, query)
  if start.error then
    log.failure(3, "the Simulator refused to start: " .. tostring(start.error),
      "one recording at a time; use --force to replace it")
  end
  if not start.dir or not start.pattern then
    log.failure(3, "the server did not return a frame directory/pattern",
      "response: " .. tostring(kwik.json_encode(start)))
  end

  wait_for(ctx, base, seconds, hard_timeout, maxFrames)

  local stop = get_json(ctx, base, "/api/recording/stop")
  local frames = tonumber(stop.frames) or 0
  local dir = stop.dir or start.dir
  local pattern = stop.pattern or start.pattern
  local fps = tonumber(stop.fps) or requested_fps

  if frames < 1 then
    log.failure(3, "no frames were captured",
      "is the Simulator running the project? `kwik run <project>`")
  end

  if not ffmpeg_available() then
    log.failure(3, "ffmpeg is not on PATH",
      "the frames are kept in " .. tostring(dir) .. "; install ffmpeg (e.g. brew install ffmpeg)")
  end

  local parent = out:match("^(.*)/[^/]+$")
  if parent then
    kwik.fs.mkdir(parent)
  end

  local cmd = build_ffmpeg(dir, pattern, fps, out)
  local code, _, stderr = shell.run(cmd)
  if code ~= 0 then
    local tail = tostring(stderr or ""):gsub("%s+$", "")
    tail = tail:sub(-400)
    log.failure(3, "ffmpeg failed (exit " .. tostring(code) .. "): " .. tail,
      "the frames are kept in " .. tostring(dir))
  end

  local bytes = 0
  local data = kwik.fs.read(out)
  if data then
    bytes = #data
  end

  if not args.bool(ctx, "keep-frames") then
    remove_frames(ctx, base)
  end

  if args.bool(ctx, "json") then
    print(kwik.json_encode({
      path = out,
      frames = frames,
      fps = fps,
      requestedFps = requested_fps,
      seconds = seconds,
      bytes = bytes,
      frames_dir = dir,
    }))
    return 0
  end

  log.ok("recording: %s (%d frames, %d bytes)", out, frames, bytes)
  return 0
end

return M
