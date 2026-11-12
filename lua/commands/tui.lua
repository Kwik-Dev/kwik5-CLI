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


local function render_text(frame)
  if frame.title then io.write(frame.title .. "\n") end
  if frame.subtitle then io.write("  " .. frame.subtitle .. "\n") end
  for _, item in ipairs(frame.body or {}) do
    local text = type(item) == "table" and item.text or item
    local style = type(item) == "table" and item.style or nil
    local marker = "  "
    if style == "ok" then marker = "  ✓ " elseif style == "error" then marker = "  ✗ "
    elseif style == "warn" then marker = "  ! " elseif style == "muted" then marker = "    " end
    io.write(marker .. tostring(text) .. "\n")
  end
  if frame.footer then io.write("\n  " .. frame.footer .. "\n") end
end

-- line_mode(screens, opts) -> { frames, quit, state }
-- A line is typed text plus enter. A bare enter is just enter; `backspace`, `q`,
-- `s` and `j` typed alone are passed through as keys, so the screens that already
-- understand them work unchanged.
local function line_mode(screens, opts)
  local state = screens.init(opts)
  local frames = {}
  while true do
    local _, frame = screens.reduce(state, { type = "tick" })
    frames[#frames + 1] = frame
    render_text(frame)
    if frame.quit then break end

    io.write("> ")
    io.flush()
    local line = io.read("*l")
    if line == nil then break end
    line = line:gsub("\n$", "")

    local keys
    if line == "" then
      keys = { "enter" }
    elseif line == "backspace" or line == "q" or line == "s" or line == "j" or line == "y" or line == "c" then
      keys = { line }
    else
      keys = {}
      for char in line:gmatch(".") do keys[#keys + 1] = char end
      keys[#keys + 1] = "enter"
    end

    for _, key in ipairs(keys) do
      local next_state, next_frame = screens.reduce(state, { type = "key", key = key })
      state = next_state
      frames[#frames + 1] = next_frame
      if next_frame.quit then break end
    end
    if frames[#frames].quit then break end
  end
  return { frames = frames, quit = frames[#frames] and frames[#frames].quit or false, state = state }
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
  elseif kwik.tui and kwik.tui.run then
    -- The full-screen renderer is a host primitive (host/tui.go). It refuses on a
    -- non-TTY (a piped stdin, CI), so a nil result means "no terminal here" rather
    -- than a failure: degrade to the line loop instead of exiting.
    result = kwik.tui.run(screens, opts)
    if type(result) ~= "table" then result = line_mode(screens, opts) end
  else
    -- Line mode: print the frame, read a line, feed it to the same reducer one
    -- character at a time. Not a full-screen TUI, but it is the wizard, it works
    -- in any terminal, and it needs nothing from the host — which is why it can
    -- ship while the bubbletea renderer waits on a contested file.
    result = line_mode(screens, opts)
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
