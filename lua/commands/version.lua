-- commands/version — print CLI, host and project versions.

local args = require("lib.args")
local feed = require("lib.feed")
local log = require("lib.log")
local project = require("lib.project")

local M = {}

function M.run(ctx)
  local version = kwik.host_version()
  local platform = kwik.platform()
  local root = ctx.positional[1] or "."
  local manifest = project.load(root)

  -- `--check` is the explicit "is there something newer" (§9.7.2): the feed is a
  -- notification layer, so this **never changes an exit code** — a stale or
  -- unreachable feed must not fail a build. `kwik update --check` is the command
  -- whose exit code answers questions.
  if args.bool(ctx, "check") then
    local updated, reason, source = feed.refresh({})
    local installed = {
      cli = (type(manifest and manifest.cli) == "table" and manifest.cli.version)
        or kwik.host_version(),
      template = manifest and manifest.template and (manifest.template.tag or manifest.template.commit),
      plugin = manifest and manifest.plugin and manifest.plugin.tag,
      exporter = manifest and manifest.exporter and manifest.exporter.tag,
    }
    local rows = feed.report(updated, installed)

    if ctx.flags.json == true then
      log.set_quiet(true)
      print(kwik.json_encode({
        source = source,
        reason = reason,
        checkedAt = (feed.cache() or {}).checkedAt,
        rows = rows,
      }))
      return 0
    end

    if not updated then
      log.warn("no update feed: %s", tostring(reason))
      log.note("set KWIK_NO_UPDATE_CHECK to silence this, or check again later")
      return 0
    end

    log.step("update feed (%s)", tostring(source or "cache"))
    for _, row in ipairs(rows) do
      if row.installed == nil then
        log.note("%-8s %s (not pinned here)", row.channel, row.feed or "—")
      elseif row.feed == nil then
        log.note("%-8s %s (the feed does not list it)", row.channel, tostring(row.installed))
      elseif row.newer then
        log.warn("%-8s %s → %s", row.channel, tostring(row.installed), row.feed)
      else
        log.ok("%-8s %s", row.channel, tostring(row.installed))
      end
    end
    if #rows > 0 then
      local newer = 0
      for _, row in ipairs(rows) do
        if row.newer then
          newer = newer + 1
        end
      end
      if newer > 0 then
        log.note("run: kwik update --check  (that is the command whose exit code answers this)")
      else
        log.ok("nothing newer in the feed")
      end
    end
    return 0
  end

  if ctx.flags.json == true then
    local payload = {
      cli = version,
      lua = _VERSION,
      os = platform.os,
      arch = platform.arch,
      wsl = platform.wsl or nil,
      project = manifest and manifest.project or nil,
      template = manifest and manifest.template and manifest.template.ref or nil,
      plugin = manifest and manifest.plugin and manifest.plugin.tag or nil,
    }
    print(kwik.json_encode(payload))
    return 0
  end

  print("kwik " .. version)
  log.note("lua: %s", _VERSION)
  if platform.wsl then
    -- Under WSL the host is not the whole story: the CLI is the Linux build and
    -- the Simulator it drives is a Windows program (SPEC §12).
    log.note("host: %s/%s (WSL — the Simulator is the Windows one)", platform.os, platform.arch)
  else
    log.note("host: %s/%s", platform.os, platform.arch)
  end

  if not manifest then
    log.note("outside a kwik project")
    return 0
  end

  log.note("project: %s", tostring(manifest.project))
  log.note(
    "template: %s@%s",
    tostring(manifest.template and manifest.template.ref),
    tostring(manifest.template and manifest.template.commit)
  )
  log.note("plugin: %s", tostring(manifest.plugin and manifest.plugin.tag))
  return 0
end

return M
