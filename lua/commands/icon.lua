-- commands/icon — icon PSDs and every icon image (`kwik icon`, SPEC.md §29).
--
--   * `list`    — the target matrix and the reserved PSD layer names. Offline.
--   * `new`     — place one square artwork into `icon.psd` (+ `splash.psd`),
--                 then cut every image the catalog names. The plan is built
--                 HERE and frozen in `<out>/icons.json`, so `--dry-run --json`
--                 is exact without Python.
--   * `render`  — re-cut every image from the PSDs. This is the refine loop:
--                 edit the master in Photoshop, run this, run `install`.
--   * `check`   — native validation of a tree against its manifest: sizes, the
--                 iOS "no alpha channel" rule, missing masters (exit 3).
--   * `install` — copy the result into `Solar2D/` (Images.xcassets,
--                 AndroidResources/res, mySplashScreen.png, Icon-osx.icns…).
--
-- Python does only the pixel work (layered PSD writing, resampling, masking):
-- share/create_icons.py is a dumb renderer of the manifest, because authoring a
-- PSD belongs in the wrapped tool the way `kwik psd` wraps it (D-K), and every
-- size decision belongs in Lua so it can be checked without Python (D-N).
--
-- Exit codes follow SPEC.md §13: 1 usage, 3 conflict or a check finding, 8 the
-- Python toolchain failing, 9 not a project (`install`), 10 a post-generation
-- mismatch (that is a CLI bug, not a user error).

local args = require("lib.args")
local icons = require("lib.icons")
local install = require("lib.icon_install")
local log = require("lib.log")
local project = require("lib.project")
local shell = require("lib.shell")
local toolchain = require("lib.toolchain")

local M = {}

local VERBS = {
  list = "list", ls = "list",
  new = "new", create = "new",
  render = "render", regenerate = "render",
  check = "check", verify = "check",
  install = "install", deploy = "install",
}

local USAGE = table.concat({
  "usage: kwik icon [list] [--json]",
  "       kwik icon new <source> [--out <dir>] [--target <t>[,…]] [--fit contain|cover|stretch|none]",
  "         [--padding <pct>] [--background <#rrggbb|none|<image>>] [--mask none|rounded|squircle|circle]",
  "         [--radius <pct>] [--foreground <image>] [--splash <image>] [--splash-scale <pct>]",
  "         [--adaptive-background color|image] [--ios-opaque|--no-ios-opaque]",
  "         [--no-psd|--psd-only] [--force] [--dry-run] [--json]",
  "       kwik icon render <dir|psd> [--out <dir>] [--force] [--dry-run] [--json]",
  "       kwik icon check <dir> [--json]",
  "       kwik icon install <dir> [--project <path>] [--force] [--dry-run] [--json]",
}, "\n       ")

local BUNDLED = "create_icons.py"

local PYTHON_HINT = "install Python 3 and the image packages: pip3 install pillow numpy psd-tools"

