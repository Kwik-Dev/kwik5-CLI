-- commands/setup — ask about the external tools kwik shells out to (SPEC.md §30).
--
-- `kwik doctor` reports, `kwik setup` asks (REX.3c). Setup probes the same four
-- tools doctor does, says what it found, and then asks about each one that is
-- missing or wrong — one question per tool, in the same order the site documents
-- them. Nothing runs until the answer is in.
--
-- What an answer may do is bounded twice:
--
--   * "install it now" exists only where the install needs no privileges — brew,
--     winget, and a venv under ~/.kwik/venv. A root-needing manager (apt, dnf,
--     pacman) gets no menu entry at all: the exact block is printed and the run
--     stops there (REX.3a).
--   * no tool here is needed to build, render or run a book, so "skip" is always
--     available and always enough. That asymmetry with a missing model weight is
--     deliberate (REX.3c).
--
-- Non-interactive: --tools=install|print|skip (ask is the default),
-- --print-install for the blocks alone, and KWIK_NO_DOWNLOADS=1 meaning skip.
--
-- Exit codes (SPEC.md §13): 0 done/nothing to do, 1 usage — or `--tools=install`
-- on a machine where every install needs root, which prints the block instead of
-- running it, exactly as `setup --docker` does (REX.3a) — and 8 when an install
-- step failed.

local args = require("lib.args")
local log = require("lib.log")
local shell = require("lib.shell")
local toolchain = require("lib.toolchain")

local M = {}

local USAGE = "usage: kwik setup [--tools=install|print|skip] [--print-install] [--json]"

local MODES = { ask = true, install = true, print = true, skip = true }

-- ---------------------------------------------------------------------------
-- what to do about a tool
-- ---------------------------------------------------------------------------

-- last_line(text) -> the last non-empty line, for a failed command's message
local function last_line(text)
  local last
  for line in tostring(text or ""):gmatch("[^\r\n]+") do
    if line:match("%S") then
      last = line
    end
  end
  return last
end

-- describe(entry) -> one line for a tool that is fine
local function describe(entry)
  if entry.id == "python3" then
    local where = entry.source == "venv" and "the kwik venv" or "PATH"
    return string.format("python3 %s at %s (%s)", tostring(entry.version or "?"),
      tostring(entry.path), where)
  end
  if entry.version then
    return string.format("%s %s at %s", entry.label, tostring(entry.version), tostring(entry.path))
  end
  return string.format("%s at %s", entry.label, tostring(entry.path))
end

-- plan_for(entry) -> the install plan the menu and the block are built from
local function plan_for(entry)
  return toolchain.install(entry.id, entry.platform, { python = entry.path, venv = entry.venv })
end

-- ---------------------------------------------------------------------------
-- the three answers
-- ---------------------------------------------------------------------------

-- install_now(entry, plan, result) -> true when the install succeeded
--
-- The steps are run one at a time so a failure names the step that failed. No
-- step here needs a password: that is why the plan is executable at all.
local function install_now(entry, plan, result)
  log.step("installing %s (%s)", entry.label, tostring(plan.command))
  for _, step in ipairs(plan.steps) do
    local code, _, err = shell.run(step)
    if code ~= 0 then
      result.action = "failed"
      result.command = step
      log.fail("%s failed (exit %s)", step, tostring(code))
      local why = last_line(err)
      if why then
        log.note("%s", why)
      end
      log.note("nothing else was run; `kwik doctor` will still show %s as missing", entry.label)
      return false
    end
  end
  result.action = "installed"
  result.command = plan.command
  log.ok("%s installed", entry.label)
  return true
end

-- print_block(entry, plan, result): the command is printed, never run — the same
-- discipline as REX.3a's Docker block, and what `--print-install` emits.
--
-- `--json` keeps stdout to the document alone, so the block travels in the
-- record instead of on the terminal.
local function print_block(entry, plan, result)
  local text = toolchain.block(entry, plan)
  if not log.is_quiet() then
    print(text)
    print("")
  end
  result.action = "printed"
  result.command = plan.command
  result.block = text
end

local function skip_tool(entry, result)
  result.action = "skipped"
  log.warn("%s", toolchain.headline(entry))
  log.note("%s", entry.skip)
end

