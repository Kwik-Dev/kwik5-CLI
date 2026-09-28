-- lib.args — argv parsing.
--
-- Deliberately generic and small: `--flag=value`, `--flag value`, bare `--bool`
-- and `--` to stop flag parsing. Positionals are collected in order, with the
-- subcommand name as positional[1] (cli.lua removes it before dispatch).

local M = {}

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
        flags[key] = value
      else
        local k = a:sub(3)
        local nxt = argv[i + 1]
        if nxt ~= nil and nxt:sub(1, 1) ~= "-" then
          flags[k] = nxt
          i = i + 1
        else
          flags[k] = true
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
  if v == nil or v == true then
    return default
  end
  return tostring(v)
end

return M
