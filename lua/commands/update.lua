-- commands/update — refresh an existing project's modules, skins and exporter.

local args = require("lib.args")
local log = require("lib.log")
local project = require("lib.project")
local release = require("lib.release")
local shell = require("lib.shell")

local M = {}

function M.run(ctx)
  local root = ctx.positional[1] or "."
  local manifest = project.require_project(root)

  log.step("updating %s", root)

  if args.bool(ctx, "dry-run") then
    log.note("would run: %s", release.installer_command())
    if args.bool(ctx, "exporter") then
      log.note("would re-download %s", release.EXPORTER_NAME)
    end
    return 0
  end

  local before = tostring(manifest.plugin and manifest.plugin.tag)

  local code = shell.stream(release.installer_command(), { cwd = root })
  if code ~= 0 then
    local reason, advice = release.diagnose_install_failure(root)
    log.failure(
      8,
      "module installation failed (update_kwik exit code " .. code .. ")" .. (reason and (": " .. reason) or ""),
      advice or "check your network access"
    )
  end
  if not kwik.fs.is_file(root .. "/Solar2D/lua_modules/kwiksher/kwik.lua") then
    log.failure(
      8,
      "update_kwik finished but the plugin is still missing",
      "run it manually to see what happened: cd " .. root .. " && sh update_kwik.sh"
    )
  end

  if args.bool(ctx, "exporter") then
    log.step("refreshing the Photoshop exporter")
    local result, err = kwik.http.download(release.EXPORTER_URL, root .. "/UXP/" .. release.EXPORTER_NAME)
    if result then
      manifest.exporter = manifest.exporter or {}
      manifest.exporter.file = "UXP/" .. release.EXPORTER_NAME
      log.ok("saved %s", manifest.exporter.file)
    else
      log.warn("could not download the exporter: %s", tostring(err))
    end
  end

  local latest = release.latest()
  if latest and latest.tag then
    manifest.plugin = manifest.plugin or {}
    manifest.plugin.tag = latest.tag
  end
  manifest.updatedAt = project.stamp()
  manifest.cli = kwik.host_version()
  project.save(root, manifest)

  local after = tostring(manifest.plugin and manifest.plugin.tag)
  if before == after then
    log.ok("modules are up to date (%s)", after)
  else
    log.ok("modules updated: %s -> %s", before, after)
  end
  return 0
end

return M
