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

-- The short digest form the `--check` table prints; the full one goes to the
-- manifest.
local function short(digest)
  return tostring(digest):sub(1, 12)
end

local M = {}

function M.run(ctx)
  local root = ctx.positional[1] or "."
  local json = ctx.flags.json == true
  local dry_run = args.bool(ctx, "dry-run")

  -- `kwik update` always refreshes the modules; the native installer owns the
  -- `--no-skins`/`--force`/`--tag` flags (SPEC.md §27.2).
  install.reject_removed(ctx)
  local check = args.bool(ctx, "check")
  local only = args.value(ctx, "only")
  local opts = {
    tag = args.value(ctx, "tag"),
    modules = true,
    skins = not args.bool(ctx, "no-skins"),
    force = args.bool(ctx, "force"),
    frozen = args.bool(ctx, "frozen"),
  }
  install.check(opts)
  if only and not release.channel(only) then
    log.failure(1, string.format("unknown --only channel %q", only),
      "channels: " .. table.concat(release.CHANNEL_ORDER, ", "))
  end

  local manifest = project.require_project(root)

  -- `--check` is steps 1-3 of §9.6.4 and writes nothing: resolve every channel,
  -- compare with the pins, print the table, and let the exit code say whether
  -- anything would change (0 keep, 1 update, 4 a channel could not be read).
  if check then
    local rows, worst, counts = release.plan(manifest, { only = only })

    if json then
      log.set_quiet(true)
      print(kwik.json_encode({ check = true, rows = rows, exit = worst, counts = counts }))
      return worst
    end

    log.step("checking %d channel(s)", #rows)
    print(string.format("  %-10s %-22s %-22s %s", "channel", "installed", "available", "action"))
    for _, row in ipairs(rows) do
      local installed = row.installed and tostring(row.installed) or "—"
      if #installed > 20 then
        installed = installed:sub(1, 20) .. "…"
      end
      local available = row.available and tostring(row.available) or (row.reason or "—")
      if #available > 20 then
        available = available:sub(1, 20) .. "…"
      end
      local action = row.action
      if row.action == "update" and row.digest then
        action = action .. " (digest " .. short(row.digest) .. ")"
      end
      print(string.format("  %-10s %-22s %-22s %s", row.channel, installed, available, action))
    end
    if worst == 0 and (counts.unknown or 0) > 0 then
      log.ok("the channels that published something match the pins (%d unpublished)", counts.unknown)
    elseif worst == 0 then
      log.ok("everything matches the pins")
    elseif worst == 1 then
      log.warn("%d channel(s) would change", counts.changed)
    elseif worst == 4 then
      log.fail("a channel could not be read, so this is not an answer")
      log.note("retry, or check the network: the rate limit is per IP address")
    end
    return worst
  end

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
    if args.bool(ctx, "exporter") or only == "exporter" then
      log.note("would re-download %s", release.EXPORTER_NAME)
    end
    if json then
      print(kwik.json_encode(report))
    end
    return 0
  end

  -- `--only` narrows the run to one channel. The template and the CLI are pins,
  -- not installs, so asking for them here is a fact worth stating rather than a
  -- silent no-op.
  if only == "template" or only == "cli" then
    log.ok("%s is pinned in %s and is not installed by update", only, project.FILE)
    if json then
      print(kwik.json_encode(report))
    end
    return 0
  end

  -- The module step. `manifest` is handed in, so the installer records the tag,
  -- the digest and the install time in the table written below.
  local installed = only ~= "exporter" and install.install(root, {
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

  if installed == false then
    installed = nil
  end
  if installed and installed.cancelled then
    -- The prompt was declined: nothing was installed, so nothing is rewritten
    -- either (the install already said so on stderr).
    if json then
      print(kwik.json_encode(report))
    end
    return 0
  end

  if args.bool(ctx, "exporter") then
    log.step("refreshing the Photoshop exporter")
    local result, err = release.download_exporter(root .. "/UXP/" .. release.EXPORTER_NAME)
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
