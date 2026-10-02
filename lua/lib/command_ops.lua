-- lib.command_ops — the data-returning core of `kwik command` (SPEC.md §19.10).
--
-- `commands/command.lua` owns argv, presentation and exit codes; this module
-- owns the operations. Every entry point takes `(root, opts)` — `opts` carries
-- the already-parsed values, never a `ctx` — and **returns the report table** the
-- command prints (or raises through `log.failure`). That is what makes the
-- editor controller and the CLI verb the same writer (docs/EDITOR.md §5).
--
-- `opts` is the parsed flag set: `book`, `pages` (the `--pages` list), `named`
-- (page names taken from the positionals), `verb` (the subcommand as typed, used
-- only in the "which pages?" hint), `command` (the command name), `pages`,
-- `against` (the `diff` target), `dry_run`, `force`, `from`, `actions`,
-- `actions_file`, `empty`.

local action = require("lib.action")
local diff = require("lib.diff")
local log = require("lib.log")
local scaffold = require("lib.scaffold")
local scene = require("lib.scene")

local M = {}

-- The usage line lives here because the operations raise usage errors too;
-- `commands/command.lua` reuses it for the ones it still raises itself.
M.USAGE = "usage: kwik command [list] | kwik command add <name> | kwik command set <name> | kwik command remove <name> | kwik command diff <name> --against <project>"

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

-- resolve_pages(root, book, opts) -> { pages }
--
-- `opts.pages` (the `--pages` flag) wins; otherwise `opts.named`, the
-- positionals after the command name. A command verb never defaults to every
-- page, so an empty result is a usage error.
local function resolve_pages(root, book, opts)
  local pages = scaffold.collect_pages(opts.pages or {}, opts.named or {})
  if #pages == 0 then
    log.failure(1, "which pages? `kwik command " .. tostring(opts.verb) .. "` needs --pages",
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

-- read_actions(root, opts) -> actions, imported_source | raises
--
-- Exactly one of `--actions`, `--actions-file`, `--from` or `--empty` is needed.
local function read_actions(root, opts)
  local from = opts.from
  local json = opts.actions
  local json_file = opts.actions_file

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
  if opts.empty then
    chosen = chosen + 1
  end
  if chosen == 0 then
    log.failure(1, "nothing to add",
      "pass --actions <json>, --actions-file <path>, --from <module.lua>, or --empty")
  end
  if chosen > 1 then
    log.failure(1, "--actions, --actions-file, --from and --empty are mutually exclusive", M.USAGE)
  end

  if opts.empty then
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

function M.add(root, opts)
  local name = opts.command
  if name == nil or name == "" then
    log.failure(1, "kwik command add needs a command name", M.USAGE)
  end
  if not scaffold.valid_name(name) then
    log.failure(1, "invalid command name " .. tostring(name),
      "a command name cannot contain a path separator")
  end

  local book = require_book(root, opts.book)
  local pages = resolve_pages(root, book, opts)
  local actions, imported = read_actions(root, opts)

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
    if (exists or kwik.fs.is_file(file)) and not opts.force then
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
    if not opts.dry_run then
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

  return report
end

-- ---------------------------------------------------------------------------
-- set (edit)
-- ---------------------------------------------------------------------------

-- `set` edits a command's action list: the module is re-rendered and the paired
-- model JSON rewritten. The scene entry is untouched (the name is already
-- there), and an imported command's hand-written `:execute` is replaced by the
-- render — the editor's own edit path.
function M.set(root, opts)
  local name = opts.command
  if name == nil or name == "" then
    log.failure(1, "kwik command set needs a command name", M.USAGE)
  end

  local book = require_book(root, opts.book)
  local pages = resolve_pages(root, book, opts)
  local actions = read_actions(root, opts)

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

  local report = { book = book, command = name, dry_run = opts.dry_run, pages = {} }
  for _, p in ipairs(plan) do
    if not opts.dry_run then
      kwik.fs.write(p.file, rendered)
      kwik.fs.write(model_path(root, book, p.page, name), model .. "\n")
    end
    report.pages[#report.pages + 1] = {
      page = p.page,
      file = p.file,
      model = model_path(root, book, p.page, name),
    }
  end

  return report
end

-- ---------------------------------------------------------------------------
-- remove
-- ---------------------------------------------------------------------------

function M.remove(root, opts)
  local name = opts.command
  if name == nil or name == "" then
    log.failure(1, "kwik command remove needs a command name", M.USAGE)
  end

  local book = require_book(root, opts.book)
  local pages = resolve_pages(root, book, opts)
  local dry_run = opts.dry_run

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

  return report
end

-- ---------------------------------------------------------------------------
-- list
-- ---------------------------------------------------------------------------

function M.list(root, opts)
  local book = require_book(root, opts.book)
  local pages = scaffold.collect_pages(opts.pages or {}, {})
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

  return out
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

-- `kwik command diff <name> --against <project>`
--
-- The unified line diff `layer diff` prints, for a command's module and model.
-- It reads both projects' files directly, so a command only one side has is
-- still reported; the exit code is 0 either way (ROADMAP 4.2).
function M.diff(root, opts)
  local name = opts.command
  if name == nil or name == "" then
    log.failure(1, "kwik command diff needs a command name", M.USAGE)
  end
  local against = opts.against
  if not against then
    log.failure(1, "kwik command diff needs --against <project>",
      "for example: kwik command diff onTap --book interaction --against <reference>")
  end

  local book = require_book(root, opts.book)
  local pages = scaffold.collect_pages(opts.pages or {}, {})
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

  return report
end

return M
