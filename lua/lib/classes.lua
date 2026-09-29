-- lib.classes — generating a class file from the plugin's own defaults.
--
-- A layer class (button, linear, particles, …) is behaviour, and the plugin
-- ships both halves of it:
--
--   components/pageX/<group>/defaults/<class>.lua   the starting properties
--   components/pageX/<group>/layer_<template>.lua   the class template
--
-- so `kwik layer add --class linear` can write `<layer>_linear.lua` from scratch,
-- the same way the layer body comes from `shape/new_rectangle.lua` (§19.8.1). The
-- template is Mustache and is rendered with the class's defaults plus the layer
-- name; nothing is read from the exporter.
--
-- Discovery is uniform: the `defaults/` directory names the group, then the first
-- of `<group>/layer_<class>.lua`, `<group>/<class>.lua`, `<group>/layer_<group>.lua`,
-- `<group>/<group>.lua` that exists. That covers `interaction/layer_button.lua`,
-- `replacement/layer_particles.lua`, the shared `animation/layer_animation.lua` for
-- blink/bounce/…, and `timer/timer.lua`.

local mustache = require("lib.mustache")

local M = {}

M.GROUPS = {
  "animation", "interaction", "replacement", "group",
  "physics", "timer", "variable", "audio",
}

function M.base(root)
  return root .. "/Solar2D/lua_modules/kwiksher/resources/template/components/pageX"
end

local function defaults_path(root, class)
  for _, group in ipairs(M.GROUPS) do
    local path = M.base(root) .. "/" .. group .. "/defaults/" .. class .. ".lua"
    if kwik.fs.is_file(path) then
      return path, group
    end
  end
  return nil
end

function M.exists(root, class)
  return defaults_path(root, class) ~= nil
end

-- known(root) -> the class names the installed plugin provides
function M.known(root)
  local out = {}
  for _, group in ipairs(M.GROUPS) do
    local dir = M.base(root) .. "/" .. group .. "/defaults"
    for _, f in ipairs(kwik.fs.list(dir) or {}) do
      local name = f:match("^([%w_]+)%.lua$")
      if name then
        out[#out + 1] = name
      end
    end
  end
  table.sort(out)
  return out
end

-- locate(root, class) -> { template, defaults, group } | nil, reason
function M.locate(root, class)
  local defaults, group = defaults_path(root, class)
  if not defaults then
    return nil, "unknown class " .. class
  end

  local dir = M.base(root) .. "/" .. group
  for _, candidate in ipairs({
    dir .. "/layer_" .. class .. ".lua",
    dir .. "/" .. class .. ".lua",
    dir .. "/layer_" .. group .. ".lua",
    dir .. "/" .. group .. ".lua",
  }) do
    if kwik.fs.is_file(candidate) then
      return { template = candidate, defaults = defaults, group = group }
    end
  end
  return nil, "no class template for " .. class .. " in " .. group .. "/"
end

-- load_defaults(path) -> table
--
-- The defaults files are plain Lua table literals (`NIL` is an undefined global,
-- i.e. nil). They are evaluated in an empty environment, so a file that reaches
-- for `require`/`os` simply yields nothing rather than running anything.
-- normalize(v, depth) -> v
--
-- The defaults mix two shapes: `color = { r = 1, … }` and the exporter's
-- positional `color = { 1, 0, 0, 0.2 }`. The class templates read the named
-- form, so a 4-element numeric table becomes `{ r, g, b, a }`.
local function normalize(value, depth)
  if type(value) ~= "table" or depth > 8 then
    return value
  end
  if #value == 4 and type(value[1]) == "number" and value.r == nil then
    return { r = value[1], g = value[2], b = value[3], a = value[4] }
  end
  local out = {}
  for k, v in pairs(value) do
    out[k] = normalize(v, depth + 1)
  end
  return out
end

local function load_defaults(path)
  local chunk = loadfile(path)
  if not chunk then
    return {}
  end
  local env = setmetatable({}, {
    __index = function()
      return nil
    end,
  })
  setfenv(chunk, env)
  local ok, mod = pcall(chunk)
  if ok and type(mod) == "table" then
    return normalize(mod, 0)
  end
  return {}
end

-- The class templates read `{{x}}`, `{{alpha}}`, … in *unquoted* Lua positions, so
-- a nil has to become the literal `nil` rather than the empty string Mustache
-- would give. The quoted keys (type, target, referencePoint) are left alone.
local UNQUOTED = {
  from = { "x", "y", "alpha", "xScale", "yScale", "rotation" },
  to = { "x", "y", "alpha", "xScale", "yScale", "rotation" },
  properties = {
    "autoPlay", "delay", "duration", "loop", "reverse", "resetAtEnd",
    "xSwipe", "ySwipe", "useLang",
  },
  layerOptions = { "deltaX", "deltaY" },
  breadcrumbs = { "enable", "dispose", "interval", "time", "width", "height" },
}

local function fill_nils(context)
  for key, keys in pairs(UNQUOTED) do
    local table_value = context[key]
    if type(table_value) == "table" then
      for _, k in ipairs(keys) do
        if table_value[k] == nil then
          table_value[k] = "nil"
        end
      end
    end
  end
end

-- a safety net for anything the table above missed: `= ,` / `= }` / a bare
-- assignment before a newline cannot be valid Lua, so the value was nil
local function repair(rendered)
  rendered = rendered:gsub("=%s*,", "= nil,")
  rendered = rendered:gsub("=%s*}", "= nil}")
  rendered = rendered:gsub("=([ \t]*)\n", "=nil\n")
  return rendered
end

-- render(root, class, layer_name) -> source | nil, reason
function M.render(root, class, layer_name)
  local found, reason = M.locate(root, class)
  if not found then
    return nil, reason
  end

  local template = kwik.fs.read(found.template)
  if not template then
    return nil, "cannot read " .. found.template
  end

  local context = {}
  for k, v in pairs(load_defaults(found.defaults)) do
    context[k] = v
  end
  context.class = class

  -- `{{layer}}` is quoted in some templates (`"{{layer}}"`) and bare in others
  -- (`target = {{layer}},`), so pass whichever that template asks for
  local bare = template:find("{{layer}}", 1, true) ~= nil
  local quoted_only = template:find('"{{layer}}"', 1, true) ~= nil
  context.layer = (bare and not quoted_only) and ('"' .. layer_name .. '"') or layer_name

  if context.actionName == nil then
    context.actionName = ""
  end

  -- the class animates or reacts to this layer
  local properties = context.properties or {}
  properties.target = layer_name
  context.properties = properties

  fill_nils(context)

  local ok, rendered = pcall(mustache.render, template, context)
  if not ok then
    return nil, "cannot render " .. found.template .. ": " .. tostring(rendered)
  end
  return repair(rendered)
end

return M
