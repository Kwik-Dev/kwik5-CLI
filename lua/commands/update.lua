-- commands/update — refresh an existing project's modules, skins and exporter.
--
-- The module step is `lib.install` (SPEC.md §27.2): resolve the release, verify
-- the asset's sha256, install the skins and record the tag, the digest and the
-- install time in the manifest (ISSUES #23). There is no script fallback
-- (`--installer script` was removed with the template's `update_kwik.sh`/`.bat`).
--
-- The installer is given this command's own manifest — it neither re-reads nor
-- writes the file — so the digest it records survives the manifest rewrite below
-- rather than being clobbered by a stale copy.
--
-- Flags (SPEC.md §7): `--tag` pins a release, `--force` reinstalls one the
-- manifest already records, `--no-skins` skips the machine-global Skins
-- directory, `--yes` answers the installer's approval prompt (step 0),
-- `--exporter`, `--dry-run` and `--json` are unchanged.
--
-- Exit codes are SPEC.md §13's: 1 usage, 4 network or checksum, 5 no usable
-- release asset, 8 an install step failed, 9 not a kwik project.

local args = require("lib.args")
local install = require("lib.install")
local log = require("lib.log")
local project = require("lib.project")
local release = require("lib.release")

local M = {}

function M.run(ctx)
  local root = ctx.positional[1] or "."
  local json = ctx.flags.json == true
  local dry_run = args.bool(ctx, "dry-run")

  -- `kwik update` always refreshes the modules; the native installer owns the
  -- `--no-skins`/`--force`/`--tag` flags (SPEC.md §27.2).
  install.reject_removed(ctx)
  local opts = {
    tag = args.value(ctx, "tag"),
    modules = true,
    skins = not args.bool(ctx, "no-skins"),
    force = args.bool(ctx, "force"),
    frozen = args.bool(ctx, "frozen"),
  }
  install.check(opts)

  local manifest = project.require_project(root)

  -- --json is the machine-readable contract: nothing but the JSON document on
  -- stdout (ISSUES #8).
  if json then
    log.set_quiet(true)
  end

  log.step("updating %s", root)

  local before = tostring(manifest.plugin and manifest.plugin.tag)
  local report = {
    project = root,
    dryRun = dry_run,
    before = before,
    after = before,
    updated = false,
    exporter = false,
  }

  if dry_run then
    -- A dry run resolves nothing, so it never needs the network: `kwik install
    -- --dry-run` is the preview that looks the release up and shows the digest
    -- it would install.
    if opts.tag then
      log.note("would install release %s", opts.tag)
    else
      log.note("would install the newest plugin release")
    end
    if not opts.skins then
      log.note("would leave the Simulator skins alone")
    end
    if args.bool(ctx, "exporter") then
      log.note("would re-download %s", release.EXPORTER_NAME)
    end
    if json then
      print(kwik.json_encode(report))
    end
    return 0
  end

  -- The module step. `manifest` is handed in, so the installer records the tag,
  -- the digest and the install time in the table written below.
  local installed = install.install(root, {
    tag = opts.tag,
    frozen = opts.frozen,
    modules = opts.modules,
    skins = opts.skins,
    force = opts.force,
    manifest = manifest,
    approve = function(plan)
      return install.ask(ctx, plan)
    end,
  })

  if installed.cancelled then
    -- The prompt was declined: nothing was installed, so nothing is rewritten
    -- either (the install already said so on stderr).
    if json then
      print(kwik.json_encode(report))
    end
    return 0
  end

  if args.bool(ctx, "exporter") then
    log.step("refreshing the Photoshop exporter")
    local result, err = kwik.http.download(release.EXPORTER_URL, root .. "/UXP/" .. release.EXPORTER_NAME)
    if result then
      manifest.exporter = manifest.exporter or {}
      manifest.exporter.file = "UXP/" .. release.EXPORTER_NAME
      report.exporter = true
      -- A project created before the ignore line existed must not start showing a
      -- 25 MiB untracked bundle after a refresh (ISSUES #16).
      project.ensure_gitignored(root, project.EXPORTER_IGNORE)
      log.ok("saved %s", manifest.exporter.file)
    else
      log.warn("could not download the exporter: %s", tostring(err))
    end
  end

  manifest.updatedAt = project.stamp()
  -- v2: the CLI is a channel too, so it is a pin rather than a bare string.
  manifest.cli = manifest.cli or {}
  manifest.cli.version = kwik.host_version()
  project.save(root, manifest)

  local after = tostring(manifest.plugin and manifest.plugin.tag)
  report.after = after
  report.updated = before ~= after
  if before == after then
    log.ok("modules are up to date (%s)", after)
  else
    log.ok("modules updated: %s -> %s", before, after)
  end

  if json then
    print(kwik.json_encode(report))
  end
  return 0
end

return M
