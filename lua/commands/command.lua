-- commands/command — list, add and remove a page's command actions.
--
-- The editor's action system (`kwik/editor/action/`) is ported here only at its
-- text boundary: a command is a name in the scene's `commands = { … }` list plus
-- a module at `commands/<page>/<name>.lua` and a JSON model at
-- `models/<page>/commands/<name>.json` (SPEC.md §19.10). The module's code is
-- rendered from the plugin's `actionX.lua` template, or copied verbatim from
-- `--from` (the opt-in import path, §19.8.1's shape for commands).

local action = require("lib.action")
local args = require("lib.args")
local diff = require("lib.diff")
local log = require("lib.log")
local project = require("lib.project")
local scaffold = require("lib.scaffold")
local scene = require("lib.scene")

local M = {}

local USAGE = "usage: kwik command [list] | kwik command add <name> | kwik command set <name> | kwik command remove <name> | kwik command diff <name> --against <project>"

-- ---------------------------------------------------------------------------
-- paths and resolution
-- ---------------------------------------------------------------------------

local function require_book(root, flag)
  local book, source = scaffold.resolve_book(root, { flag = flag })
  if not book then
    log.failure(3, "cannot tell which book to use: " .. source, "pass --book <book>")
  end
  return book
end

local function scene_path(root, book, page)
  return scaffold.book_dir(root, book) .. "/" .. page .. ".lua"
end

local function module_path(root, book, page, name)
  return scaffold.command_module_path(root, book, page, name)
end

local function model_path(root, book, page, name)
  return scaffold.command_model_path(root, book, page, name)
end

-- pages for add/remove: --pages (or positionals after the name); never default.
local function resolve_pages(ctx, root, book, start)
  local named = {}
  for i = start, #ctx.positional do
    named[#named + 1] = ctx.positional[i]
  end
  local pages = scaffold.collect_pages(args.list(ctx, "pages"), named)
  if #pages == 0 then
    log.failure(1, "which pages? `kwik command " .. tostring(ctx.positional[1]) .. "` needs --pages",
      "for example: --pages " .. ((scaffold.index_names(root, book) or {})[1] or "page1"))
  end
  return pages
end

local function read_scene(root, book, page)
  local path = scene_path(root, book, page)
  local src = kwik.fs.read(path)
  if not src then
    return nil, path .. " does not exist"
  end
  return src, path
end

-- ---------------------------------------------------------------------------
-- the action list a `command add` writes
-- ---------------------------------------------------------------------------

local function decode_actions(text)
  local obj, err = kwik.json_decode(text)
  if type(obj) ~= "table" then
    return nil, "not JSON: " .. tostring(err)
  end
  -- accept either a bare action list or the editor's { name, actions } object
  if obj.actions ~= nil then
    return obj.actions
  end
  return obj
end

-- read_actions(ctx) -> actions, imported_source | raises
--
-- Exactly one of `--actions`, `--actions-file`, `--from` or `--empty` is needed.
local function read_actions(ctx, root)
  local from = args.value(ctx, "from")
  local json = args.value(ctx, "actions")
  local json_file = args.value(ctx, "actions-file")

  local chosen = 0
  if from then
    chosen = chosen + 1
  end
  if json then
    chosen = chosen + 1
  end
  if json_file then
    chosen = chosen + 1
  end
  if args.bool(ctx, "empty") then
    chosen = chosen + 1
  end
  if chosen == 0 then
    log.failure(1, "nothing to add",
      "pass --actions <json>, --actions-file <path>, --from <module.lua>, or --empty")
  end
  if chosen > 1 then
    log.failure(1, "--actions, --actions-file, --from and --empty are mutually exclusive", USAGE)
  end

  if args.bool(ctx, "empty") then
    return {}, nil
  end
  if from then
    local path, label = scaffold.resolve_layer(root, from)
    if not path then
      log.failure(3, label, "pass a path relative to the project or Solar2D/")
    end
    local source = kwik.fs.read(path)
    if not source then
      log.failure(3, "cannot read " .. path)
    end
    -- `set` re-renders from this module's action list; `add` copies the source
    local model = action.model_from_module(source)
    local actions = {}
    if model then
      local decoded = kwik.json_decode(model)
      if decoded and decoded.actions then
        actions = decoded.actions
      end
    end
    return actions, { path = path, label = label, source = source, model = model }
  end

  local text = json
  if json_file then
    text = kwik.fs.read(json_file)
    if not text then
      log.failure(3, "cannot read " .. json_file)
    end
  end
  local actions, why = decode_actions(text)
  if not actions then
    log.failure(3, "cannot read the action list: " .. why,
      'expected a JSON list like [{"command":"animation.play","params":{"target":"star"}}]')
  end
  return actions, nil
end

-- ---------------------------------------------------------------------------
-- add
-- ---------------------------------------------------------------------------

local function add_commands(ctx, root)
  local name = ctx.positional[2]
  if name == nil or name == "" then
    log.failure(1, "kwik command add needs a command name", USAGE)
  end
  if not scaffold.valid_name(name) then
    log.failure(1, "invalid command name " .. tostring(name),
      "a command name cannot contain a path separator")
  end

  local book = require_book(root, args.value(ctx, "book"))
  local pages = resolve_pages(ctx, root, book, 3)
  local actions, imported = read_actions(ctx, root)

  -- the rendered path validates against the plugin's verb catalog; the import
  -- path brings its own code, so there is nothing to validate
  local source, kind
  if imported then
    source = imported.source
    kind = "imported"
  else
    -- the catalog is only needed to validate; an empty list has nothing to check
    if #actions > 0 then
      local catalog, why = action.catalog(root)
      if not catalog then
        log.failure(3, why, "run: kwik update")
      end
      local ok, reason = action.validate(catalog, actions)
      if not ok then
        log.failure(3, reason, "known commands are listed in resources/template/commands/model.lua")
      end
    end
    local rendered, why = action.render(root, name, actions)
    if not rendered then
      log.failure(3, why, "run: kwik update")
    end
    source = rendered
    kind = "rendered"
  end

  local model = imported and action.model_from_module(source) or action.model_json(name, actions)
  if not model then
    model = action.model_json(name, actions)
  end
  -- resolve every page before writing anything (all-or-nothing)
  local plan = {}
  for _, page in ipairs(pages) do
    local src, path = read_scene(root, book, page)
    if not src then
      log.failure(3, path, "create it with: kwik page add " .. book .. " " .. page)
    end
    local exists = scene.has_command(src, name)
    local file = module_path(root, book, page, name)
    if (exists or kwik.fs.is_file(file)) and not args.bool(ctx, "force") then
      log.failure(3, path .. " already has a command " .. name, "pass --force to replace its files")
    end
    local updated, reason = scene.insert_command(src, name)
    if not updated then
      log.failure(3, path .. ": " .. tostring(reason), "the scene is not one the CLI can read")
    end
    plan[#plan + 1] = { page = page, scene = path, src = updated, file = file, replaced = exists }
  end

  local report = { book = book, command = name, kind = kind, pages = {} }
  for _, p in ipairs(plan) do
    if not args.bool(ctx, "dry-run") then
      kwik.fs.write(p.file, source)
      kwik.fs.write(model_path(root, book, p.page, name), model .. "\n")
      kwik.fs.write(p.scene, p.src)
    end
    report.pages[#report.pages + 1] = {
      page = p.page,
      file = p.file,
      model = model_path(root, book, p.page, name),
      replaced = p.replaced,
    }
  end

  if ctx.flags.json == true then
    print(kwik.json_encode(report))
    return 0
  end
  log.step("%s %s command %s on %d page(s) of %s",
    args.bool(ctx, "dry-run") and "would add" or "added", kind, name, #pages, book)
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

-- set_commands edits a command's action list: the module is re-rendered and the
-- paired model JSON rewritten. The scene entry is untouched (the name is
-- already there), and an imported command's hand-written `:execute` is replaced
-- by the render — the editor's own edit path.
local function set_commands(ctx, root)
  local name = ctx.positional[2]
  if name == nil or name == "" then
    log.failure(1, "kwik command set needs a command name", USAGE)
  end

  local book = require_book(root, args.value(ctx, "book"))
  local pages = resolve_pages(ctx, root, book, 3)
  local actions = read_actions(ctx, root)

  if #actions > 0 then
    local catalog, why = action.catalog(root)
    if not catalog then
      log.failure(3, why, "run: kwik update")
    end
    local ok, reason = action.validate(catalog, actions)
    if not ok then
      log.failure(3, reason, "known commands are listed in resources/template/commands/model.lua")
    end
  end
  local rendered, why = action.render(root, name, actions)
  if not rendered then
    log.failure(3, why, "run: kwik update")
  end
  local model = action.model_json(name, actions)

  local plan = {}
  for _, page in ipairs(pages) do
    local src, path = read_scene(root, book, page)
    if not src then
      log.failure(3, path, "create it with: kwik page add " .. book .. " " .. page)
    end
    if not scene.has_command(src, name) then
      log.failure(3, path .. " has no command " .. name,
        "add it first: kwik command add " .. name)
    end
    local file = module_path(root, book, page, name)
    if not kwik.fs.is_file(file) then
      log.failure(3, "no module: " .. file, "add it first: kwik command add " .. name)
    end
    plan[#plan + 1] = { page = page, file = file }
  end

  local report = { book = book, command = name, dry_run = args.bool(ctx, "dry-run"), pages = {} }
  for _, p in ipairs(plan) do
    if not args.bool(ctx, "dry-run") then
      kwik.fs.write(p.file, rendered)
      kwik.fs.write(model_path(root, book, p.page, name), model .. "\n")
    end
    report.pages[#report.pages + 1] = {
      page = p.page,
      file = p.file,
      model = model_path(root, book, p.page, name),
    }
  end

  if ctx.flags.json == true then
    print(kwik.json_encode(report))
    return 0
  end
  log.step("%s command %s on %d page(s) of %s",
    args.bool(ctx, "dry-run") and "would edit" or "edited", name, #pages, book)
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
  local name = ctx.positional[2]
  if name == nil or name == "" then
    log.failure(1, "kwik command remove needs a command name", USAGE)
  end

  local book = require_book(root, args.value(ctx, "book"))
  local pages = resolve_pages(ctx, root, book, 3)
  local dry_run = args.bool(ctx, "dry-run")

  local plan = {}
  for _, page in ipairs(pages) do
    local src, path = read_scene(root, book, page)
    if not src then
      log.failure(3, path, "nothing was deleted")
    end
    if not scene.has_command(src, name) then
      log.failure(3, path .. " has no command " .. name, "nothing was deleted")
    end
    local updated, reason = scene.remove_command(src, name)
    if not updated then
      log.failure(3, path .. ": " .. tostring(reason), "nothing was deleted")
    end
    plan[#plan + 1] = { page = page, scene = path, src = updated }
  end

  local report = { book = book, command = name, dry_run = dry_run, pages = {} }
  for _, p in ipairs(plan) do
    local files = { module_path(root, book, p.page, name), model_path(root, book, p.page, name) }
    if not dry_run then
      kwik.fs.write(p.scene, p.src)
      for _, f in ipairs(files) do
        if kwik.fs.exists(f) then
          kwik.fs.rm_rf(f)
        end
      end
    end
    report.pages[#report.pages + 1] = { page = p.page, scene = p.scene, files = files }
  end

  if ctx.flags.json == true then
    print(kwik.json_encode(report))
    return 0
  end
  log.step("%s command %s", dry_run and "would remove" or "removed", name)
  for _, p in ipairs(report.pages) do
    log.note("%s", p.page)
    for _, f in ipairs(p.files) do
      log.note("  %s", f)
    end
  end
  return 0
end

-- ---------------------------------------------------------------------------
-- list
-- ---------------------------------------------------------------------------

local function list_commands(ctx, root)
  local book = require_book(root, args.value(ctx, "book"))
  local pages = scaffold.collect_pages(args.list(ctx, "pages"), {})
  if #pages == 0 then
    pages = scaffold.index_names(root, book) or {}
  end

  local out = { book = book, pages = {} }
  for _, page in ipairs(pages) do
    local src, path = read_scene(root, book, page)
    if not src then
      log.failure(3, path, "create it with: kwik page add " .. book .. " " .. page)
    end
    local names, reason = scene.parse_commands(src)
    if not names then
      log.failure(3, scene_path(root, book, page) .. ": " .. reason,
        "the scene is not one the CLI can read; edit it by hand")
    end
    local list = {}
    for _, name in ipairs(names) do
      list[#list + 1] = {
        name = name,
        module = kwik.fs.is_file(module_path(root, book, page, name)),
        model = kwik.fs.is_file(model_path(root, book, page, name)),
      }
    end
    out.pages[#out.pages + 1] = { page = page, commands = list }
  end

  if ctx.flags.json == true then
    print(kwik.json_encode(out))
    return 0
  end
  for _, p in ipairs(out.pages) do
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
-- diff
-- ---------------------------------------------------------------------------

-- DJB2, the same digest `layer get`/`diff` print, so a command file has a
-- revision string without a crypto dependency (and without Lua 5.3 operators).
local function digest(text)
  local hash = 5381
  for i = 1, #text do
    hash = (hash * 33 + text:byte(i)) % 4294967296
  end
  return string.format("%08x", hash)
end

-- command_files(root, book, page, name) -> { {kind, file, path, exists, bytes,
--   sha, src} }
--
-- The two files a command owns (SPEC.md §19.10): its module and its
-- `ActionCommand.model`. `file` is the project-relative label the report prints.
local function command_files(root, book, page, name)
  local files = {}
  local function add(kind, path, label)
    local src = kwik.fs.read(path)
    files[#files + 1] = {
      kind = kind,
      file = label,
      path = path,
      exists = src ~= nil,
      bytes = src and #src or 0,
      sha = src and digest(src) or nil,
      src = src,
    }
  end
  add("module", module_path(root, book, page, name),
    "commands/" .. page .. "/" .. name .. ".lua")
  add("model", model_path(root, book, page, name),
    "models/" .. page .. "/commands/" .. name .. ".json")
  return files
end

-- diff_commands(ctx, root) — `kwik command diff <name> --against <project>`
--
-- The unified line diff `layer diff` prints, for a command's module and model.
-- It reads both projects' files directly, so a command only one side has is
-- still reported; the exit code is 0 either way (ROADMAP 4.2).
local function diff_commands(ctx, root)
  local name = ctx.positional[2]
  if name == nil or name == "" then
    log.failure(1, "kwik command diff needs a command name", USAGE)
  end
  local against = args.value(ctx, "against")
  if not against then
    log.failure(1, "kwik command diff needs --against <project>",
      "for example: kwik command diff onTap --book interaction --against <reference>")
  end

  local book = require_book(root, args.value(ctx, "book"))
  local pages = scaffold.collect_pages(args.list(ctx, "pages"), {})
  if #pages == 0 then
    pages = scaffold.index_names(root, book) or {}
  end

  local report = { book = book, command = name, against = against, pages = {} }
  local differing = 0
  for _, page in ipairs(pages) do
    local here = command_files(root, book, page, name)
    local there = command_files(against, book, page, name)
    local files = {}
    for i, a in ipairs(here) do
      local b = there[i]
      local status
      if a.exists and b.exists then
        status = a.src == b.src and "identical" or "different"
      elseif a.exists then
        status = "only here"
      elseif b.exists then
        status = "only against"
      else
        status = "missing"
      end
      local entry = {
        kind = a.kind,
        file = a.file,
        status = status,
        here = { path = a.path, bytes = a.bytes, sha = a.sha },
        against = { path = b.path, bytes = b.bytes, sha = b.sha },
      }
      if status == "different" or status == "only here" or status == "only against" then
        differing = differing + 1
      end
      if status == "different" then
        entry.diff, entry.added, entry.removed =
          diff.unified(a.src, b.src, a.path, b.path, 3)
      elseif status == "only here" then
        entry.diff = diff.unified(a.src, "", a.path, b.path, 3)
      elseif status == "only against" then
        entry.diff = diff.unified("", b.src, a.path, b.path, 3)
      end
      files[#files + 1] = entry
    end
    report.pages[#report.pages + 1] = { page = page, files = files }
  end
  report.differing = differing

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
  if differing == 0 then
    log.ok("command %s matches %s", name, against)
  else
    log.note("%d file(s) differ from %s", differing, against)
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
