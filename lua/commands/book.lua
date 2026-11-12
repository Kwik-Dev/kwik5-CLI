-- commands/book — list the project's books, create, rename and remove them
-- (SPEC.md §19, §20.3, §21).
--
-- Ports Scripts/create_book.command. The book-level skeleton follows the
-- editor's own create_book, so a book made here matches one made in the editor
-- (SPEC.md §21.5). Assets are never touched: the CLI lays down code only.
--
-- `rename` is the `mv` the editor's rename_book template does, plus the one
-- reference it must repoint: `env.book` in Solar2D/main.lua (SPEC.md §21.4).
-- An existing `App/<newName>` is always refused, with or without `--force`
-- (Q28): `--force` only ever accepts a reference the command did not expect.
--
-- `remove` mirrors the editor's `delete_book`, which deletes nothing: without
-- `--force` it re-points Solar2D/main.lua away from the book and prints the
-- directory, and `--force` is what deletes App/<book> (refused when it is the
-- only book).

local args = require("lib.args")
local log = require("lib.log")
local project = require("lib.project")
local rename = require("lib.rename")
local scaffold = require("lib.scaffold")

local M = {}

local USAGE = "usage: kwik book [list] | kwik book new <book> [<page>…] [options]"
  .. " | kwik book set <book> <page> --tags a,b --action \"…\" [--kind flat|plate] [--json] [--dry-run]"
  .. " | kwik book rename <book> <newName> [--dry-run] [--json]"
  .. " | kwik book remove <book> [--force] [--dry-run] [--json]"

