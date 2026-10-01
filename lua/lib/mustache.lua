-- lib.mustache — the subset of Mustache the plugin's layer templates use.
--
-- The layer templates in the plugin (`resources/template/components/pageX/shape/`)
-- are Mustache: `{{name}}`, sections `{{#fill}}…{{/fill}}` and the occasional
-- `{{^x}}`. They have to be rendered to create a layer (SPEC.md §19.9), and a
-- full Mustache engine is not needed — variables plus sections are.
--
-- Differences from spec Mustache, deliberately:
--   * a section whose value is a table with array part iterates it, otherwise
--     renders once with the table as the context (this is what `{{#fill}}` with
--     a colour table needs);
--   * a *variable* whose value is a table renders its array part comma-joined
--     (`frames = { {{frames}} }` with `frames = {1, 2}` becomes
--     `frames = { 1, 2 }`) instead of Lua's `table: 0x…`, which would be both
--     invalid and non-deterministic;
--   * `nil` renders as the empty string, but `false` renders as `"false"` —
--     these templates generate Lua source, where `false` is a value;
--   * an *empty string* is a falsy section value (`{{#x}}…{{/x}}` skips it, and
--     `{{^x}}…{{/x}}` renders it). The plugin's defaults leave optional names as
--     `""` — `joint`'s `bodyA`/`body` — and their guards have to skip those; no
--     shipped template relies on `""` being truthy;
--   * no partials, no lambdas, no `{{.}}` (add them when a template needs them).

local M = {}

-- section_end(template, from, name) -> body, position_after | nil
--
-- `from` is the byte after the opening tag. Nested sections with the same name
-- are counted, so `{{#a}}{{#a}}x{{/a}}{{/a}}` closes correctly.
local function section_end(template, from, name)
  local open_tag = "{{#" .. name
  local close_tag = "{{/" .. name
  local depth = 1
  local pos = from

  while true do
    local o = template:find(open_tag, pos, true)
    local c = template:find(close_tag, pos, true)
    if not c then
      return nil
    end
    if o and o < c then
      depth = depth + 1
      pos = o + #open_tag
    else
      depth = depth - 1
      if depth == 0 then
        -- tags may carry padding (`{{/fill }}`), so consume through `}}`
        local endtag = template:find("}}", c + 2, true)
        if not endtag then
          return nil
        end
        return template:sub(from, c - 1), endtag + 2
      end
      pos = c + #close_tag
    end
  end
end

local function trim(s)
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function is_empty_list(v)
  return type(v) == "table" and #v == 0 and next(v) == nil
end

-- A section value is falsy when it is missing, `false`, an empty string, or an
-- empty table. The empty string is the CLI's own addition to the Mustache spec:
-- the plugin's optional names (`joint`'s `bodyA`/`body`) default to `""`, and a
-- `{{#bodyA}}` guard around `local {{bodyA}} = …` must skip them or the rendered
-- `local  = UI.sceneGroup[""]` is not valid Lua. No shipped template uses a
-- `{{#x}}` section over a value that is legitimately the empty string.
local function is_falsy(v)
  return v == nil or v == false or v == "" or is_empty_list(v)
end

-- A section iterates only a list of *tables* (that is what `{{#layers}}` needs).
-- A list of scalars is a single context instead: these templates read named keys
-- (`{{#color}}` with `color = {1, 0, 0, 0.2}`), and this subset has no `{{.}}`.
local function is_list_of_tables(v)
  return type(v) == "table" and #v > 0 and type(v[1]) == "table"
end

-- variable_value(value) -> string
--
-- A variable tag renders a table as the comma-joined list of its array part.
-- The plugin's `sprite` template needs this: `frames = { {{frames}} }` with the
-- default's `frames = {1, 2}` has to produce `frames = { 1, 2 }`. A table with
-- no array part renders as the empty string, so its Lua address never leaks.
local function variable_value(value)
  if type(value) ~= "table" then
    return tostring(value)
  end
  local parts = {}
  for _, item in ipairs(value) do
    parts[#parts + 1] = tostring(item)
  end
  return table.concat(parts, ", ")
end

-- render(template, context[, parents]) -> string
--
-- `parents` is the enclosing context chain. Mustache looks a name up in the
-- current context and then in each parent, which is what the plugin's templates
-- rely on: `layer_shake.lua` reads `{{layer}}` *inside* `{{#properties}}`, so it
-- has to fall back to the layer name the renderer passed at the top level.
function M.render(template, context, parents)
  parents = parents or {}
  local out = {}
  local i = 1
  local n = #template

  local function lookup(name)
    local value = context[name]
    if value ~= nil then
      return value
    end
    for j = 1, #parents do
      value = parents[j][name]
      if value ~= nil then
        return value
      end
    end
    return nil
  end

  local function child_parents()
    local chain = { context }
    for j = 1, #parents do
      chain[#chain + 1] = parents[j]
    end
    return chain
  end

  while i <= n do
    local open = template:find("{{", i, true)
    if not open then
      out[#out + 1] = template:sub(i)
      break
    end
    out[#out + 1] = template:sub(i, open - 1)

    local close = template:find("}}", open + 2, true)
    if not close then
      out[#out + 1] = template:sub(open)
      break
    end

    local tag = trim(template:sub(open + 2, close - 1))
    local sigil = tag:sub(1, 1)

    if sigil == "#" or sigil == "^" then
      local name = trim(tag:sub(2))
      local body, after = section_end(template, close + 2, name)
      if not body then
        error("mustache: {{#" .. name .. "}} is never closed", 0)
      end

      local value = lookup(name)
      if sigil == "#" then
        if type(value) == "table" then
          local chain = child_parents()
          if is_list_of_tables(value) then
            for _, item in ipairs(value) do
              out[#out + 1] = M.render(body, item, chain)
            end
          elseif not is_empty_list(value) then
            out[#out + 1] = M.render(body, value, chain)
          end
          -- an empty table is a falsy section: nothing
        elseif is_falsy(value) then
          -- falsy: nothing
        else
          out[#out + 1] = M.render(body, context, parents)
        end
      else
        if is_falsy(value) then
          out[#out + 1] = M.render(body, context, parents)
        end
      end
      i = after
    elseif sigil == "/" then
      error("mustache: unexpected {{" .. tag .. "}}", 0)
    else
      local value = lookup(tag)
      if value ~= nil then
        out[#out + 1] = variable_value(value)
      end
      i = close + 2
    end
  end

  return table.concat(out)
end

return M
