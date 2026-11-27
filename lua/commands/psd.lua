-- commands/psd — the layered-PSD helper (`kwik psd`, SPEC.md §27.4).
--
--   * `check` — native: read the YAML scene spec, validate it, resolve the
--               canvas from the project's build.settings, and report each
--               layer's bounds. No Python.
--   * `new`   — run the embedded `share/scripts/create_layered_psd.py` (or an
--               external `--script`) through `lib.scripts`, the one execution
--               path every pipeline tool uses (D19), to write scene.psd plus one
--               PNG per layer.
--
-- The script is wrapped, not reimplemented (docs/UTILITIES.md §3.2): authoring a
-- layered PSD needs a PSD writer and a text rasterizer, which this deliberately
-- thin host does not carry. The embedded copy is the **752-line** writer — the
-- one that does `fit_to`, `extend: mirror`, `gradient` and `chroma_key`; the 188-line
-- copy this command used to extract shipped a PSD with no overscan and no scrim
-- (docs/script-coverage.md §6.1, D19).
--
-- The script's own canvas is fixed 1920x1080 and it swaps x/y into
-- PixelLayer.frompil (docs/UTILITIES.md §3.1). `check` does not repeat those:
-- it resolves the real canvas (1920x1280 / 1280x1920) and reports the design
-- bounds. `new` reports the same bounds check before it runs the script.
--
-- Exit codes follow SPEC.md §13: 1 usage, 3 a bad/unreadable config, 8 the
-- Python toolchain missing or failing, 0 otherwise.

local args = require("lib.args")
local log = require("lib.log")
local psd = require("lib.psd")
local scripts = require("lib.scripts")

local M = {}

-- `check` / `new` are the verbs; a bare `kwik psd <config>` means `new`.
local VERBS = { check = "check", new = "new" }

local USAGE = table.concat({
  "usage: kwik psd [new] <config.yaml> [--out <scene.psd>] [--layers-dir <dir>]",
  "       [--size WxH] [--script <path>] [--dry-run] [--json] [--project <path>]",
  "         (--size is the report canvas: the bundled script keeps its own 1920x1080)",
  "       kwik psd check <config.yaml> [--size WxH] [--json] [--project <path>]",
}, "\n       ")

-- The set member this verb runs (share/scripts/manifest.json, D19).
local BUNDLED = "create_layered_psd"

-- ---------------------------------------------------------------------------
-- shared
-- ---------------------------------------------------------------------------

-- canvas_of(ctx) -> canvas, or a usage failure (exit 1)
local function canvas_of(ctx)
  local canvas, err = psd.canvas(args.value(ctx, "project", "."), args.value(ctx, "size"))
  if not canvas then
    log.failure(1, err, USAGE)
  end
  return canvas
end

-- layers_of(config) -> layers, or a diagnosed bad-config failure (exit 3)
local function layers_of(config)
  local layers, err = psd.load(config)
  if not layers then
    log.failure(3, err, "the config is a `*_scene_layers.yaml` layer list")
  end
  return layers
end

-- report_bounds(report, canvas, fail) — the text form of the bounds check
--
-- `new` prints the out-of-bounds layers as warnings (the script will still run,
-- with its own fixed canvas); `check` prints every layer and treats a
-- finding as a failure.
local function report_bounds(report, canvas, fail)
  for _, l in ipairs(report.layers) do
    local bounds = string.format("%s  %d,%d %dx%d", l.name, l.x, l.y, l.width, l.height)
    if #l.outOfBounds == 0 then
      log.ok("%s", bounds)
    elseif fail then
      log.fail("%s  outside %dx%d: %s", bounds, canvas.width, canvas.height,
        table.concat(l.outOfBounds, "; "))
    else
      log.warn("%s  outside %dx%d: %s", bounds, canvas.width, canvas.height,
        table.concat(l.outOfBounds, "; "))
    end
  end
  for _, w in ipairs(report.warnings) do
    log.warn("%s: %s", tostring(w.layer), w.message)
  end
end

-- ---------------------------------------------------------------------------
-- check
-- ---------------------------------------------------------------------------

