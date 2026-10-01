-- lib.release — the kwik5-project-template release channel.
--
-- The CLI reads release metadata itself so it can report precisely, even though
-- the actual module download is done by the template's update_kwik script
-- (SPEC.md D-E). Note the asset name history: releases up to 20260214-1509
-- published `plugin-kwik.tgz`, later ones publish `kwik5-plugin.tgz`.

local shell = require("lib.shell")

local M = {}

M.REPO = "kwiksher/kwik5-project-template"
M.API_LATEST = "https://api.github.com/repos/" .. M.REPO .. "/releases/latest"
M.EXPORTER_NAME = "com.kwiksher.kwik5.exporter_PS.ccx"
M.EXPORTER_URL = "https://github.com/" .. M.REPO .. "/releases/latest/download/" .. M.EXPORTER_NAME

M.TEMPLATE_URL = "https://github.com/" .. M.REPO .. ".git"
M.TEMPLATE_REF = "develop"

-- latest() -> { tag, has_plugin } | nil, err
function M.latest()
  local code, body = shell.run("curl -fsSL --max-time 15 " .. shell.quote(M.API_LATEST))
  if code ~= 0 then
    return nil, "cannot reach the GitHub API for " .. M.REPO
  end

  local tag = body:match('"tag_name"%s*:%s*"([^"]+)"')
  local has_plugin = body:find("kwik5%-plugin%.tgz") ~= nil

  return { tag = tag, has_plugin = has_plugin }
end

-- installer_command() -> the shell command that installs the modules.
-- The CLI deliberately does not reimplement this (SPEC.md D-E); it only
-- chooses the right script for the platform and verifies the result.
function M.installer_command()
  if kwik.platform().os == "windows" then
    return "update_kwik.bat"
  end
  if shell.available("bash") then
    return "bash update_kwik.sh"
  end
  return "sh update_kwik.sh"
end

-- diagnose_install_failure(root) -> explanation, advice, code | nil
--
-- The scripts report an empty download URL as "check your internet
-- connection", which sends people down the wrong path. This inspects the
-- project's own script and the release metadata to name the real cause, and
-- returns the exit code the cause deserves (SPEC.md §13):
--
--   4  the GitHub API could not be reached (network failure)
--   5  the release has no usable plugin asset
--   8  everything else — the installer itself failed
--
-- A nil explanation means there is nothing to add; the caller falls back to 8.
function M.diagnose_install_failure(root)
  local script_wants = nil
  for _, name in ipairs({ "update_kwik.sh", "update_kwik.bat" }) do
    local data = kwik.fs.read(root .. "/" .. name)
    if data then
      if data:find("kwik5%-plugin%.tgz") then
        script_wants = "kwik5-plugin.tgz"
      elseif data:find("plugin%-kwik%.tgz") then
        script_wants = "plugin-kwik.tgz"
      end
      if script_wants then
        break
      end
    end
  end

  local latest, err = M.latest()
  if not latest then
    return err, "check your network access; the installer downloads the plugin from GitHub", 4
  end

  local published = latest.has_plugin and "kwik5-plugin.tgz" or nil

  if script_wants == "plugin-kwik.tgz" and published == "kwik5-plugin.tgz" then
    return string.format(
      "the template's update_kwik script looks for 'plugin-kwik.tgz' but release %s publishes '%s'",
      tostring(latest.tag), published
    ), "this is the known asset-name mismatch (SPEC.md B1); update_kwik.sh and update_kwik.bat must be fixed in kwik5-project-template", 8
  end

  if not latest.has_plugin then
    return string.format("release %s has no kwik5-plugin.tgz asset", tostring(latest.tag)),
      "this is SPEC.md B2: the release was published without the plugin tarball", 5
  end

  return nil
end

return M
