-- commands/command — list, add, set and remove a page's command actions.
--
-- The editor's action system (`kwik/editor/action/`) is ported here only at its
-- text boundary: a command is a name in the scene's `commands = { … }` list plus
-- a module at `commands/<page>/<name>.lua` and a JSON model at
-- `models/<page>/commands/<name>.json` (SPEC.md §19.10). The module's code is
-- rendered from the plugin's `actionX.lua` template, or copied verbatim from
-- `--from` (the opt-in import path, §19.8.1's shape for commands).
--
-- This file is argv, presentation and exit codes only. The operations live in
-- `lib/command_ops.lua`, which takes `(root, opts)` and returns the report
-- printed here (the same core the editor controller calls — docs/EDITOR.md §5),
-- so the `--json` document is the report itself and did not change when it moved.

local args = require("lib.args")
local log = require("lib.log")
local ops = require("lib.command_ops")
local project = require("lib.project")

local M = {}

local USAGE = ops.USAGE

-- named_pages(ctx, start) -> the positionals after the command name
--
-- `--pages` wins over these (lib.command_ops takes both), but
-- `command remove <name> page1 page2` reads the positionals as page names.
local function named_pages(ctx, start)
  local named = {}
  if start and start >= 1 then
    for i = start, #ctx.positional do
      named[#named + 1] = ctx.positional[i]
    end
  end
  return named
end

-- ---------------------------------------------------------------------------
-- list
-- ---------------------------------------------------------------------------

local function list_commands(ctx, root)
  local report = ops.list(root, {
    book = args.value(ctx, "book"),
    pages = args.list(ctx, "pages"),
  })

  if ctx.flags.json == true then
    print(kwik.json_encode(report))
    return 0
  end
  for _, p in ipairs(report.pages) do
    log.step("%s", p.page)
    if #p.commands == 0 then
      log.note("  (no commands)")
    end
    for _, c in ipairs(p.commands) do
      local marks = {}
      if not c.module then
        marks[#marks + 1] = "no module"
      end
      if not c.model then
        marks[#marks + 1] = "no model"
      end
      local suffix = #marks > 0 and ("  [" .. table.concat(marks, ", ") .. "]") or ""
      log.note("  %s%s", c.name, suffix)
    end
  end
  return 0
end

-- ---------------------------------------------------------------------------
-- add
-- ---------------------------------------------------------------------------

local function add_commands(ctx, root)
  local dry_run = args.bool(ctx, "dry-run")

  local report = ops.add(root, {
    book = args.value(ctx, "book"),
    command = ctx.positional[2],
    pages = args.list(ctx, "pages"),
    named = named_pages(ctx, 3),
    from = args.value(ctx, "from"),
    actions = args.value(ctx, "actions"),
    actions_file = args.value(ctx, "actions-file"),
    empty = args.bool(ctx, "empty"),
    force = args.bool(ctx, "force"),
    dry_run = dry_run,
    verb = ctx.positional[1],
  })

  if ctx.flags.json == true then
    print(kwik.json_encode(report))
    return 0
  end
  log.step("%s %s command %s on %d page(s) of %s",
    dry_run and "would add" or "added", report.kind, report.command, #report.pages, report.book)
  for _, p in ipairs(report.pages) do
    log.note("%s: %s", p.page, p.replaced and "replaced" or "added")
    log.note("  %s", p.file)
    log.note("  %s", p.model)
  end
  return 0
end

-- ---------------------------------------------------------------------------
-- set (edit)
-- ---------------------------------------------------------------------------

local function set_commands(ctx, root)
  local dry_run = args.bool(ctx, "dry-run")

  local report = ops.set(root, {
    book = args.value(ctx, "book"),
    command = ctx.positional[2],
    pages = args.list(ctx, "pages"),
    named = named_pages(ctx, 3),
    from = args.value(ctx, "from"),
    actions = args.value(ctx, "actions"),
    actions_file = args.value(ctx, "actions-file"),
    empty = args.bool(ctx, "empty"),
    dry_run = dry_run,
    verb = ctx.positional[1],
  })

  if ctx.flags.json == true then
    print(kwik.json_encode(report))
    return 0
  end
  log.step("%s command %s on %d page(s) of %s",
    dry_run and "would edit" or "edited", report.command, #report.pages, report.book)
  for _, p in ipairs(report.pages) do
    log.note("%s", p.page)
    log.note("  %s", p.file)
    log.note("  %s", p.model)
  end
  return 0
end

-- ---------------------------------------------------------------------------
-- remove
-- ---------------------------------------------------------------------------

local function remove_commands(ctx, root)
  local dry_run = args.bool(ctx, "dry-run")

  local report = ops.remove(root, {
    book = args.value(ctx, "book"),
    command = ctx.positional[2],
    pages = args.list(ctx, "pages"),
    named = named_pages(ctx, 3),
    dry_run = dry_run,
    verb = ctx.positional[1],
  })

  if ctx.flags.json == true then
    print(kwik.json_encode(report))
    return 0
  end
  log.step("%s command %s", dry_run and "would remove" or "removed", report.command)
  for _, p in ipairs(report.pages) do
    log.note("%s", p.page)
    for _, f in ipairs(p.files) do
      log.note("  %s", f)
    end
  end
  return 0
end

-- ---------------------------------------------------------------------------
-- diff
-- ---------------------------------------------------------------------------

local function diff_commands(ctx, root)
  local report = ops.diff(root, {
    book = args.value(ctx, "book"),
    command = ctx.positional[2],
    pages = args.list(ctx, "pages"),
    against = args.value(ctx, "against"),
  })

  if ctx.flags.json == true then
    print(kwik.json_encode(report))
    return 0
  end

  for _, p in ipairs(report.pages) do
    log.step("%s", p.page)
    for _, f in ipairs(p.files) do
      if f.status == "identical" then
        log.ok("%-40s identical", f.file)
      elseif f.status == "missing" then
        log.note("%-40s neither project has it", f.file)
      else
        log.warn("%-40s %s  (here %d bytes %s, against %d bytes %s)",
          f.file, f.status, f.here.bytes, tostring(f.here.sha),
          f.against.bytes, tostring(f.against.sha))
      end
    end
    for _, f in ipairs(p.files) do
      if f.diff then
        print("")
        print(f.diff)
      end
    end
  end
  if report.differing == 0 then
    log.ok("command %s matches %s", report.command, report.against)
  else
    log.note("%d file(s) differ from %s", report.differing, report.against)
  end
  return 0
end

-- ---------------------------------------------------------------------------

function M.run(ctx)
  local root = args.value(ctx, "project", ".")
  project.require_project(root)

  local sub = ctx.positional[1]

  if sub == nil or sub == "list" then
    return list_commands(ctx, root)
  end
  if sub == "add" or sub == "create" then
    return add_commands(ctx, root)
  end
  if sub == "set" or sub == "edit" or sub == "update" then
    return set_commands(ctx, root)
  end
  if sub == "remove" or sub == "delete" then
    return remove_commands(ctx, root)
  end
  if sub == "diff" then
    return diff_commands(ctx, root)
  end

  log.failure(1, "unknown command subcommand " .. tostring(sub), USAGE)
end

return M
