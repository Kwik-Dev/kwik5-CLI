-- commands/doctor — check the environment and the project.
--
-- Every check prints ok / warn / fail with the next step. Exit 0 when healthy,
-- 2 when any check failed (SPEC.md §9). --json emits the same checks as a
-- machine-readable document (ISSUES #8).

local args = require("lib.args")
local log = require("lib.log")
local project = require("lib.project")
local release = require("lib.release")
local shell = require("lib.shell")
local sim = require("lib.sim")
local toolchain = require("lib.toolchain")

local M = {}

-- venv_source(entry) -> which interpreter python3 resolved to, for the message
--
-- REX.3c: the venv is preferred over PATH, and doctor must say which one it
-- used — a bare "python3 ✓" would hide that the packages a project needs are in
-- ~/.kwik/venv while the one on PATH is not.
local function venv_source(entry)
  if entry.source == "venv" then
    return "the kwik venv, preferred over PATH"
  end
  return "from PATH; there is no kwik venv"
end

-- doctor_any_missing(probes) -> bool: at least one tool is missing or wrong
local function doctor_any_missing(probes)
  for _, entry in ipairs(probes) do
    if entry.status ~= "ok" then
      return true
    end
  end
  return false
end

local SKINS = {
  "kwikEditorLandscape.lua",
  "kwikEditorLandscape2x.lua",
  "kwikEditorPortrait.lua",
  "kwikEditorPortrait2x.lua",
}

function M.run(ctx)
  local root = ctx.positional[1] or "."
  local json = ctx.flags.json == true
  local failures = 0
  local checks = {}

  -- --json is the machine-readable contract: nothing but the JSON document on
  -- stdout (ISSUES #8).
  if json then
    log.set_quiet(true)
  end

  local current = nil

  local function start(name)
    current = { name = name, status = "ok", notes = {} }
    checks[#checks + 1] = current
  end

  local function note(fmt, ...)
    local msg
    if select("#", ...) > 0 then
      msg = string.format(fmt, ...)
    else
      msg = tostring(fmt)
    end
    current.notes[#current.notes + 1] = msg
    log.note("%s", msg)
  end

  local function ok(fmt, ...)
    current.status = "ok"
    current.message = string.format(fmt, ...)
    log.ok(fmt, ...)
  end

  local function warn(fmt, ...)
    current.status = "warn"
    current.message = string.format(fmt, ...)
    log.warn(fmt, ...)
  end

  local function bad(fmt, ...)
    failures = failures + 1
    current.status = "fail"
    current.message = string.format(fmt, ...)
    log.fail(fmt, ...)
  end

  log.step("environment")

  start("git")
  if shell.run("git --version") == 0 then
    ok("git is available")
  else
    bad("git is not available on PATH")
  end

  -- The optional toolchain (SPEC.md §30, REX.3c): ffmpeg, ffprobe, python3 +
  -- packages and (macOS) iconutil. Nothing here is a prerequisite, so a missing
  -- tool is a warn — the exit code is reserved for things that really fail. A
  -- tool that is present but wrong is a warn too, and it never reads as ✓: an
  -- ffmpeg without a theora encoder cannot produce `ogv` (RVC.3b).
  local probes = toolchain.probe({})
  for _, entry in ipairs(probes) do
    start(entry.id)
    if entry.id == "ffmpeg" then
      if entry.status == "ok" then
        ok("ffmpeg %s at %s has the theora encoder (ogv available)",
          tostring(entry.version or "?"), tostring(entry.path))
      elseif entry.reason == "no-theora" then
        warn("ffmpeg %s at %s has no theora encoder: ogv output is unavailable",
          tostring(entry.version or "?"), tostring(entry.path))
        note("stock Homebrew ffmpeg no longer ships libtheora; install ffmpeg-full (RVC.3b)")
        note("`kwik record` still works; only `ogv` needs theora")
      elseif entry.status == "missing" then
        warn("ffmpeg is not installed — `kwik record` and `ogv` output need it")
        note("without it: %s", entry.missing)
      else
        warn("%s did not run", tostring(entry.path))
      end
      note("gates: %s", entry.gates)
    elseif entry.id == "ffprobe" then
      if entry.status == "ok" then
        ok("ffprobe %s is available (durations in the kwik asset report)", tostring(entry.version or "?"))
      elseif entry.status == "missing" then
        warn("ffprobe is not installed — the `kwik asset` HTML report needs it for durations")
        note("without it: %s", entry.missing)
      else
        warn("%s did not run", tostring(entry.path))
      end
      note("gates: %s", entry.gates)
    elseif entry.id == "python3" then
      if entry.status == "ok" then
        ok("python3 %s at %s (%s) with psd-tools, pillow, pyyaml and numpy",
          tostring(entry.version or "?"), tostring(entry.path), venv_source(entry))
      elseif entry.reason == "no-packages" then
        warn("python3 %s at %s (%s) cannot import %s",
          tostring(entry.version or "?"), tostring(entry.path), venv_source(entry),
          table.concat(entry.missing_packages or {}, ", "))
        note("`kwik psd new` and `kwik icon` exit 8 until they are there")
      elseif entry.status == "missing" then
        warn("python3 is not installed — `kwik psd new` and `kwik icon` need it")
        note("without it: %s", entry.missing)
      else
        warn("%s did not run", tostring(entry.path))
      end
      note("gates: %s", entry.gates)
    elseif entry.id == "iconutil" then
      if entry.status == "ok" then
        ok("iconutil is available (kwik icon builds Icon-osx.icns)")
      else
        warn("iconutil is not on PATH; `kwik icon` will keep icon.iconset and skip the .icns")
      end
    end
  end
  if #probes > 0 and doctor_any_missing(probes) then
    note("run: kwik setup  (asks about each one; installs nothing until you answer)")
  end

  start("simulator")
  local simpath, source = sim.resolve({ flag = args.value(ctx, "solar2d") })
  if simpath and kwik.fs.is_file(simpath) then
    ok("Solar2D Simulator: %s (%s)", simpath, source)
  elseif simpath then
    bad("Simulator path from %s is not a file: %s", source, simpath)
  else
    bad("Solar2D Simulator not found")
    for _, c in ipairs(sim.candidates()) do
      note("looked for: %s", c)
    end
    note("set KWIK_SOLAR2D_PATH or pass --solar2d <path>")
  end

  -- The release check and the `--installer script` fallback shell out to curl,
  -- so a missing curl must not read as a network failure (ISSUES #5).
  start("curl")
  if shell.available("curl") then
    ok("curl is available")
  else
    warn("curl is not available; the release channel and --installer script need it")
    note("the native installer (kwik install / kwik update) does not need curl")
  end

  log.step("project")
  local manifest = project.load(root)
  if manifest then
    -- The shape is worth reporting: a v1 project works because it is migrated on
    -- read, and the next install/update writes v2. Silence here would make that
    -- indistinguishable from "already migrated" (§9.6.3).
    local from = project.was_migrated(manifest)
    if from then
      start("manifest")
      ok("v%d, upgraded in memory from v%d", project.MANIFEST_VERSION, from)
      note("the next `kwik install` or `kwik update` writes it back")
    end
  end
  if not manifest then
    start("project")
    warn("%s is not a kwik project (no %s)", root, project.FILE)
    note("create one with: kwik new <name>")
  else
    start("main.lua")
    if kwik.fs.is_file(root .. "/Solar2D/main.lua") then
      ok("Solar2D/main.lua is present")
    else
      bad("Solar2D/main.lua is missing from %s", root)
    end

    start("modules")
    if kwik.fs.is_file(root .. "/Solar2D/lua_modules/kwiksher/kwik.lua") then
      ok("Kwik modules are installed")
    else
      bad("Kwik modules are not installed")
      note("run: kwik update %s", root)
    end

    start("skins")
    local skins = kwik.skins_dir()
    local missing = {}
    for _, name in ipairs(SKINS) do
      if not kwik.fs.is_file(skins .. "/" .. name) then
        missing[#missing + 1] = name
      end
    end
    if #missing == 0 then
      ok("Simulator skins are installed")
    else
      warn("%d skin file(s) missing from %s", #missing, skins)
      note("run: kwik update %s", root)
    end

    start("exporter")
    if manifest.exporter and manifest.exporter.file then
      if kwik.fs.is_file(root .. "/" .. manifest.exporter.file) then
        ok("Photoshop exporter is in %s", manifest.exporter.file)
      else
        warn("exporter %s is missing", manifest.exporter.file)
        note("run: kwik update %s --exporter", root)
      end
    else
      current.status = "skip"
      current.message = "no Photoshop exporter recorded"
    end

    -- The mailbox is a separate question from the .ccx on disk: the bundle can be
    -- installed and the panel still never opened, which is the usual reason
    -- `kwik exporter` commands do nothing. Report, never fail -- a project with
    -- no Photoshop is normal (SPEC §28.4).
    --
    -- A separate check, not more lines on the exporter row: doctor's ok()/warn()
    -- overwrite `current`, so sharing one row would let a connected panel hide a
    -- missing .ccx in --json.
    start("exporter mailbox")
    local hb = kwik.exporter.heartbeat(root)
    if hb and hb.fresh then
      ok("exporter panel is connected (plugin %s)", tostring(hb.plugin))
    elseif hb then
      warn("exporter panel is not polling (last heartbeat %ss ago)", tostring(hb.age_s))
      note("open Photoshop and the Kwik Exporter panel")
    else
      current.status = "skip"
      current.message = "exporter panel has not run in this project yet"
    end
  end

  start("release")
  if args.bool(ctx, "offline") then
    current.offline = true
    current.message = "release channel not checked (--offline)"
    log.step("release channel (skipped: --offline)")
  else
    log.step("release channel")
    local latest, err = release.latest()
    if not latest then
      warn("%s", tostring(err))
    elseif latest.has_plugin then
      ok("latest release %s publishes kwik5-plugin.tgz", tostring(latest.tag))
    else
      bad("latest release %s has no kwik5-plugin.tgz asset", tostring(latest.tag))
      note("module installation will fail until the release is fixed")
    end

    if latest and manifest and manifest.plugin then
      local installed = tostring(manifest.plugin.tag)
      if latest.tag and installed ~= tostring(latest.tag) then
        warn("modules are at %s, latest is %s", installed, tostring(latest.tag))
        note("run: kwik update %s", root)
      end

      -- The recorded digest catches a re-uploaded asset under the same tag
      -- (ISSUES #23). A mismatch is a warn, not a failure: the fix is the same
      -- `kwik update`, and the modules check above is what fails when nothing is
      -- installed at all. A manifest written by the script installer records no
      -- digest, so there is nothing to compare there.
      local digest = manifest.plugin.digest
      if digest and latest.digest and digest ~= latest.digest then
        warn("the installed plugin digest %s does not match release %s's %s",
          tostring(digest):sub(1, 12), tostring(latest.tag), tostring(latest.digest):sub(1, 12))
        note("the same tag was re-uploaded; run: kwik update %s", root)
      end
    end
  end

  if json then
    print(kwik.json_encode({
      ok = failures == 0,
      failures = failures,
      checks = checks,
      tools = toolchain.report(probes),
    }))
    if failures > 0 then
      return 2
    end
    return 0
  end

  print("")
  if failures > 0 then
    log.step("%d check(s) failed", failures)
    return 2
  end
  log.step("no problems found")
  return 0
end

return M
