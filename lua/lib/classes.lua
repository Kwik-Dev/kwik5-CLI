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
local template_tree = require("lib.template_tree")
local luaformat = require("lib.luaformat")

local M = {}

M.GROUPS = {
  "animation", "interaction", "replacement", "group",
  "physics", "timer", "variable", "audio",
}

function M.base(root)
  return template_tree.resolve(root, "components/pageX")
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

-- group(root, class) -> the group whose `defaults/` ships the class | nil
--
-- `locate` also needs a class template; `kwik help classes` lists every class
-- the plugin ships, so it asks for the group on its own.
function M.group(root, class)
  local _, group = defaults_path(root, class)
  return group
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
-- form, so a positional numeric table becomes `{ r, g, b[, a] }` — four values
-- are the exporter's RGBA, three its alpha-less RGB (`sync`'s `fontColor =
-- { 0,0,1 }`, which the template otherwise renders as `{ , , , }`).
local function normalize(value, depth)
  if type(value) ~= "table" or depth > 8 then
    return value
  end
  if value.r == nil and type(value[1]) == "number" then
    if #value == 4 then
      return { r = value[1], g = value[2], b = value[3], a = value[4] }
    end
    if #value == 3 then
      return { r = value[1], g = value[2], b = value[3] }
    end
  end
  local out = {}
  for k, v in pairs(value) do
    out[k] = normalize(v, depth + 1)
  end
  return out
end

local function dirname(path)
  return path:match("^(.*)/[^/]*$") or "."
end

-- `defaults/filters.json` is the editor's own table of effect parameters, kept
-- next to the class defaults. `getFilterParams(name)` in the editor reads it.
local function filter_params(defaults_path, name)
  local text = kwik.fs.read(dirname(defaults_path) .. "/filters.json")
  if not text then
    return nil
  end
  local ok, data = pcall(kwik.json_decode, text)
  if not ok or type(data) ~= "table" then
    return nil
  end
  for _, entry in ipairs(data) do
    if entry.name == name then
      return entry.params or {}
    end
  end
  return nil
end