local function print_pages(root, book)
  local pages = scaffold.list_pages(root, book)
  if #pages == 0 then
    log.note("no pages in %s", scaffold.book_dir(root, book))
    return
  end
  for _, p in ipairs(pages) do
    local marks = {}
    if not p.index then
      marks[#marks + 1] = "not in index.lua"
    end
    if not p.disk then
      marks[#marks + 1] = "not on disk"
    end
    local suffix = ""
    if #marks > 0 then
      suffix = "  [" .. table.concat(marks, ", ") .. "]"
    end
    log.note("  %s%s", p.name, suffix)
  end
end

local function list_books(root, as_json)
  local books = scaffold.books(root)
  local prefix = root .. "/Solar2D/"

  if as_json then
    local out = {}
    for _, b in ipairs(books) do
      local pages = {}
      for _, p in ipairs(scaffold.list_pages(root, b)) do
        pages[#pages + 1] = { name = p.name, inIndex = p.index, onDisk = p.disk }
      end
      out[#out + 1] = { book = b, pages = pages }
    end
    print(kwik.json_encode(out))
    return
  end

  if #books == 0 then
    log.note("no books in %s", prefix .. "App")
    log.note("create one with: kwik book new <book>")
    return
  end
  for _, b in ipairs(books) do
    log.step("%s", b)
    print_pages(root, b)
  end
end

-- apply_select points the simulator at the new book/page, idempotently. It edits
-- a tracked file, so it is opt-in (SPEC.md Q14).
local function apply_select(root, book, page)
  local changed, err = scaffold.set_env(root, "book", book)
  if changed == nil then
    log.warn("could not select book %s: %s", book, err)
  elseif changed then
    log.ok("Solar2D/main.lua now selects book %s", book)
  end
  if page then
    local pchanged, perr = scaffold.set_env(root, "page", page)
    if pchanged == nil then
      log.warn("could not select page %s: %s", page, perr)
    elseif pchanged then
      log.ok("Solar2D/main.lua now selects page %s", page)
    end
  end
end

local function new_book(ctx, root)
  local book = ctx.positional[2]
  if book == nil or book == "" or book == "new" then
    log.failure(1, "kwik book new needs a book name", USAGE)
  end

  local rest = {}
  for i = 3, #ctx.positional do
    rest[#rest + 1] = ctx.positional[i]
  end
  local pages = scaffold.collect_pages(args.list(ctx, "pages"), rest)
  if #pages == 0 then
    pages = { "page1" }
  end

  if not scaffold.valid_name(book) then
    log.failure(1, "invalid book name " .. tostring(book), "a book name cannot be empty or contain a path separator")
  end
  for _, page in ipairs(pages) do
    if not scaffold.valid_name(page) then
      log.failure(1, "invalid page name " .. tostring(page), "a page name cannot be empty or contain a path separator")
    end
  end

  local dir = scaffold.book_dir(root, book)
  local force = args.bool(ctx, "force")
  if kwik.fs.is_dir(dir) and not force then
    log.failure(
      3,
      dir .. " already exists",
      "pass --force to add pages to it, or choose another name: kwik book new <book> --force"
    )
  end

  local opts, err = scaffold.read_options(ctx)
  if not opts then
    log.failure(1, err, USAGE)
  end

  if ctx.flags.json ~= true then
    log.step("%s book %s", force and "merging into" or "creating", book)
  end
  local report = scaffold.scaffold(root, book, pages, opts)

  if ctx.flags.json == true then
    print(kwik.json_encode(report))
    return 0
  end
  scaffold.log_report(root, report)

  if args.bool(ctx, "select") then
    apply_select(root, book, pages[#pages])
  end
  return 0
end

-- ---------------------------------------------------------------------------
-- remove
-- ---------------------------------------------------------------------------

-- first_page(root, book) -> name | nil. What another book's `main.lua` should
-- point at: its first page in index.lua, else the first page on disk.
local function first_page(root, book)
  local names = scaffold.index_names(root, book)
  if names and names[1] then
    return names[1]
  end
  local on_disk = scaffold.pages_on_disk(root, book)
  return on_disk[1]
end

local REMOVE_NOTE = "the exporter regenerates App/<book>/index.lua and its pages and layers from the PSDs, "
  .. "so a book it still exports comes back on the next export (SPEC.md §20.4, Q19)"

local function remove_book(ctx, root)
  local book = ctx.positional[2]
  if book == nil or book == "" then
    book = args.value(ctx, "book")
  end
  if book == nil or book == "" then
    log.failure(1, "kwik book remove needs a book name", USAGE)
  end
  if not scaffold.valid_name(book) then
    log.failure(1, "invalid book name " .. tostring(book),
      "a book name cannot be empty or contain a path separator")
  end

  local dir = scaffold.book_dir(root, book)
  if not kwik.fs.is_dir(dir) then
    local existing = scaffold.books(root)
    log.failure(3, "no book " .. book .. " in " .. scaffold.app(root),
      "nothing was deleted; existing books: " .. (#existing > 0 and table.concat(existing, ", ") or "(none)"))
  end

  local force = args.bool(ctx, "force")
  local dry_run = args.bool(ctx, "dry-run")
  local books = scaffold.books(root)
  local only = #books == 1

  if force and only then
    log.failure(3, book .. " is the only book",
      "nothing was deleted; --force refuses to remove the last book")
  end

  -- Where main.lua should look instead: another book's first page, or the
  -- no-book state (`env.book = ""`, what a fresh project starts with).
  local target_book, target_page
  if only then
    target_book, target_page = "", ""
  else
    for _, b in ipairs(books) do
      if b ~= book then
        target_book = b
        break
      end
    end
    target_page = first_page(root, target_book) or ""
  end

  local selected = scaffold.env_value(root, "book") == book
  if selected and not dry_run then
    local changed, err = scaffold.set_env(root, "book", target_book)
    if changed == nil then
      if force then
        log.failure(3, "cannot re-point " .. scaffold.main_lua(root) .. " away from " .. book .. ": " .. err,
          "nothing was deleted; edit main.lua by hand, or fix its env.book assignment")
      end
      log.warn("could not re-point %s away from %s: %s", scaffold.main_lua(root), book, err)
    end
    local pchanged, perr = scaffold.set_env(root, "page", target_page)
    if pchanged == nil then
      log.warn("could not select page %s in %s: %s", target_page, scaffold.main_lua(root), perr)
    end
  end

  if force and not dry_run then
    kwik.fs.rm_rf(dir)
  end

  local report = {
    book = book,
    dir = dir,
    force = force,
    dry_run = dry_run,
    deleted = force,
    selected = selected,
    repointed_book = selected and target_book or nil,
    repointed_page = selected and target_page or nil,
    warning = REMOVE_NOTE,
  }
  if ctx.flags.json == true then
    print(kwik.json_encode(report))
    return 0
  end

  local verb
  if dry_run then
    verb = force and "would delete" or "would detach"
  else
    verb = force and "deleted" or "detached"
  end
  log.step("%s book %s", verb, book)
  log.note("%s", dir)
  if selected then
    local verb2 = dry_run and "would select" or "now selects"
    if target_book == "" then
      log.ok("Solar2D/main.lua %s no book (env.book = \"\")", verb2)
    else
      log.ok("Solar2D/main.lua %s %s/%s", verb2, target_book, target_page)
    end
  else
    log.note("Solar2D/main.lua does not select %s", book)
  end
  if not force then
    log.note("nothing was deleted; pass --force to delete %s", dir)
  end
  log.warn("%s", REMOVE_NOTE)
  return 0
end

-- ---------------------------------------------------------------------------
-- rename
-- ---------------------------------------------------------------------------

-- rename_book(ctx, root) — App/<book> -> App/<newName>, and `env.book` when it
-- names that book (SPEC.md §21.4).
local function rename_book(ctx, root)
  local book = ctx.positional[2]
  if book == nil or book == "" then
    log.failure(1, "kwik book rename needs a book name", USAGE)
  end
  local new_name = rename.new_name_arg(ctx, "book", "for example: kwik book rename MyBook MyNewBook", 0)

  if not scaffold.valid_name(book) then
    log.failure(1, "invalid book name " .. tostring(book),
      "a book name cannot be empty or contain a path separator")
  end
  local ok, reason = rename.validate(new_name, book)
  if not ok then
    log.failure(3, reason, "nothing was renamed")
  end

  local dir = scaffold.book_dir(root, book)
  if not kwik.fs.is_dir(dir) then
    local existing = scaffold.books(root)
    log.failure(3, "no book " .. book .. " in " .. scaffold.app(root),
      "nothing was renamed; existing books: " .. (#existing > 0 and table.concat(existing, ", ") or "(none)"))
  end
  local dest = scaffold.book_dir(root, new_name)
  if kwik.fs.exists(dest) then
    log.failure(3, dest .. " already exists",
      "nothing was renamed; an existing destination is always refused (--force included)")
  end

  local plan = rename.new_plan("book", book, new_name)
  plan.book = book
  plan.dry_run = args.bool(ctx, "dry-run")
  plan.force = args.bool(ctx, "force")
  rename.add_move(plan, dir, dest, "dir")

  if scaffold.env_value(root, "book") == book then
    plan.env = { key = "book", from = book, to = new_name, path = scaffold.main_lua(root) }
    plan.hook = function()
      local changed, err = scaffold.set_env(root, "book", new_name)
      if changed == nil then
        log.failure(10, "cannot re-point " .. scaffold.main_lua(root) .. ": " .. tostring(err),
          "the new directory was copied, but nothing was deleted; edit env.book by hand")
      end
    end
  else
    plan.notes[#plan.notes + 1] =
      "Solar2D/main.lua does not select " .. book .. ", so env.book was left alone"
  end
  plan.notes[#plan.notes + 1] =
    "a book is loaded as require(\"App.\" .. env.book .. \"...\"), so env.book is the only reference to repoint"
  plan.notes[#plan.notes + 1] = "the exporter regenerates App/<book>/… from the PSDs, so a book it still exports keeps its own name there (SPEC.md §20.4, Q19)"

  rename.finish(plan, root, ctx.flags.json == true)
  if ctx.flags.json ~= true then
    if plan.dry_run then
      log.note("--dry-run: nothing was written")
    else
      log.ok("%s -> %s", rename.rel(root, dir), rename.rel(root, dest))
    end
  end
  return 0
end


-- ── book set: the scene a render needs ──────────────────────────────────────
-- Kwik Cloud renders from a *scene*: which @cast tags are in the frame, and one
-- sentence of action. Nothing else in the CLI wrote that down, so every render
-- required hand-writing a JSON file. This is the missing authoring step:
--
--   kwik book set biscuit p1 --tags ellie,meadow --action "@ellie walks through @meadow."
--
-- It writes .kwik/scenes/<book>/<page>.json in exactly the envelope
-- `kwik cloud render --scene` consumes, so the two cannot drift.

function M.scene_path(root, book, page)
  return root .. "/.kwik/scenes/" .. book .. "/" .. page .. ".json"
end

local function split_tags(value)
  local out, seen = {}, {}
  for tag in tostring(value or ""):gmatch("[^,]+") do
    local trimmed = tag:gsub("^%s+", ""):gsub("%s+$", ""):gsub("^@", "")
    if trimmed ~= "" and not seen[trimmed] then
      seen[trimmed] = true
      out[#out + 1] = trimmed
    end
  end
  return out
end

local function set_scene(ctx, root)
  local book, page = ctx.positional[2], ctx.positional[3]
  if not book or not page then
    log.failure(1, "book set needs a book and a page", USAGE)
  end

  local pages = scaffold.list_pages(root, book)
  local known = false
  for _, p in ipairs(pages) do
    if p.name == page then known = true end
  end
  if not known then
    log.failure(3, string.format("%s has no page %q", book, page),
      "pages come from: kwik book new <book> <page>…, or kwik page add")
  end

  local tags = split_tags(args.value(ctx, "tags"))
  local action = (args.value(ctx, "action") or ""):gsub("^%s+", ""):gsub("%s+$", "")
  if #tags == 0 then
    log.failure(1, "book set needs at least one @tag: --tags ellie,meadow", USAGE)
  end
  if action == "" then
    log.failure(1, "book set needs an action line: --action \"@ellie walks.\"", USAGE)
  end
  -- Every @tag in the action must be one of the tags, or the render silently
  -- invents a character the cast registry has never heard of.
  for raw in tostring(action):gmatch("@([%w_]+)") do
    local found = false
    for _, tag in ipairs(tags) do
      if tag == raw then found = true end
    end
    if not found then
      log.failure(3, string.format("the action mentions @%s, which is not in --tags", raw),
        "either add it to --tags or remove it from the action")
    end
  end

  local envelope = {
    book = book,
    page = page,
    kind = args.value(ctx, "kind", "flat"),
    scene = { tags = tags, action = action },
  }
  local path = M.scene_path(root, book, page)

  if args.bool(ctx, "dry-run") then
    print(kwik.json_encode(envelope))
    return 0
  end

  kwik.fs.mkdir(root .. "/.kwik/scenes/" .. book)
  kwik.fs.write(path, kwik.json_encode(envelope) .. "\n")

  if ctx.flags.json == true then
    envelope.path = path
    print(kwik.json_encode(envelope))
    return 0
  end
  log.ok("%s/%s scene written", book, page)
  log.note("tags: %s", table.concat(tags, ", "))
  log.note("path: %s", path)
  log.note("render: kwik cloud render --scene %s", path)
  return 0
end

function M.run(ctx)
  local root = args.value(ctx, "project", ".")
  project.require_project(root)

  local sub = ctx.positional[1]

  if sub == nil or sub == "list" then
    list_books(root, ctx.flags.json == true)
    return 0
  end

  if sub == "new" or sub == "create" then
    return new_book(ctx, root)
  end

  if sub == "rename" or sub == "mv" then
    return rename_book(ctx, root)
  end

  if sub == "remove" or sub == "delete" or sub == "rm" then
    return remove_book(ctx, root)
  end

  if sub == "set" then
    return set_scene(ctx, root)
  end

  log.failure(1, "unknown book subcommand " .. tostring(sub), USAGE)
end

return M
