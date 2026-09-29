-- lib.sim — locating the Solar2D / Corona Simulator.
--
-- Resolution order (SPEC.md §8): --solar2d flag, KWIK_SOLAR2D_PATH, the path
-- remembered in the manifest, then the platform default candidates.

local M = {}

M.MACOS_DEFAULT = "/Applications/Corona/Corona Simulator.app/Contents/MacOS/Corona Simulator"

-- resolve(opts) -> path | nil, source
-- opts.flag     — value of --solar2d
-- opts.manifest — manifest.solar2d.path
--
-- A remembered manifest path is only used while it still exists, so a moved or
-- uninstalled Simulator falls through to the platform default instead of failing
-- the launch.
function M.resolve(opts)
  opts = opts or {}

  if opts.flag and opts.flag ~= "" then
    return opts.flag, "--solar2d"
  end

  local env = kwik.env("KWIK_SOLAR2D_PATH")
  if env and env ~= "" then
    return env, "KWIK_SOLAR2D_PATH"
  end

  if opts.manifest and opts.manifest ~= "" and kwik.fs.is_file(opts.manifest) then
    return opts.manifest, "manifest"
  end

  local candidates = kwik.simulator_candidates()
  for _, c in ipairs(candidates) do
    if kwik.fs.is_file(c) then
      return c, "default"
    end
  end

  return nil, "not found"
end

-- candidates() -> table of platform default paths (for the doctor report).
function M.candidates()
  return kwik.simulator_candidates()
end

return M