-- ask(entry, plan, result) -> the answer, as an action name
--
-- The prompt goes to stderr so `--json` keeps stdout to the document alone
-- (ISSUES #4). No stdin answer at all means skip: a machine that cannot answer
-- is a machine that installs nothing.
local function ask(entry, plan, result)
  local text, default = toolchain.menu(entry, plan)
  io.stderr:write(text .. "\n\n")

  while true do
    io.stderr:write("> ")
    local answer = io.read("*l")
    if answer == nil then
      io.stderr:write("\nno answer; skipping %s\n", entry.label)
      skip_tool(entry, result)
      return "skipped"
    end
    answer = answer:gsub("^%s+", ""):gsub("%s+$", "")
    if answer == "" then
      answer = tostring(default)
    end

    if answer == "1" or answer == "i" or answer == "install" then
      if plan.kind == "exec" then
        return install_now(entry, plan, result) and "installed" or "failed"
      end
      -- print-only tools have no "1"; a stray answer falls through to print
      print_block(entry, plan, result)
      return "printed"
    elseif answer == "2" or answer == "p" or answer == "print" then
      if plan.kind == "exec" then
        print_block(entry, plan, result)
        return "printed"
      end
      skip_tool(entry, result)
      return "skipped"
    elseif answer == "3" or answer == "s" or answer == "skip" then
      skip_tool(entry, result)
      return "skipped"
    end

    io.stderr:write("  ? answer 1, 2 or 3 (enter = %d)\n", default)
  end
end

-- ---------------------------------------------------------------------------
-- the command
-- ---------------------------------------------------------------------------

-- choose_mode(ctx) -> the effective non-interactive mode
local function choose_mode(ctx)
  local value = args.value(ctx, "tools", nil)
  if value ~= nil then
    value = tostring(value):lower()
    if not MODES[value] then
      log.failure(1, "unknown --tools value: " .. tostring(value), USAGE)
    end
  end

  if args.bool(ctx, "print-install") then
    if value ~= nil and value ~= "print" then
      log.failure(1, "--print-install and --tools=" .. value .. " ask for different things", USAGE)
    end
    value = "print"
  end

  value = value or "ask"

  -- A locked-down machine installs nothing, whatever the flag said.
  if kwik.env("KWIK_NO_DOWNLOADS") == "1" and value ~= "print" then
    if value == "install" then
      log.warn("KWIK_NO_DOWNLOADS=1: --tools=install is treated as skip")
    end
    value = "skip"
  end

  return value
end

function M.run(ctx)
  local json = args.bool(ctx, "json")
  if json then
    log.set_quiet(true)
  end

  local mode = choose_mode(ctx)
  local platform = toolchain.platform({})
  local probes = toolchain.probe({ platform = platform })

  local pending, present = {}, {}
  log.step("toolchain")
  for _, entry in ipairs(probes) do
    if entry.status == "ok" then
      present[#present + 1] = entry.id
      log.ok("%s", describe(entry))
    else
      pending[#pending + 1] = entry
    end
  end

  local records = {}
  local counts = { installed = 0, printed = 0, skipped = 0, failed = 0, covered = 0 }
  local seen = {}

  local function record(entry, plan, action)
    local rec = {
      id = entry.id,
      status = entry.status,
      reason = entry.reason,
      action = action,
      command = plan and plan.command or nil,
      kind = plan and plan.kind or nil,
      path = entry.path,
      version = entry.version,
    }
    records[#records + 1] = rec
    return rec
  end

  if #pending == 0 then
    log.step("every optional tool is present; nothing to ask about")
  elseif mode == "print" then
    log.step("install blocks (nothing is run)")
    for _, entry in ipairs(pending) do
      local plan = plan_for(entry)
      local rec = record(entry, plan, nil)
      if plan.command and seen[plan.command] then
        rec.action = "covered"
      else
        if plan.command then
          seen[plan.command] = entry.label
        end
        print_block(entry, plan, rec)
      end
    end
    log.note("run these, then `kwik doctor` will see them")
  elseif mode == "skip" then
    for _, entry in ipairs(pending) do
      local plan = plan_for(entry)
      local rec = record(entry, plan, nil)
      skip_tool(entry, rec)
    end
  else
    for _, entry in ipairs(pending) do
      local plan = plan_for(entry)
      local rec = record(entry, plan, nil)

      -- ffprobe ships with ffmpeg and the Python packages come with the venv, so
      -- the same command is asked once, not twice.
      if plan.command and seen[plan.command] then
        rec.action = "covered"
        log.note("%s comes with %s: the same install covers it", entry.label, seen[plan.command])
      else
        if plan.command then
          seen[plan.command] = entry.label
        end

        if mode == "install" then
          if plan.kind == "exec" then
            if not install_now(entry, plan, rec) then
              break
            end
          else
            print_block(entry, plan, rec)
          end
        else
          local action = ask(entry, plan, rec)
          if action == "failed" then
            break
          end
        end
      end
    end
  end

  -- One tally, from the records, so a mode can never disagree with the document
  -- it prints about itself.
  for _, rec in ipairs(records) do
    if rec.action and counts[rec.action] then
      counts[rec.action] = counts[rec.action] + 1
    end
  end

  local exit_code = 0
  if counts.failed > 0 then
    exit_code = 8
  elseif mode == "install" and counts.printed > 0 then
    -- the answer was "install", and setup could not: the block is what it has
    exit_code = 1
  end

  if #pending > 0 and exit_code == 0 then
    log.note("no tool here is needed to build, render or run a book; `kwik doctor` shows what is there")
  end

  if json then
    print(kwik.json_encode({
      mode = mode,
      platform = platform,
      venv = toolchain.venv_dir(platform),
      -- `tools` is the questions that were asked; `present` is what needed none
      present = present,
      tools = records,
      installed = counts.installed,
      printed = counts.printed,
      skipped = counts.skipped,
      failed = counts.failed,
      covered = counts.covered,
      exit = exit_code,
    }))
  end

  return exit_code
end

return M
