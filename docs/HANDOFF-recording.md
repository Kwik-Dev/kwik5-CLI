# Handoff — Simulator video recording (`kwik record`)

A feature handoff, kept as the design rationale. **Implemented and verified** (ROADMAP Phase 3,
landed 2026-10-03): the plugin routes, the CLI `kwik record`, and `kwik test test/e2e --record` are
all on `main`, and a real-Simulator run captured 36 frames over 3 s. Read `HANDOFF.md`
first for the repo state, then this. **SPEC §25 is now the contract** (2026-09-30): it resolves
the open questions in §10 and fixes the route surface, so implement from SPEC §25 and treat this
file as the design rationale. Paths are relative to the repository root unless they start with
`docs/`; this document lives in `docs/`. The design is locked to **Option C** below (an
in-Simulator capture loop driven by the HTTP server) — no OS-level `screencapture -v` and no
CLI-side frame polling.

---

## 1. Goal

Record a Kwik book page in the running Solar2D Simulator to a video file, one
frame at a time, so an animation or interaction can be reviewed (and analyzed by
an AI) after the fact. It must work without OS Screen Recording permission and
without window-chrome, and it must be usable both by hand (`kwik record`) and
from the Simulator end-to-end spec (`kwik test test/e2e --record`).

This reuses the machinery `kwik screenshot` already ships (SPEC §22.7,
`lua/commands/screenshot.lua`, the plugin's `serveScreenshot`).

## 2. Why Option C

The capture has to happen **inside** the Simulator's Lua VM: the OS route
(`screencapture`) needs Screen Recording permission and a window id and captures
the desktop; polling `/api/screenshot` from the CLI costs one HTTP round trip
per frame. Instead the Simulator **captures its own frames on a timer** (the
same `display.captureScreen` + `display.save` as the screenshot route), the CLI
asks when to stop and reads the frames off disk, and `ffmpeg` assembles them.

That keeps frame capture off the HTTP path, works on any platform the Simulator
runs on, and gives exact stage pixels.

## 3. Plugin side (`~/GitHub/kwik5-plugin`)

Follow the shape of the existing server code (`kwik/server/index.lua`'s
`serve*` helpers, and `kwik/server/controller/interactionManager.lua` for a
route module). A new `controller/recordingManager.lua` is the natural home.

### 3.1 Routes

```
GET  /api/recording/start?fps=<n>&maxFrames=<n>   -> {id, dir, pattern, fps, frame}
GET  /api/recording/stop                           -> {id, dir, pattern, fps, frames}
GET  /api/recording/frame/<n>                      -> image/png   (optional, remote)
DELETE /api/recording                              -> {removed=true}
```

- `start` is idempotent-ish: a second call while one is running returns
  `{error="already recording", ...}`, or restarts after cancelling.
- `stop` cancels the timer and reports the frame count, directory, and the
  filename pattern so the CLI can point ffmpeg at it.
- `frame/<n>` (optional) makes the feature work when the Simulator is not on the
  CLI's filesystem; the default local path does not need it (see 3.3).
- `DELETE` removes the frame directory. The CLI calls it after ffmpeg (or the
  `stop` handler removes frames when `cleanup=1` is passed and the caller has
  already copied them).

### 3.2 The capture loop

```lua
-- start
local id = "kwikrec-" .. os.time()            -- one recording at a time
recording = { id = id, fps = fps, frame = 0, maxFrames = maxFrames,
              dir = system.TemporaryDirectory, pattern = id .. "-frame-%05d.png" }
recording.timer = timer.performWithDelay(math.floor(1000 / fps), function()
  recording.frame = recording.frame + 1
  local snap = display.captureScreen(false)
  if snap then
    display.save(snap, { filename = string.format(recording.pattern, recording.frame),
                         baseDir = recording.dir })
    snap:removeSelf()
  end
  if recording.frame >= recording.maxFrames then stop() end
end)
```

- `display.captureScreen(false)` + `display.save` is exactly what
  `serveScreenshot` does (`kwik/server/index.lua:217`); no new Solar2D API.
- `pattern` is a **flat** name (prefix + frame number) in
  `system.TemporaryDirectory`, deliberately — see the open question about
  creating a subdirectory.
- `maxFrames` is mandatory (default, say, `fps * 20`) so a forgotten recording
  cannot fill the disk. The route also enforces an absolute cap (e.g. 1800).

### 3.3 Where the frames land

`system.TemporaryDirectory` resolves to a real path on the same machine as the
CLI (`~/Library/Application Support/Corona Simulator/...` on macOS). `stop`
therefore returns an **absolute** `dir`; the CLI reads the `*.png` files
directly with `kwik.fs` and feeds them to `ffmpeg`. No HTTP per frame for the
local case. `GET /api/recording/frame/<n>` exists only for a remote Simulator
(and should be added only when that case is actually needed).

## 4. CLI side (`kwik5-CLI`)

A new `lua/commands/recording.lua` (command `record`, alias `rec`), registered
like `screenshot`. It is a new command, so `help.lua` and SPEC §5/§22 grow a
line.

```
kwik record [path] [--out <file>] [--url <base>] [--book b --page p]
                   [--fps N] [--seconds S | --frames N]
                   [--keep-frames] [--timeout s] [--json]
```

Flow:

1. `project.require_project(root)`; default `--out` =
   `<project>/.kwik/logs/recording.mp4` (the same fixed-dir convention as
   `simulator.log` and `screenshot.png`).
2. If `--book`/`--page`: `GET <base>/<book>/<page>` (render/select) — the same
   helper `screenshot.lua:render_page` uses.
3. `GET <base>/api/recording/start?fps=<n>&maxFrames=<n>` where
   `maxFrames = --frames` or `--seconds * fps`.
4. Wait the requested duration (or until `--frames` are reported) — a bounded
   sleep loop, e.g. `kwik.exec("sleep 0.2")` up to the deadline, so a
   `^C`-interrupted run still stops the recording in step 5.
5. `GET <base>/api/recording/stop` → `{dir, pattern, frames, fps}`.
6. Assemble with `ffmpeg` (see §5). If `ffmpeg` is missing, keep the frames and
   exit 3 with the directory in the message.
7. Unless `--keep-frames`: `DELETE <base>/api/recording` (or `kwik.fs.rm_rf`
   the local frame files / pattern).
8. `--json` prints `{path, frames, fps, seconds, bytes, frames_dir}`.

Exit codes follow the existing ones: **1** usage, **3** the server or ffmpeg
failed, **4** the server is unreachable.

## 5. ffmpeg assembly

```
ffmpeg -y -framerate <fps> -i <dir>/<pattern> -c:v libx264 -pix_fmt yuv420p \
       -vf "scale=trunc(iw/2)*2:trunc(ih/2)*2" <out>
```

- `libx264` + `yuv420p` requires **even** width and height; the stage here is
  480 × 295, so the `scale` filter is required. (Alternative: `-pix_fmt yuv444p`,
  but `yuv420p` is the compatible choice.)
- `-framerate <fps>` is the *input* rate; keep it equal to the recording fps so
  playback is real-time even though the Simulator may have dropped frames. Say
  so in `--json` (`requestedFps` vs `frames/seconds`).
- Output `.mp4` by default; if `--out` ends `.mov`, keep H.264 in mov
  (`-f mov`). `ffmpeg` runs via `kwik.exec` (capture `{code, stdout, stderr}`;
  a non-zero code is exit 3 with the last stderr lines).

## 6. Spec-test integration

Only `test/e2e/pages_spec.lua` launches the real Simulator — the headless
`test/specs/*` lunatest suites have no Simulator and nothing to record.

- `lua/commands/test.lua`: add `--record` (and `--record-fps`, `--record-hold`),
  setting `KWIK_E2E_RECORD` / passing them to the spec via the environment or a
  global. `kwik test` already exposes `kwik.env`.
- `test/e2e/e2e_support.lua`: around each page's `kwik run`:
  1. start the recording (`kwik record` in-process, or the two HTTP calls);
  2. wait for the editor's asset scan as today;
  3. **hold `--record-hold <seconds>`** (default ~2) so the page's animation
     actually plays before the Simulator is stopped — without this the clip is a
     still frame, because the spec stops the Simulator as soon as the asset scan
     finishes;
  4. stop, assemble, and write `<project>/.kwik/logs/record/<page>.mp4`.
- A failed recording must not fail the page check: record the error as a
  warning, keep the page result. The recordings are diagnostic artifacts.
- `.kwik/logs/` is already gitignored by `project.ensure_gitignored`.

## 7. Reuse (do not reinvent)

- `serveScreenshot` (`kwik/server/index.lua:217`) — the capture call, `readFile`,
  the `response:statusCode/contentType/write` API.
- `interactionManager.lua` + `doPost.lua` — how a route module is wired and
  returns JSON.
- `screenshot.lua` — `render_page`, `base_url`, `timeout`, the PNG check, the
  `--json` shape, exit 3/4 conventions.
- `kwik.http.request` (Go `net/http`), `kwik.exec`/`kwik.spawn`,
  `kwik.fs.read/write/list/rm_rf`.
- `interaction_support`/`dispatch_stub.lua` — how a spec spawns and kills a
  helper process with `kwik.spawn`/`kwik.exec("kill …")`, the pattern the e2e
  support would use if recording is started out of process.

## 8. Guardrails

- **Cap frames.** A recording started and never stopped is a disk leak; `stop`,
  `maxFrames`, and an absolute cap all guard it. A Simulator restart loses an
  in-flight recording — treat that as "no frames" rather than an error.
- **`captureScreen` is synchronous and allocates a texture per call.** The
  effective fps is bounded by the render rate; 15 fps is a safe default, 60 will
  drop frames. Do not treat `frames < fps * seconds` as failure; report it.
- **One recording at a time.** `start` while running either refuses or cancels
  the old one explicitly.
- **Do not record audio.** Out of scope.

## 9. Acceptance

1. `kwik run test/sample-books` (interaction/button or animation/blink),
   `kwik record test/sample-books --book animation --page blink --fps 15 --seconds 3 --out /tmp/blink.mp4`
   → an `.mp4` exists, `ffprobe` reports ~3 s, `frames > 1`, and two extracted
   frames differ (the animation moved).
2. `kwik test test/e2e --record` → `<project>/.kwik/logs/record/<page>.mp4` per
   page, and the normal 19 e2e results are unchanged.
3. Guard: `--seconds 600` without a stop does not run forever (cap reported).
4. `ffmpeg` absent → exit 3, frames kept, the directory named in the message.
5. No Screen Recording permission is required; the frames are stage pixels
   (480 × 295 for the editor skin), not the desktop.

## 10. Open questions

**Resolved in SPEC §25.9** (2026-09-30) — the table below is kept for context; implement from
§25, not from this list.

| Question | Resolution |
|---|---|
| Subdirectory vs flat frames | **Flat** `<id>-frame-%05d.png` in `system.TemporaryDirectory`; no `mkdir` dependency |
| `--seconds` vs `--frames` | **Both**; `--seconds` default 5 s, `--frames` overrides; cap 1800 |
| Remote Simulator | **Deferred**; no `frame/<n>` route in v1 |
| Where e2e recordings live | `<project>/.kwik/logs/record/<page>.mp4` |
| `--stop` / `status` route | **Yes** — `kwik record --stop`, backed by `GET /api/recording/status` |

## 11. Files this will touch

| Repo | File | Change |
|---|---|---|
| `kwik5-plugin` | `kwik/server/index.lua` (or `controller/recordingManager.lua` + `doGet.lua`/`doPost.lua`) | the three routes and the capture loop |
| `kwik5-CLI` | `lua/commands/recording.lua` | the `kwik record` command |
| `kwik5-CLI` | `lua/cli.lua`, `lua/commands/help.lua` | register `record`, usage |
| `kwik5-CLI` | `lua/commands/test.lua`, `test/e2e/e2e_support.lua` | `--record` wiring + `--record-hold` |
| `kwik5-CLI` | `README.md`, `SPEC.md` (§5, §25), `test/README.md` | document the command |
| `kwik5-CLI` | `test/go/recording_test.go` (or a spec) | stub the routes, assert the request/ffmpeg/exit codes |