-- The defaults are evaluated with no globals. `defaults/filter.lua` still calls
-- `require("editor.animation.filterProps").getFilterParams(name)` at load time
-- (and again when it computes `M.filter.params`), so answer it from the plugin's
-- own `filters.json` — the same data the editor reads — instead of letting the
-- chunk fail and silently yielding `{}`.
local function load_defaults(path)
  local chunk = loadfile(path)
  if not chunk then
    return {}
  end
  local env = setmetatable({
    require = function(name)
      if name == "editor.animation.filterProps" then
        return { getFilterParams = function(n) return filter_params(path, n) or {} end }
      end
      return {}
    end,
  }, {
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

-- flatten({a={b=1}, c={2,3}}) -> { a_b=1, c_1=2, c_2=3 }
local function flatten(value, prefix, out)
  out = out or {}
  for k, v in pairs(value) do
    local key = prefix and (prefix .. "_" .. tostring(k)) or tostring(k)
    if type(v) == "table" then
      flatten(v, key, out)
    else
      out[key] = v
    end
  end
  return out
end

-- The filter/composite/generator templates define one `{{#<effect>}}` body per
-- effect and read that effect's parameters as a flat `from`/`to` context
-- (`{{levels_gamma}}`, `{{blur_vertical_sigma}}`, …) — the shape the exporter
-- builds from the PSD. Rebuild it from the plugin's `filters.json` so a class
-- generated from scratch has a `filterTable` entry instead of an empty one.
local EFFECT_GROUPS = { "filter", "composite", "generator" }

-- effect_of(context) -> group, effect: the filter/composite/generator table the
-- defaults enable, if any.
local function effect_of(context)
  for _, group in ipairs(EFFECT_GROUPS) do
    local effect_table = context[group]
    if type(effect_table) == "table" and effect_table.effect then
      return group, effect_table.effect
    end
  end
end

local function flatten_effect(context, path)
  local group, effect = effect_of(context)
  if not group then
    return
  end
  local params = filter_params(path, group .. "." .. effect)
  if params then
    context.from = flatten(params)
    context.to = flatten(params)
  end
end

local function apply_effect(context, defaults_path)
  local _, effect = effect_of(context)
  if not effect then
    return
  end
  context[effect] = true
  flatten_effect(context, defaults_path)
end

-- a safety net for anything the table above missed: `= ,` / `= }` / a bare
-- assignment before a newline cannot be valid Lua, so the value was nil
local function repair(rendered)
  rendered = rendered:gsub("=%s*,", "= nil,")
  rendered = rendered:gsub("=%s*}", "= nil}")
  rendered = rendered:gsub("=([ \t]*)\n", "=nil\n")
  return rendered
end

-- A class file must hand the runtime a module it can call `create`/`didShow`/…
-- on, which is what `require("components.kwik.layer_<x>").set(M)` provides. The
-- module belongs to the class, so a template that requires a *different* layer
-- component is wrong: the plugin's `replacement/layer_video_png.lua` ends with
-- `require("components.kwik.layer_video")`, loading the plain-video runtime
-- instead of the sequence one (ISSUES #27). Rewrite it when the class's own
-- component ships. A template with no component call at all gets appended one
-- the same way, except where the plugin has no such component (the shared
-- `animation/layer_animation.lua` used by every blink/pulse/… class).
local function bind_component(rendered, root, class)
  local component = root .. "/Solar2D/lua_modules/kwiksher/kwik/components/kwik/layer_"
    .. class .. ".lua"
  local ships = kwik.fs.is_file(component)

  local current = rendered:match('require%("components%.kwik%.(layer_[%w_]+)"%)')
  if current then
    if not ships or current == "layer_" .. class then
      return rendered
    end
    return (rendered:gsub('require%("components%.kwik%.' .. current .. '"%)',
      'require("components.kwik.layer_' .. class .. '")'))
  end

  if not ships then
    return rendered
  end
  local replaced, count = rendered:gsub(
    "return%s+[%w_]+%s*$",
    'return require("components.kwik.layer_' .. class .. '").set(M)\n')
  if count == 0 then
    return rendered
  end
  return replaced
end

-- render(root, class, layer_name[, opts]) -> source | nil, reason
--
-- `opts.path_filename` fills `path.filename` for the `path` class, whose runtime
-- reads that file at `create` time. `opts.layer_mod` is the layer module the
-- class should read its `layerProps` from; it is pinned into the file when the
-- class name carries an underscore (ISSUES #29).
function M.render(root, class, layer_name, opts)
  local found, reason = M.locate(root, class)
  if not found then
    return nil, reason
  end

  local template = kwik.fs.read(found.template)
  if not template then
    return nil, "cannot read " .. found.template
  end

  -- the plugin's filter template ships `layer == "{{layer}}"` (a typo); the
  -- exporter's working files use an assignment. Repair it before rendering so
  -- the class names its layer and `{{layer}}` is only ever used bare. The spin
  -- template misspells `{{minAgnle}}`, which leaves `minAngle = nil` and makes
  -- the runtime compare a number with nil.
  template = template:gsub("(layer%s*)==%s*\"{{layer}}\"", "%1= {{layer}}")
  template = template:gsub("{{minAgnle}}", "{{minAngle}}")

  local context = {}
  for k, v in pairs(load_defaults(found.defaults)) do
    context[k] = v
  end
  context.class = class

  -- `name` is the layer's: the class templates render `name="{{name}}"` and the
  -- defaults only carry a placeholder (`shake0`).
  context.name = layer_name

  -- `{{layer}}` is quoted in some templates (`"{{layer}}"`) and bare in others
  -- (`target = {{layer}},`), so pass whichever that template asks for
  local bare = template:find("{{layer}}", 1, true) ~= nil
  local quoted_only = template:find('"{{layer}}"', 1, true) ~= nil
  context.layer = (bare and not quoted_only) and ('"' .. layer_name .. '"') or layer_name

  if context.actionName == nil then
    context.actionName = ""
  end

  -- `--action onTap=actWitch` binds the class's M.actions table. The plugin's
  -- defaults leave `onTap = ""`, so without this a generated button dispatches a
  -- nameless scene event; the reference's exporter writes the action name from
  -- the editor.
  if opts and opts.actions then
    context.actions = context.actions or {}
    for key, value in pairs(opts.actions) do
      context.actions[key] = value
    end
  end

  -- `--asset` fills the class's file reference: `properties.url`,
  -- `properties.filename`, `properties.sheetInfo`, `audioProps.filename`,
  -- `textProps.sentenceDir` … (SPEC.md §23.4, §23.6). The override merges into
  -- the defaults' table, so every other key the template renders survives.
  if opts and opts.tables then
    for name, values in pairs(opts.tables) do
      context[name] = context[name] or {}
      for key, value in pairs(values) do
        context[name][key] = value
      end
    end
  end

  -- `--type` and similar top-level template fields (the page `audio` component
  -- renders `type = "{{type}}"`, which is unrelated to the short/long/sync
  -- subclass — SPEC.md §23.4).
  if opts and opts.fields then
    for key, value in pairs(opts.fields) do
      context[key] = value
    end
  end

  -- the class animates or reacts to this layer
  local properties = context.properties or {}
  properties.target = layer_name
  context.properties = properties

  -- a filter/composite/generator class also needs its effect body enabled
  apply_effect(context, found.defaults)

  if opts and opts.path_filename and type(context.path) == "table" then
    context.path.filename = opts.path_filename
  end

  fill_nils(context)

  local ok, rendered = pcall(mustache.render, template, context)
  if not ok then
    return nil, "cannot render " .. found.template .. ": " .. tostring(rendered)
  end

  -- `newModule` derives `M.layerMod` by stripping one trailing `_word`, so a
  -- class whose own name carries an underscore resolves to the wrong layer
  -- module: `rect_0_video_png` -> `…layers.rect_0_video` (ISSUES #29). Pin the
  -- real one when the caller knows it; a class without an underscore derives the
  -- right module and is left alone, matching the exporter's own files.
  if opts and opts.layer_mod and class:find("_", 1, true)
    and rendered:find("M.layerMod", 1, true) then
    rendered = rendered:gsub("\n", "\nM.layerMod = \"" .. opts.layer_mod .. "\"\n", 1)
  end

  return luaformat.format(bind_component(repair(rendered), root, class))
end

-- printable(value[, depth]) -> value
--
-- The defaults modules also carry implementation: the filter class's
-- `filterTable` is a table of `set`/`get` functions. A function has no JSON form
-- and prints as an address, so drop it — `help class` describes the syntax, and
-- its `--json` payload has to stay deterministic.
local function printable(value, depth)
  if type(value) ~= "table" or depth > 8 then
    return value
  end
  local out = {}
  for k, v in pairs(value) do
    if type(v) ~= "function" then
      out[k] = printable(v, depth + 1)
    end
  end
  return out
end

-- defaults(root, class) -> table | nil, reason
--
-- The starting table of a class, read exactly the way `render` reads it: the
-- class's `defaults/<class>.lua`, normalized, with the effect group's
-- `filters.json` parameters flattened into `from`/`to` (SPEC.md §24.4 — what
-- `help class` prints is what `layer add --class` generates).
function M.defaults(root, class)
  local found, reason = M.locate(root, class)
  if not found then
    return nil, reason
  end
  local out = load_defaults(found.defaults)
  flatten_effect(out, found.defaults)
  return printable(out, 0)
end

-- actions(root, class[, overrides]) -> { key = value, … } | nil, reason
--
-- The class's effective `M.actions`, exactly what `render` writes into the
-- generated file: the class's `defaults/<class>.lua` table with the
-- `--action key=value` overrides merged. The plugin's button defaults carry
-- `onTap = ""`, so the effective value is what the class will relay at runtime.
function M.actions(root, class, overrides)
  local found, reason = M.locate(root, class)
  if not found then
    return nil, reason
  end
  local out = {}
  for key, value in pairs(load_defaults(found.defaults).actions or {}) do
    out[key] = value
  end
  for key, value in pairs(overrides or {}) do
    out[key] = value
  end
  return out
end

-- parse_actions(source) -> { key = value, … } | nil
--
-- The `actions = { … }` table of a rendered class file. The templates lay it out
-- either one `key = "value"` per line (interaction) or inline (animation), so both
-- shapes are read; the brace match keeps a following table out.
--
-- Known limitation: this is a brace match plus a `key = "value"` heuristic, not a
-- Lua parser. It ignores single-quoted values and can misread a quoted assignment
-- that sits inside a comment. The templates are deterministic, so that is enough for
-- the check that consumes it — but it is not authoritative, and a hand-edited class
-- file can read differently from what Lua would load.
function M.parse_actions(source)
  if not source then
    return nil
  end
  local _, open = source:find("actions%s*=%s*{")
  if not open then
    return nil
  end
  local depth, close, i = 0, nil, open
  while i <= #source do
    local c = source:sub(i, i)
    if c == "{" then
      depth = depth + 1
    elseif c == "}" then
      depth = depth - 1
      if depth == 0 then
        close = i
        break
      end
    end
    i = i + 1
  end
  if not close then
    return nil
  end
  local out = {}
  for key, value in source:sub(open + 1, close - 1):gmatch("([%w_]+)%s*=%s*\"([^\"]*)\"") do
    out[key] = value
  end
  return out
end

return M
