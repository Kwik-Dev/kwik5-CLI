-- lib.args — argv parsing.
--
-- Deliberately generic and small: `--flag=value`, `--flag value`, bare `--bool`
-- and `--` to stop flag parsing. Positionals are collected in order, with the
-- subcommand name as positional[1] (cli.lua removes it before dispatch).

local M = {}

-- add_flag records a value for key. A flag that appears more than once keeps
-- every value as a list (in order), which is what `--pages a --pages b` means;
-- a single occurrence stays a plain string so existing callers are unchanged.
local function add_flag(flags, key, value)
  local existing = flags[key]
  if existing == nil then
    flags[key] = value
  elseif type(existing) == "table" then
    existing[#existing + 1] = value
  else
    flags[key] = { existing, value }
  end
end

function M.parse(argv)
  local flags, positional = {}, {}
  local only_positional = false

  local i = 1
  while i <= #argv do
    local a = argv[i]

    if only_positional then
      positional[#positional + 1] = a
    elseif a == "--" then
      only_positional = true
    elseif a:sub(1, 2) == "--" then
      local key, value = a:match("^%-%-([%w%-_]+)=(.*)$")
      if key then
        add_flag(flags, key, value)
      else
        local k = a:sub(3)
        local nxt = argv[i + 1]
        if nxt ~= nil and nxt:sub(1, 1) ~= "-" then
          add_flag(flags, k, nxt)
          i = i + 1
        else
          add_flag(flags, k, true)
        end
      end
    elseif a:sub(1, 1) == "-" and #a > 1 then
      flags[a:sub(2)] = true
    else
      positional[#positional + 1] = a
    end

    i = i + 1
  end

  return { flags = flags, positional = positional }
end

function M.bool(ctx, name)
  return ctx.flags[name] == true
end

function M.value(ctx, name, default)
  local v = ctx.flags[name]
  if v == nil or type(v) == "table" or v == true then
    return default
  end
  return tostring(v)
end

-- list(ctx, name) -> values, in the order they appeared. A flag given once
-- yields a one-element list, so callers never special-case the shape. Boolean
-- flags and absent flags yield an empty list.
function M.list(ctx, name)
  local v = ctx.flags[name]
  if v == nil or v == true then
    return {}
  end
  if type(v) == "table" then
    local out = {}
    for _, item in ipairs(v) do
      if item ~= true then
        out[#out + 1] = item
      end
    end
    return out
  end
  return { v }
end

return M