local function check(ctx, config)
  local canvas = canvas_of(ctx)
  local layers = layers_of(config)
  local report = psd.report(layers, canvas)

  if args.bool(ctx, "json") then
    print(kwik.json_encode({
      config = config,
      canvas = report.canvas,
      layers = report.layers,
      findings = report.findings,
      warnings = report.warnings,
      outOfBounds = #report.findings,
      boundsOk = report.ok,
    }))
    return report.ok and 0 or 3
  end

  log.step("checking %s", config)
  log.note("canvas: %dx%d (%s)", canvas.width, canvas.height, canvas.source)
  report_bounds(report, canvas, true)
  if report.ok then
    log.ok("%d layer(s) fit %dx%d", #report.layers, canvas.width, canvas.height)
    return 0
  end
  log.note("%d out-of-bounds finding(s)", #report.findings)
  return 3
end

-- ---------------------------------------------------------------------------
-- new
-- ---------------------------------------------------------------------------

-- The script's layer directory. The 752-line writer saves every layer PNG into
-- `png/` beside the PSD (`build_psd`: `png_dir = dirname(out_psd)/png`), which is
-- not what the 188-line copy did (`os.path.splitext(out)[0]`). Reading the
-- behaviour out of the program that actually runs keeps `--layers-dir` honest.
local function script_layers_dir(out)
  return (out:match("^(.*)/[^/]*$") or ".") .. "/png"
end

local function new(ctx, config)
  local json = args.bool(ctx, "json")
  local dry_run = args.bool(ctx, "dry-run")

  local canvas = canvas_of(ctx)
  local layers = layers_of(config)
  local report = psd.report(layers, canvas)

  local out = args.value(ctx, "out", "scene.psd")
  local default_dir = script_layers_dir(out)
  -- `--layers-dir` is where the per-layer PNGs go; the writer always uses
  -- `png/` beside the PSD, so a differing --layers-dir is honoured by relocating
  -- that folder after the run (and removing the default so the tree has one
  -- place for layers, not two).
  local layers_dir = args.value(ctx, "layers-dir")

  local script = args.value(ctx, "script")
  local source = "bundled"
  if script then
    if not kwik.fs.is_file(script) then
      log.failure(3, "cannot read " .. script, "pass --script <create_layered_psd.py>")
    end
    source = "--script"
  end

  local document = {
    config = config,
    out = out,
    layersDir = layers_dir or default_dir,
    script = source,
    canvas = canvas,
    layers = #layers,
    findings = report.findings,
    warnings = report.warnings,
    outOfBounds = #report.findings,
    boundsOk = report.ok,
    dryRun = dry_run,
    ran = false,
  }

  -- the pre-run bounds report (also what `check` prints)
  report_bounds(report, canvas, false)

  if dry_run then
    log.step("planning psd new (dry run): nothing is written")
    log.note("script: %s (%s)", script or "the embedded " .. BUNDLED .. ".py", source)
    log.note("run: kwik script run %s %s %s", BUNDLED, config, out)
    log.note("layers: %s", document.layersDir)
    if json then
      print(kwik.json_encode(document))
    end
    return 0
  end

  log.step("writing %s from %d layer(s)", out, #layers)

  -- One execution path: lib.scripts verifies the set, materialises it, checks
  -- the venv has the packages, and runs with cwd=<project>. The project is the
  -- canvas we already resolved, so book.yaml and the art resolve the same way
  -- `kwik run` resolves them.
  scripts.run(BUNDLED, { config, out }, {
    project = args.value(ctx, "project", "."),
    script = script,
  })

  if layers_dir and layers_dir ~= default_dir and kwik.fs.is_dir(default_dir) then
    kwik.fs.copy_tree(default_dir, layers_dir)
    kwik.fs.rm_rf(default_dir)
  end

  document.ran = true
  if json then
    print(kwik.json_encode(document))
    return 0
  end
  log.ok("%s (%d layer(s))", out, #layers)
  log.note("layer PNGs: %s", document.layersDir)
  return 0
end

function M.run(ctx)
  -- `--json` is the machine-readable contract: nothing but the JSON document
  -- on stdout (ISSUES #4).
  if ctx.flags.json == true then
    log.set_quiet(true)
  end

  local first = ctx.positional[1]
  local verb, config = "new", first
  if first and VERBS[first] then
    verb = VERBS[first]
    config = ctx.positional[2]
  end
  if not config then
    log.failure(1, "kwik psd " .. verb .. " needs a config.yaml", USAGE)
  end

  if verb == "check" then
    return check(ctx, config)
  end
  return new(ctx, config)
end

return M