-- pip_hint(python, source) -> the line that installs the packages into the interpreter run_python chose.
--
-- D-R's "say which one you used": the venv is where `kwik setup` puts them, so a venv run that
-- fails must not send the reader to `pip3`, which installs into the system interpreter and fixes
-- nothing (kwik5-CLI#35).
local function pip_hint(python, source)
  if source == "venv" then
    return string.format("install them into the venv: %s -m pip install pillow numpy psd-tools",
      shell.quote(python))
  end
  return PYTHON_HINT
end

-- ---------------------------------------------------------------------------
-- helpers
-- ---------------------------------------------------------------------------

-- script_path() -> the bundled renderer written to a temp file
--
-- The CLI owns the tool, not the project: the script is read out of the binary
-- with kwik.resource.read and removed after the run (same rule as `kwik psd`).
local function script_path()
  local content, err = kwik.resource.read(BUNDLED)
  if not content then
    log.failure(10, "the bundled " .. BUNDLED .. " is missing: " .. tostring(err),
      "this is a CLI packaging bug")
  end
  local temp = (kwik.env("TMPDIR") or "/tmp") .. "/kwik-" .. tostring(os.time())
    .. "-" .. tostring(math.random(1, 1000000)) .. "-" .. BUNDLED
  local wrote, werr = kwik.fs.write(temp, content)
  if not wrote then
    log.failure(8, "cannot write the bundled script to " .. temp .. ": " .. tostring(werr), PYTHON_HINT)
  end
  return temp
end

-- run_python(verb, script, out, manifest, source, master_dir) -> nothing, or a failure
--
-- The interpreter comes from `lib.toolchain.python()` — venv first, then PATH — because
-- `kwik setup`/`kwik doctor` install and prefer the venv (D-R, kwik5-CLI#35). Running the
-- literal `python3` here meant the one command gated on Pillow could not see the venv it
-- had just been told to use, and the message sent the reader to `pip3` instead.
local function run_python(verb, script, out, manifest, source, master_dir)
  local python, interp_source = toolchain.python()
  if not python then
    log.failure(8, "python3 was not found on PATH and " .. toolchain.VENV .. " does not exist", PYTHON_HINT)
  end
  local py = shell.quote(python)

  if shell.run(py .. " --version") ~= 0 then
    log.failure(8, string.format("the %s interpreter is not runnable: %s", interp_source, python),
      pip_hint(python, interp_source))
  end
  if shell.run(py .. ' -c "import PIL, psd_tools, numpy"') ~= 0 then
    log.failure(8, string.format("%s (%s) cannot import Pillow/numpy/psd-tools", python, interp_source),
      pip_hint(python, interp_source))
  end

  local cmd = string.format("%s %s %s --out %s --manifest %s",
    py, shell.quote(script), verb, shell.quote(out), shell.quote(manifest))
  if source then
    cmd = cmd .. " --source " .. shell.quote(source)
  end
  if master_dir then
    cmd = cmd .. " --master-dir " .. shell.quote(master_dir)
  end

  local code, _, stderr = shell.run(cmd)
  if code ~= 0 then
    if stderr and stderr:match("%S") then
      log.note("%s", (stderr:gsub("%s+$", "")))
    end
    -- the script's own 3 is a bad input, everything else is a tool failure
    if code == 3 then
      log.failure(3, "the icon renderer rejected its input", "check the source image and the PSD layers")
    end
    log.failure(8, string.format("the icon renderer failed (exit %d)", code),
      "check that the PSD still has a layer named 'icon'")
  end
end

local function report_outputs(doc)
  local counts = {}
  for _, o in ipairs(doc.outputs) do
    local family = o.path:match("^([^/]+)/") or "other"
    if o.role ~= "text" or o.path:match("%.json$") then
      counts[family] = (counts[family] or 0) + 1
    end
  end
  local order = { "ios", "android", "launch", "splash", "desktop", "store" }
  local parts = {}
  for _, name in ipairs(order) do
    if counts[name] then
      parts[#parts + 1] = string.format("%s %d", name, counts[name])
    end
  end
  return table.concat(parts, ", ")
end

-- verify(dir, doc, master_dir) -> failures (never silent)
local function verify(dir, doc, master_dir)
  local findings = icons.check(dir, doc, master_dir)
  if #findings == 0 then
    return true
  end
  for _, f in ipairs(findings) do
    log.fail("%s: %s", f.path, f.message)
  end
  return false
end

-- ---------------------------------------------------------------------------
-- list
-- ---------------------------------------------------------------------------

local function list(ctx)
  local catalog = icons.catalog()
  if args.bool(ctx, "json") then
    print(kwik.json_encode(catalog))
    return 0
  end
  log.step("icon targets (%d)", #catalog.targets)
  for _, t in ipairs(catalog.targets) do
    local default = false
    for _, d in ipairs(catalog.defaults) do
      if d == t.name then
        default = true
      end
    end
    log.ok("%-8s %2d file(s)%s", t.name, t.outputs, default and "" or "  (opt-in)")
  end
  log.note("master %dx%d, splash master %dx%d, Android safe zone %d/%d",
    catalog.master.width, catalog.master.height, catalog.splashMaster, catalog.splashMaster,
    catalog.safeZone, catalog.adaptiveCanvas)
  log.note("PSD layers: background, icon (required), foreground, splash; _*-prefixed layers are guides")
  log.note("create a set with: kwik icon new art/app-icon.png")
  return 0
end

-- ---------------------------------------------------------------------------
-- new
-- ---------------------------------------------------------------------------

local function source_size(source)
  if source:lower():match("%.psd$") then
    return nil -- the renderer reads PSDs; Go's decoder does not
  end
  local info, err = kwik.image.info(source, { colours = false, alpha = false })
  if not info then
    log.failure(3, "cannot read " .. source .. ": " .. tostring(err),
      "pass a PNG, JPG, WebP or PSD image")
  end
  return info
end

local function new(ctx, source)
  if not source then
    log.failure(1, "kwik icon new needs a source image", USAGE)
  end
  if not kwik.fs.is_file(source) then
    log.failure(3, "cannot read " .. source, "pass a PNG, JPG, WebP or PSD image")
  end

  local info = source_size(source)
  if info then
    local short = math.min(tonumber(info.width), tonumber(info.height))
    if short < 512 then
      log.warn("%s is only %dx%d; an icon cut from it will be soft (1024 is ideal)",
        source, tonumber(info.width), tonumber(info.height))
    elseif short < icons.MASTER then
      log.warn("%s is %dx%d; the %d master will be upscaled", source,
        tonumber(info.width), tonumber(info.height), icons.MASTER)
    end
  end

  local targets, terr = icons.parse_targets(args.list(ctx, "target"))
  if not targets then
    log.failure(1, terr, USAGE)
  end

  local foreground = args.value(ctx, "foreground")
  local splash = args.value(ctx, "splash")
  for _, pair in ipairs({ { "--foreground", foreground }, { "--splash", splash } }) do
    if pair[2] and not kwik.fs.is_file(pair[2]) then
      log.failure(3, "cannot read " .. pair[1] .. " image " .. pair[2],
        "pass a PNG, JPG or WebP file")
    end
  end

  -- `iconutil` is macOS-only, so the plan asks for `Icon-osx.icns` only where it can exist. Without
  -- this the renderer correctly skipped the file and the verify then failed the whole run (kwik5-CLI#36).
  local have_iconutil = shell.which_path("iconutil") ~= nil

  local options, oerr = icons.normalize_options({
    icns = have_iconutil,
    fit = args.value(ctx, "fit"),
    padding = args.value(ctx, "padding"),
    mask = args.value(ctx, "mask"),
    radius = args.value(ctx, "radius"),
    background = args.value(ctx, "background"),
    adaptiveBackground = args.value(ctx, "adaptive-background"),
    splashScale = args.value(ctx, "splash-scale"),
    iosOpaque = not args.bool(ctx, "no-ios-opaque"),
    foreground = foreground,
    splash = splash,
  })
  if not options then
    log.failure(1, oerr, USAGE)
  end

  local root = args.value(ctx, "project", ".")
  local out = args.value(ctx, "out") or icons.default_out(root)
  local plan = icons.plan(options, targets)
  local doc = icons.build(source, options, plan, { out = out })
  local json = args.bool(ctx, "json")
  local dry_run = args.bool(ctx, "dry-run")
  local force = args.bool(ctx, "force")

  log.step("icon %s -> %dx%d master -> %d file(s)", source, icons.MASTER, icons.MASTER,
    #plan.outputs)
  log.note("targets: %s", table.concat(targets, ", "))
  log.note("fit %s, padding %g%%, mask %s, background %s", options.fit, options.padding,
    options.mask, options.background)
  log.note("PSD masters: %s", (doc.masters.icon or "icon.psd")
    .. (doc.masters.splash and (", " .. doc.masters.splash) or ""))
  if not have_iconutil then
    log.note("no iconutil: Icon-osx.icns is not planned (desktop/mac_icon.command builds it on a Mac)")
  end
  for _, note in ipairs(plan.notes or {}) do
    log.warn("%s", note)
  end

  if dry_run then
    log.step("planning icon new (dry run): nothing is written")
    if json then
      print(kwik.json_encode(doc))
    end
    return 0
  end

  if kwik.fs.is_file(out .. "/" .. icons.MANIFEST) and not force then
    log.failure(3, out .. " already has " .. icons.MANIFEST,
      "use --force to regenerate it, or --out <dir> for a second set")
  end

  local psd_only = args.bool(ctx, "psd-only")
  local no_psd = args.bool(ctx, "no-psd")
  if psd_only and no_psd then
    log.failure(1, "--no-psd and --psd-only contradict each other", USAGE)
  end

  -- Record an absolute source: the manifest must be reproducible from any cwd.
  local abs_source = source
  if not source:match("^/") then
    abs_source = (kwik.env("PWD") or ".") .. "/" .. source
  end
  doc = icons.build(abs_source, options, plan, {
    out = out,
    noPsd = no_psd,
    psdOnly = psd_only,
    sourceSize = info and { info.width, info.height } or nil,
  })
  local wrote, werr = icons.save(out, doc)
  if not wrote then
    log.failure(3, "cannot write " .. out .. "/" .. icons.MANIFEST .. ": " .. tostring(werr),
      "is the directory writable?")
  end

  local script = script_path()
  if not psd_only then
    log.step("rendering %d file(s) into %s", #plan.outputs, out)
  end
  local ok, err = pcall(run_python, "new", script, out, out .. "/" .. icons.MANIFEST, abs_source)
  kwik.fs.rm_rf(script)
  if not ok then
    error(err)
  end

  if no_psd then
    for _, name in pairs(doc.masters) do
      kwik.fs.rm_rf(out .. "/" .. name)
    end
  end

  local doc_now = icons.load(out) or doc
  if psd_only then
    if json then
      print(kwik.json_encode(doc_now))
    end
    local names = { doc_now.masters.icon }
    if doc_now.masters.splash then
      names[#names + 1] = doc_now.masters.splash
    end
    log.ok("master(s) written: %s", table.concat(names, ", "))
    log.note("render the images with: kwik icon render %s", out)
    return 0
  end
  if not verify(out, doc_now) then
    log.failure(10, "the generated files do not match the plan (a CLI bug)",
      "re-run with --json to see the plan")
  end

  if json then
    print(kwik.json_encode(doc_now))
    return 0
  end
  if no_psd then
    log.note("no PSD masters (--no-psd): `kwik icon render` cannot re-cut this tree")
  end
  log.ok("%d file(s) in %s (%s)", #plan.outputs, out, report_outputs(doc_now))
  if not no_psd then
    log.note("refine the PSDs, then: kwik icon render %s && kwik icon install %s", out, out)
  end
  return 0
end

-- ---------------------------------------------------------------------------
-- render
-- ---------------------------------------------------------------------------

local function render(ctx, target)
  if not target then
    log.failure(1, "kwik icon render needs the folder `kwik icon new` wrote", USAGE)
  end
  local dir = target
  if target:lower():match("%.psd$") then
    dir = target:gsub("/[^/]*$", "")
    if dir == "" then
      dir = "."
    end
  end
  local doc, err = icons.load(dir)
  if not doc then
    log.failure(3, dir .. ": " .. tostring(err), "run `kwik icon new <source>` first")
  end

  local out = args.value(ctx, "out") or dir
  local json = args.bool(ctx, "json")
  local dry_run = args.bool(ctx, "dry-run")

  log.step("icon render %s -> %d file(s)", dir, #doc.outputs)
  log.note("masters: %s", table.concat({ doc.masters.icon, doc.masters.splash or "" }, ", "))
  log.note("out: %s", out)

  if dry_run then
    if json then
      print(kwik.json_encode(doc))
    end
    return 0
  end

  local script = script_path()
  local master_dir = (out ~= dir) and dir or nil
  local ok, rerr = pcall(run_python, "render", script, out, dir .. "/" .. icons.MANIFEST, nil,
    master_dir)
  kwik.fs.rm_rf(script)
  if not ok then
    error(rerr)
  end

  if not verify(out, doc, master_dir) then
    log.failure(10, "the rendered files do not match the plan (a CLI bug)",
      "check that the PSD masters were not renamed")
  end

  if json then
    print(kwik.json_encode(doc))
    return 0
  end
  log.ok("%d file(s) in %s (%s)", #doc.outputs, out, report_outputs(doc))
  return 0
end

-- ---------------------------------------------------------------------------
-- check
-- ---------------------------------------------------------------------------

local function check(ctx, dir)
  if not dir then
    log.failure(1, "kwik icon check needs a folder", USAGE)
  end
  local doc, err = icons.load(dir)
  if not doc then
    log.failure(3, dir .. ": " .. tostring(err), "run `kwik icon new <source>` first")
  end

  local findings = icons.check(dir, doc)
  local checked = #doc.outputs

  if args.bool(ctx, "json") then
    print(kwik.json_encode({
      dir = dir,
      ok = #findings == 0,
      checked = checked,
      findings = findings,
      counts = { findings = #findings },
    }))
    return #findings == 0 and 0 or 3
  end

  log.step("checking %s (%d planned file(s))", dir, checked)
  for _, f in ipairs(findings) do
    log.fail("%s  %s: %s", f.path, f.code, f.message)
  end
  if #findings == 0 then
    log.ok("every file matches the manifest (%s)", report_outputs(doc))
    return 0
  end
  log.note("%d finding(s)", #findings)
  return 3
end

-- ---------------------------------------------------------------------------
-- install
-- ---------------------------------------------------------------------------

local function do_install(ctx, dir)
  if not dir then
    log.failure(1, "kwik icon install needs a folder", USAGE)
  end
  local root = args.value(ctx, "project", ".")
  project.require_project(root, "run this from the project, or pass --project <path>")

  local doc, err = icons.load(dir)
  if not doc then
    log.failure(3, dir .. ": " .. tostring(err), "run `kwik icon new <source>` first")
  end

  local rows = install.plan(doc, dir, root)
  if #rows == 0 then
    log.failure(3, dir .. " has no installable targets",
      "generate ios/android/splash/desktop with `kwik icon new --target all`")
  end

  local json = args.bool(ctx, "json")
  local dry_run = args.bool(ctx, "dry-run")
  local force = args.bool(ctx, "force")

  log.step("install %s -> %s", dir, root)
  local conflicts = 0
  for _, row in ipairs(rows) do
    if row.action == "conflict" then
      conflicts = conflicts + 1
    end
    log.note("%-8s %s", row.action, row.to)
  end

  local report = { project = root, dir = dir, rows = rows, conflicts = conflicts,
    dryRun = dry_run, installed = 0, skipped = 0 }

  if dry_run then
    if json then
      print(kwik.json_encode(report))
    end
    return conflicts > 0 and 3 or 0
  end

  if conflicts > 0 and not force then
    if json then
      print(kwik.json_encode(report))
      return 3
    end
    log.note("%d file(s) differ; nothing was written", conflicts)
    log.failure(3, "refusing to overwrite different files",
      "re-run with --force to replace them")
  end

  local installed, skipped = install.apply(rows, force)
  report.installed = installed
  report.skipped = skipped
  report.rows = install.plan(doc, dir, root) -- re-derive the post-write actions

  if json then
    print(kwik.json_encode(report))
    return 0
  end
  log.ok("%d installed, %d already current", installed, skipped)
  log.note("build the device bundle from Solar2D/ when the icons look right")
  return 0
end

-- ---------------------------------------------------------------------------
-- dispatch
-- ---------------------------------------------------------------------------

function M.run(ctx)
  if ctx.flags.json == true then
    log.set_quiet(true)
  end

  local first = ctx.positional[1]
  local verb = "list"
  local target
  if first and VERBS[first] then
    verb = VERBS[first]
    target = ctx.positional[2]
  elseif first then
    log.failure(1, "unknown icon verb " .. tostring(first), USAGE)
  end

  if verb == "list" then
    return list(ctx)
  elseif verb == "new" then
    return new(ctx, target)
  elseif verb == "render" then
    return render(ctx, target)
  elseif verb == "check" then
    return check(ctx, target)
  end
  return do_install(ctx, target)
end

return M
