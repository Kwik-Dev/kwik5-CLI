-- lib.action — command actions (SPEC.md §19.10).
--
-- The editor's action system builds an ActionCommand: a named, ordered list of
-- `{ command = "<class>.<verb>", params = { … } }`, whose vocabulary is
-- `M.commands` in `resources/template/commands/model.lua`. That is the catalog
-- the editor's action-command builder reads, and its verbs match `actionX.lua`
-- and the runtime `AC.*` helpers. The editor renders that model to
-- `commands/<page>/<name>.lua` (from the plugin's `actionX.lua` template) and
-- writes the paired `models/<page>/commands/<name>.json`.
--
-- This module is the CLI's half: read the verb catalog, validate an action list
-- against it, and render the module. `layer add`'s relationship to
-- `lib/classes.lua` is the same one `command add` has to this file.

local mustache = require("lib.mustache")
local template_tree = require("lib.template_tree")
local luaformat = require("lib.luaformat")

local M = {}

function M.base(root)
  return template_tree.resolve(root, "commands/pageX")
end

function M.template(root)
  return M.base(root) .. "/actionX.lua"
end

function M.model_path(root)
  return template_tree.resolve(root, "commands/model.lua")
end

-- catalog(root) -> { <class> = { <verb> = params } } | nil, reason
--
-- `commands/model.lua` is a plain Lua chunk (`M = {} … return M`), evaluated in
-- an empty environment so a file that reaches for `require`/`os` simply yields
-- nothing rather than running anything. gopher-lua reserves `goto` (Lua 5.2)
-- while the catalog uses it as a table key (`web.goto`), so it is renamed around
-- the load and renamed back afterwards.
function M.catalog(root)
  local path = M.model_path(root)
  local text = kwik.fs.read(path)
  if not text then
    return nil, "no command catalog: " .. path .. " (is the plugin installed? run: kwik update)"
  end
  local chunk, err = loadstring((text:gsub("goto(%s*)=", "_goto%1=")))
  if not chunk then
    return nil, "cannot load " .. path .. ": " .. tostring(err)
  end
  local env = setmetatable({}, {
    __index = function()
      return nil
    end,
  })
  setfenv(chunk, env)
  local ok, mod = pcall(chunk)
  if not ok or type(mod) ~= "table" or type(mod.commands) ~= "table" then
    return nil, path .. " did not return a command catalog"
  end
  -- put `goto` back where the template expects it
  local function restore(t)
    if type(t) ~= "table" then
      return
    end
    if t._goto ~= nil then
      t["goto"] = t._goto
      t._goto = nil
    end
    for _, v in pairs(t) do
      restore(v)
    end
  end
  restore(mod.commands)
  return mod.commands
end

local function sorted_keys(t)
  local out = {}
  for k in pairs(t or {}) do
    out[#out + 1] = k
  end
  table.sort(out)
  return table.concat(out, ", ")
end

-- split_action(action) -> class, verb | nil, reason
function M.split_action(action)
  if type(action) ~= "table" or type(action.command) ~= "string" then
    return nil, "an action needs a `command` string"
  end
  local class, verb = action.command:match("^([%w_]+)%.(.+)$")
  if not class or verb == "" then
    return nil, string.format("%q is not <class>.<verb>", action.command)
  end
  return class, verb
end

-- validate(catalog, actions) -> true | nil, reason
--
-- Every action must name a verb the plugin's catalog provides, e.g.
-- `animation.play`, `audio.play`, `page.gotoPage`.
function M.validate(catalog, actions)
  if type(actions) ~= "table" then
    return nil, "`actions` must be a list"
  end
  for i, action in ipairs(actions) do
    local class, verb = M.split_action(action)
    if not class then
      return nil, string.format("action %d: %s", i, verb)
    end
    local group = catalog[class]
    if not group then
      return nil, string.format("action %d: unknown command class %q (known: %s)",
        i, class, sorted_keys(catalog))
    end
    if group[verb] == nil then
      return nil, string.format("action %d: unknown %s command %q (known: %s)",
        i, class, verb, sorted_keys(group))
    end
  end
  return true
end

-- context(actions) -> the mustache context of the actionX template
local function context(actions)
  local out = {}
  for i, action in ipairs(actions) do
    local class, verb = M.split_action(action)
    local entry = {}
    if verb == "_end" or verb == "_else" then
      -- the template guards these with a boolean, not a params table
      entry[class] = { [verb] = true }
    else
      entry[class] = { [verb] = action.params or {} }
    end
    out[i] = entry
  end
  return out
end

-- render(root, name, actions) -> source | nil, reason
function M.render(root, name, actions)
  local template = kwik.fs.read(M.template(root))
  if not template then
    return nil, "cannot read the command template: " .. M.template(root)
      .. " (is the plugin installed? run: kwik update)"
  end
  local encoded = kwik.json_encode({ name = name, actions = actions })
  local ok, rendered = pcall(mustache.render, template, {
    actions = context(actions),
    encoded = encoded,
  })
  if not ok then
    return nil, "cannot render " .. M.template(root) .. ": " .. tostring(rendered)
  end
  return luaformat.format(rendered)
end

-- model_json(name, actions) -> the `<name>.json` the editor keeps beside the module
function M.model_json(name, actions)
  return kwik.json_encode({ name = name, actions = actions })
end

-- model_from_module(source) -> json | nil
--
-- Pulls `ActionCommand.model = [[ … ]]` out of an existing command module, for
-- the opt-in `--from` import path (SPEC.md §19.8.1's shape, for commands).
function M.model_from_module(source)
  if not source then
    return nil
  end
  local body = source:match("ActionCommand%.model%s*=%s*%[%[(.-)%]%]")
  if not body then
    return nil
  end
  return body:gsub("^%s+", ""):gsub("%s+$", "")
end

return M
