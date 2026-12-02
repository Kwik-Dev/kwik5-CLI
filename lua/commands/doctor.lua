-- commands/doctor — check the environment and the project.
--
-- Every check prints ok / warn / fail with the next step. Exit 0 when healthy,
-- 2 when any check failed (SPEC.md §9). --json emits the same checks as a
-- machine-readable document (ISSUES #8).

local args = require("lib.args")
local cloud = require("lib.cloud")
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

-- cloud_check(load) -> status, message, notes
--
-- Local only, and that is the point: `cloud.load` reads `~/…/cloud.json`, so this costs no network and
-- works on a plane. `lib/feed.lua` states the rule it would break otherwise — only `doctor`,
-- `version --check` and `update` read the network, and only for the release feed.
--
-- It is a `warn`, never a `fail`: local generation is first-class (D14) and a missing key is not a broken
-- installation, so a healthy local setup must keep exiting 0. It exists because the cloud is in beta and
-- `kwik doctor` is what people run when something does not work — answering "no problems found" to
-- somebody who has no key at all is the one answer that helps nobody.
--
-- The endpoint is printed for the most misleading failure in the client: a beta (Polar *sandbox*) key
-- against the production Worker answers 401 — "that key is not a licence key" — about a perfectly good
-- key, because the two orgs never validate each other's keys.
function M.cloud_check(load)
  local cfg = (load or cloud.load)()
  if type(cfg) == "table" and type(cfg.key) == "string" and cfg.key ~= "" then
    -- `cfg.endpoint` first, `cloud.endpoint()` only as the fallback: the fallback reads the environment
    -- (KWIK_CLOUD_URL) and, with an injected loader, would report a machine's config the test never wrote.
    -- "Kwik Cloud:" in the message because the text renderer prints the check *name* only in --json:
    -- without it the line reads "ok signed in as key:…4f2a" and does not say signed in to what.
    return "ok", "Kwik Cloud: signed in as " .. cloud.fingerprint(cfg.key),
      { "endpoint: " .. tostring(cfg.endpoint or cloud.endpoint()) }
  end
  return "warn", "Kwik Cloud: not signed in — local work needs no key",
    {
      "the cloud is in beta: request a seat at https://kwiksher.com/cloud-sandbox/beta-signup/",
      "then: kwik cloud login --endpoint <the endpoint your invitation quotes>",
    }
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

  -- The cloud: reported here, beside the other environment facts, and before the project (a key is not
  -- a property of the book). Offline; see `cloud_check`.
  start("cloud")
  local cloud_status, cloud_message, cloud_notes = M.cloud_check()
  if cloud_status == "ok" then
    ok("%s", cloud_message)
  else
    warn("%s", cloud_message)
  end
  for _, line in ipairs(cloud_notes) do
    note("%s", line)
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

  -- The four pins, one row each (§9.6.6). `--offline` skips the network entirely
  -- and says so, because a person reading `doctor` needs to know whether "no
  -- update" means "checked" or "did not look".
  start("channels")
  log.step("release channels")
  if args.bool(ctx, "offline") then
    current.offline = true
    current.message = "release channels not checked (--offline)"
    log.step("release channels (skipped: --offline)")
  elseif not manifest then
    current.status = "skip"
    current.message = "no manifest, so there are no pins to compare"
  else
    local rows, worst, counts = release.plan(manifest)

    -- The rows are printed here rather than through ok()/warn(): doctor keeps one
    -- `current` check per section, so four helpers would leave only the last row's
    -- status behind. The verdict is computed from all four and set once below.
    local details = {}
    for _, row in ipairs(rows) do
      local installed = row.installed and tostring(row.installed) or "not pinned"
      if row.action == "keep" then
        log.ok("%-8s %s", row.channel, installed)
      elseif row.action == "update" and tostring(row.available) == installed then
        log.warn("%-8s %s: the asset under this tag was replaced", row.channel, installed)
        details[#details + 1] = string.format(
          "%s: the asset under this tag was replaced (pinned digest %s)",
          row.channel, tostring(row.pinned):sub(1, 12))
      elseif row.action == "update" then
        log.warn("%-8s %s → %s", row.channel, installed, tostring(row.available))
        details[#details + 1] = string.format("%s: installed %s, available %s",
          row.channel, installed, tostring(row.available))
      elseif row.action == "record" then
        log.warn("%-8s not pinned", row.channel)
        details[#details + 1] = string.format("%s: not pinned yet", row.channel)
      elseif row.reason == "unreachable" then
        log.warn("%-8s %s (could not be read)", row.channel, installed)
      else
        log.warn("%-8s %s (nothing published yet)", row.channel, installed)
      end
    end

    if worst == 0 then
      ok("%d channel(s) match their pins", #rows)
    elseif worst == 1 then
      warn("%d channel(s) differ from their pins", counts.changed)
      note("run: kwik update %s", root)
    else
      bad("a release channel could not be read, so this is not an answer")
      note("retry; the unauthenticated rate limit is per IP address")

      -- The feed exists for exactly this: one cached GET that still knows what
      -- each channel was, when four API calls cannot be made (§9.7.2). It is a
      -- note, not a check — a hint must never change an exit code.
      local updated, why = require("lib.feed").refresh({})
      if updated then
        local known = {}
        for _, channel in ipairs(require("lib.feed").CHANNELS) do
          local tag = require("lib.feed").latest(updated, channel)
          if tag then
            known[#known + 1] = channel .. " " .. tag
          end
        end
        if #known > 0 then
          note("the update feed says: %s", table.concat(known, ", "))
        end
      elseif why then
        note("and the update feed is not available either: %s", tostring(why))
      end
    end
    for _, detail in ipairs(details) do
      note("%s", detail)
    end
  end

  -- The declared contract (§9.6.5). The plugin's own `version.txt` is on disk —
  -- the tarball carries it at its root and the installer extracts it into the
  -- module tree — so the strongest check available runs locally, with or without
  -- `--offline`. The template and the panel declare theirs in release assets,
  -- which `update` records in the manifest as 3.3 lands; until a project has them
  -- the rows simply say nothing is declared.
  if manifest then
    start("compat")
    log.step("compat")
    local declared = { cli = tostring(kwik.host_version()) }

    local plugin_version_file = root .. "/Solar2D/lua_modules/kwiksher/version.txt"
    local raw = kwik.fs.is_file(plugin_version_file) and kwik.fs.read(plugin_version_file) or nil
    local parsed = raw and release.parse_version_file(raw) or nil
    if parsed then
      declared.plugin = parsed
      -- The pin is what the manifest recorded; the tree is what is actually
      -- installed. §9.6.4 step 6 is exactly this comparison, and a placeholder
      -- that reached a project (a tarball built without the release stamp) shows
      -- up here rather than at render time.
      local pinned = manifest.plugin and manifest.plugin.tag
      if pinned and parsed.version and tostring(parsed.version) ~= tostring(pinned) then
        warn("the installed plugin says %s, the pin says %s",
          tostring(parsed.version), tostring(pinned))
        note("reinstall it: kwik update %s", root)
      end
    elseif manifest.plugin and manifest.plugin.version then
      declared.plugin = { version = manifest.plugin.version }
    end

    declared.template = manifest.template and {
      version = manifest.template.version,
      requires_cli = manifest.template.requires_cli,
      requires_plugin = manifest.template.requires_plugin,
    } or nil

    local exporter = manifest.exporter or {}
    declared.exporter = {
      version = exporter.version,
      protocol = exporter.protocol,
    }

    local rows, compatible = release.compat(declared)
    for _, row in ipairs(rows) do
      if row.ok then
        ok("%s: %s", row.rule, row.detail)
      else
        bad("%s: %s", row.rule, row.detail)
      end
    end
    if compatible then
      note("nothing declared contradicts this CLI")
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
