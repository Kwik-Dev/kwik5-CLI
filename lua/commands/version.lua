-- commands/version — print CLI, host and project versions.

local log = require("lib.log")
local project = require("lib.project")

local M = {}

function M.run(ctx)
  local version = kwik.host_version()
  local platform = kwik.platform()
  local root = ctx.positional[1] or "."
  local manifest = project.load(root)

  if ctx.flags.json == true then
    local payload = {
      cli = version,
      lua = _VERSION,
      os = platform.os,
      arch = platform.arch,
      project = manifest and manifest.project or nil,
      template = manifest and manifest.template and manifest.template.ref or nil,
      plugin = manifest and manifest.plugin and manifest.plugin.tag or nil,
    }
    print(kwik.json_encode(payload))
    return 0
  end

  print("kwik " .. version)
  log.note("lua: %s", _VERSION)
  log.note("host: %s/%s", platform.os, platform.arch)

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
