-- lib.template_tree — where the plugin's template tree is, and how to read a file out of it.
--
-- `resources/template/` is the tree the CLI reads at authoring time (`kwik page|layer|command|book
-- …`): the layer/class/action templates and `commands/model.lua`, the verb catalog.
--
-- A **device build hides that tree** as `resources/.template/`, because Solar2D's packager compiles
-- every file whose name ends in `.lua` (`CompileScriptsInDirectory`) and `excludeFiles` never
-- reaches the compiler — it becomes `rsync --exclude` flags in the copy step, which runs after the
-- compile. A dot name is the only thing the walk skips, so the project renames the tree for the
-- build (`Scripts/device_build.sh prepare` in kwik-dev-journey) and puts it back with `restore`.
--
-- A CLI that only knows `template/` therefore stops working in the window between a device build
-- and the next restore — which is exactly when someone runs an authoring command. So both names are
-- tried, visible first: no tree exists under both, and the order only decides which path a
-- "missing" message names.
--
-- This is deliberately *not* a template rename: the files keep their `*.lua` names and the plugin
-- keeps shipping them that way (kwik5-plugin#40 proposes `*.lua.tmpl` and is not adopted).

local M = {}

M.PLUGIN = "/Solar2D/lua_modules/kwiksher"

--- The plugin's two template roots, relative to a project root: visible, then hidden.
function M.roots(root)
  local base = root .. M.PLUGIN .. "/resources/"
  return base .. "template", base .. ".template"
end

--- The two paths a file may live at, for a path relative to the template root.
function M.candidates(root, rel)
  local visible, hidden = M.roots(root)
  return { visible .. "/" .. rel, hidden .. "/" .. rel }
end

--- An existing path for `rel` — a file or a directory — else the visible path, so that a caller's
-- error message still names what was looked for.
function M.resolve(root, rel)
  local candidates = M.candidates(root, rel)
  for index = 1, #candidates do
    if kwik.fs.exists(candidates[index]) then return candidates[index] end
  end
  return candidates[1]
end

return M
