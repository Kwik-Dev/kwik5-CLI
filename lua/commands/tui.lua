-- commands/tui — the step-by-step wizard (docs/TUI-PLAN.md §4).
--
-- The command is a shell around `lib.tui`: it parses flags, hands the reducer to
-- the host, and prints what came back. All of the decision-making is in the
-- reducer, which is why the same screens can be driven by a terminal or by a
-- scripted key list.
--
--   kwik tui                                  interactive
--   kwik tui --headless --keys j,enter --json  frames as JSON (specs, CI)
--   kwik tui --screen signin                  start at a step

local args = require("lib.args")
local log = require("lib.log")

local M = {}

local USAGE = [[
usage: kwik tui [--headless] [--keys k1,k2] [--screen name] [--json]
                [--width N] [--height N]
]]

local function split_keys(ctx)
  local out = {}
  for _, chunk in ipairs(args.list(ctx, "keys")) do
    for key in tostring(chunk):gmatch("[^,]+") do
      local trimmed = key:gsub("^%s+", ""):gsub("%s+$", "")
      if trimmed ~= "" then out[#out + 1] = trimmed end
    end
  end
  return out
end

function M.run(ctx)
  local screens = require("lib.tui")
  -- --json is the machine contract: the steps below run real commands whose own
  -- output would otherwise land on stdout ahead of the document.
  if args.bool(ctx, "json") then log.set_quiet(true) end
  local opts = {
    headless = args.bool(ctx, "headless"),
    keys = split_keys(ctx),
    screen = args.value(ctx, "screen"),
    width = tonumber(args.value(ctx, "width")),
    height = tonumber(args.value(ctx, "height")),
  }

  if not opts.headless and #opts.keys > 0 then
    io.stderr:write("kwik: --keys only makes sense with --headless\n")
    io.stderr:write(USAGE)
    return 1
  end

  local result
  if opts.headless then
    -- The headless loop lives here, in Lua, not in the host: it is the contract
    -- the specs assert, and a loop that never touches a terminal does not need a
    -- renderer at all. `kwik.tui.run` is only the interactive path.
    local state = screens.init(opts)
    local frames = {}
    for _, key in ipairs(opts.keys) do
      local next_state, frame = screens.reduce(state, { type = "key", key = key })
      state = next_state
      frames[#frames + 1] = frame
      if frame.quit then break end
    end
    result = { frames = frames, quit = #frames > 0 and frames[#frames].quit == true, state = state }
  else
    -- The interactive renderer is a host primitive (host/tui.go). A build without
    -- it still has the whole reducer, which is what the specs and CI drive.
    if not (kwik.tui and kwik.tui.run) then
      io.stderr:write("kwik: this build has no interactive TUI; use --headless --keys ...\n")
      io.stderr:write(USAGE)
      return 1
    end
    result = kwik.tui.run(screens, opts)
  end

  if args.bool(ctx, "json") then
    local frames = {}
    for _, frame in ipairs(result.frames or {}) do
      -- The whole frame, not a chosen subset: a host or a spec may care about
      -- any field, and a missing one is a silent contract change.
      frames[#frames + 1] = frame
    end
    print(kwik.json_encode({ frames = frames, quit = result.quit }))
    return 0
  end

  -- Text mode: print each frame the reducer produced, which for an interactive
  -- run is the last one only.
  for _, frame in ipairs(result.frames or {}) do
    if frame.title then log.step("%s", frame.title) end
    if frame.subtitle then log.note("%s", frame.subtitle) end
    for _, item in ipairs(frame.body or {}) do
      local text = type(item) == "table" and item.text or item
      log.note("%s", tostring(text))
    end
    if frame.footer then log.note("%s", tostring(frame.footer)) end
  end
  return 0
end

return M
