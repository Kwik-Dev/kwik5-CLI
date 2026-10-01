-- commands/page — list a book's pages, add pages to it, rename them and remove
-- them (SPEC.md §19, §20.3, §21).
--
-- Ports Scripts/create_book_class.command. The page skeleton, the scene file and
-- the class-layer copy all come from lib.scaffold, which never overwrites an
-- existing page unless --force is given, and merges index.lua rather than
-- replacing it.
--
-- `rename` knows every place the page is named (SPEC.md §21.4): the five files
-- and directories it owns — `models/<page>` included, fixing 21.2.1 — the scene
-- name in `index.lua`, `env.page` in main.lua, and each `<page>/<layer>`
-- reference inside the book, reported as it is rewritten (fixing 21.2.2).
--
-- `remove` is all-or-nothing across the page files and index.lua (SPEC.md §20.3):
-- the new index is worked out before anything is deleted, so a refusal leaves the
-- book exactly as it was, and no `.bak` file is written — git is the undo.

local args = require("lib.args")
local log = require("lib.log")
local project = require("lib.project")
local rename = require("lib.rename")
local scaffold = require("lib.scaffold")

local M = {}

local USAGE = "usage: kwik page [list] [<book>] | kwik page add [<book>] [<page>…] [options]"
  .. " | kwik page rename <page> <newName> [<book>] [--dry-run] [--json]"
  .. " | kwik page remove <page>… [--book <book>] [--dry-run] [--json]"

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

-- split_book_and_pages works out whether the first positional names the book.
--
-- `--book` settles it (then every positional is a page). So does `--pages` (the
-- scripts' spelling, `create_book_class --book=X --pages=a,b`): with no --book,
-- the first positional is the book. Otherwise the first positional is the book
-- when it is an existing book directory, or when there is no book to resolve at
-- all (`kwik page add NewBook page1` on an empty project).
local function split_book_and_pages(root, rest, page_flags, book_flag)
  local function tail(from)
    local out = {}
    for i = from, #rest do
      out[#out + 1] = rest[i]
    end
    return out
  end

  if rest[1] == nil then
    return nil, rest
  end

  if book_flag == nil then
    if #page_flags > 0 then
      return rest[1], tail(2)
    end
    if kwik.fs.is_dir(scaffold.book_dir(root, rest[1])) then
      return rest[1], tail(2)
    end
    if #scaffold.books(root) == 0 and scaffold.env_value(root, "book") == nil then
      return rest[1], tail(2)
    end
  end

  return nil, rest
end

local function add_pages(ctx, root)
  local rest = {}
  for i = 2, #ctx.positional do
    rest[#rest + 1] = ctx.positional[i]
  end

  local page_flags = args.list(ctx, "pages")
  local book_flag = args.value(ctx, "book")
  local book_pos, page_pos = split_book_and_pages(root, rest, page_flags, book_flag)

  local book, source = scaffold.resolve_book(root, { flag = book_flag, positional = book_pos })
  if not book then
    log.failure(
      3,
      "cannot tell which book to use: " .. source,
      "pass --book <book>, or create one first: kwik book new <book>"
    )
  end

  local pages = scaffold.collect_pages(page_flags, page_pos)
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

  local opts, err = scaffold.read_options(ctx)
  if not opts then
    log.failure(1, err, USAGE)
  end

  if ctx.flags.json ~= true then
    log.step("adding %d page(s) to book %s", #pages, book)
  end
  local report = scaffold.scaffold(root, book, pages, opts)

  if ctx.flags.json == true then
    print(kwik.json_encode(report))
    return 0
  end
  scaffold.log_report(root, report)

  if args.bool(ctx, "select") then
    local changed, serr = scaffold.set_env(root, "book", book)
    if changed == nil then
      log.warn("could not select book %s: %s", book, serr)
    elseif changed then
      log.ok("Solar2D/main.lua now selects book %s", book)
    end

    local pchanged, perr = scaffold.set_env(root, "page", pages[#pages])
    if pchanged == nil then
      log.warn("could not select page %s: %s", pages[#pages], perr)
    elseif pchanged then
      log.ok("Solar2D/main.lua now selects page %s", pages[#pages])
    end
  end
  return 0
end

local function list_command(ctx, root)
  local sub = ctx.positional[1]
  local book_pos

  if sub == nil then
    book_pos = nil
  elseif sub == "list" then
    if #ctx.positional > 2 then
      log.failure(1, USAGE, "did you mean: kwik page add <book> <page>…")
    end
    book_pos = ctx.positional[2]
  else
    if #ctx.positional > 1 then
      log.failure(1, "kwik page takes one book name", "did you mean: kwik page add <book> <page>…")
    end
    book_pos = sub
  end

  local book, source = scaffold.resolve_book(root, { flag = args.value(ctx, "book"), positional = book_pos })
  if not book then
    log.failure(3, "cannot tell which book to list: " .. source, "pass --book <book>")
  end

  if ctx.flags.json == true then
    local out = {}
    for _, p in ipairs(scaffold.list_pages(root, book)) do
      out[#out + 1] = { name = p.name, inIndex = p.index, onDisk = p.disk }
    end
    print(kwik.json_encode({ book = book, pages = out }))
    return 0
  end

  log.step("%s", book)
  print_pages(root, book)
  return 0
end

-- ---------------------------------------------------------------------------
-- remove
-- ---------------------------------------------------------------------------

-- The files and directories a page owns (SPEC.md §20.3). `<page>.lua` and the
-- four directories go together; a page named in index.lua but not on disk has
-- none of them, and one on disk but not in index.lua has no index entry.
local function page_paths(root, book, page)
  local dir = scaffold.book_dir(root, book)
  return {
    dir .. "/" .. page .. ".lua",
    dir .. "/components/" .. page,
    dir .. "/commands/" .. page,
    dir .. "/models/" .. page,
    dir .. "/assets/images/" .. page,
  }
end

local REMOVE_NOTE = "the exporter regenerates <page>.lua, components/<page>/ and index.lua from the PSDs, "
  .. "so a page it still exports comes back on the next export (SPEC.md §20.4, Q19)"

local function remove_pages(ctx, root)
  local named = {}
  for i = 2, #ctx.positional do
    named[#named + 1] = ctx.positional[i]
  end
  local pages = scaffold.collect_pages(args.list(ctx, "pages"), named)
  if #pages == 0 then
    log.failure(1, "kwik page remove needs at least one page", USAGE)
  end

  local book, source = scaffold.resolve_book(root, { flag = args.value(ctx, "book") })
  if not book then
    log.failure(3, "cannot tell which book to use: " .. source, "pass --book <book>")
  end
  for _, page in ipairs(pages) do
    if not scaffold.valid_name(page) then
      log.failure(1, "invalid page name " .. tostring(page),
        "a page name cannot be empty or contain a path separator")
    end
  end

  local dir = scaffold.book_dir(root, book)
  local index_path = dir .. "/index.lua"

  -- All-or-nothing: every target is checked and the new index is computed before
  -- a single file is deleted (SPEC.md §20.3). A removed page still named in
  -- index.lua is worse than a refusal.
  local index_src = kwik.fs.read(index_path)
  if not index_src then
    log.failure(3, index_path .. " does not exist", "nothing was deleted")
  end
  local index_names = scaffold.parse_index(index_src)
  if not index_names then
    log.failure(3, index_path .. " is not a scenes list", "nothing was deleted; fix it by hand, or use kwik page add")
  end

  local in_index = {}
  for _, name in ipairs(index_names) do
    in_index[name] = true
  end

  local available = {}
  for _, p in ipairs(scaffold.list_pages(root, book)) do
    available[#available + 1] = p.name
  end
  local existing = #available > 0 and table.concat(available, ", ") or "(none)"

  local dry_run = args.bool(ctx, "dry-run")
  local plan = {}
  for _, page in ipairs(pages) do
    if not scaffold.page_exists(root, book, page) and not in_index[page] then
      log.failure(3, "no page " .. page .. " in " .. dir,
        "nothing was deleted; existing pages: " .. existing)
    end
    local paths = {}
    for _, path in ipairs(page_paths(root, book, page)) do
      if kwik.fs.exists(path) then
        paths[#paths + 1] = path
      end
    end
    plan[#plan + 1] = { page = page, paths = paths }
  end

  local index_out, removed = scaffold.remove_index(index_src, pages)
  if not index_out then
    log.failure(3, index_path .. ": " .. tostring(removed), "nothing was deleted")
  end

  if not dry_run then
    kwik.fs.write(index_path, index_out)
    for _, p in ipairs(plan) do
      for _, path in ipairs(p.paths) do
        kwik.fs.rm_rf(path)
      end
    end
  end

  local report = {
    book = book,
    dry_run = dry_run,
    pages = plan,
    index = { path = index_path, removed = removed },
    warning = REMOVE_NOTE,
  }
  if ctx.flags.json == true then
    print(kwik.json_encode(report))
    return 0
  end

  log.step("%s %d page(s) from book %s", dry_run and "would remove" or "removed", #plan, book)
  for _, p in ipairs(plan) do
    log.note("%s", p.page)
    if #p.paths == 0 then
      log.note("  (no files on disk; removed from index.lua only)")
    end
    for _, path in ipairs(p.paths) do
      log.note("  %s", path)
    end
  end
  log.note("index.lua: %s",
    #removed > 0 and ("removed " .. table.concat(removed, ", ")) or "unchanged")
  log.warn("%s", REMOVE_NOTE)
  return 0
end

-- ---------------------------------------------------------------------------
-- rename
-- ---------------------------------------------------------------------------

-- component_role(path) -> "layers" | "groups" | … , the component directory
-- that holds the file, so the report says which kind of reference it is.
local function component_role(path)
  return path:match("/components/[^/]+/([^/]+)/[^/]+$") or "components"
end

-- rename_page(ctx, root) — SPEC.md §21.4.
--
-- Everything is worked out before anything moves (the §20.3 all-or-nothing rule
-- §1.2 reuses): the five paths, the index entry, `env.page`, and every
-- `<page>/<layer>` reference inside the book. The reference scan is reported hit
-- by hit, and a bare `<page>` in a file the command did not expect needs
-- `--force` (Q28) — nothing is renamed without it.
local function rename_page(ctx, root)
  local page = ctx.positional[2]
  if page == nil or page == "" then
    log.failure(1, "kwik page rename needs a page name", USAGE)
  end
  local new_name = rename.new_name_arg(ctx, "page", "for example: kwik page rename page1 cover", 1)

  local book_flag = args.value(ctx, "book")
  local book_pos = ctx.positional[4]
  if book_flag and book_pos then
    log.failure(1, "kwik page rename takes <book> or --book, not both", USAGE)
  end
  local book, source = scaffold.resolve_book(root, { flag = book_flag, positional = book_pos })
  if not book then
    log.failure(3, "cannot tell which book to use: " .. source, "pass --book <book>")
  end

  if not scaffold.valid_name(page) then
    log.failure(1, "invalid page name " .. tostring(page),
      "a page name cannot be empty or contain a path separator")
  end
  local ok, reason = rename.validate(new_name, page)
  if not ok then
    log.failure(3, reason, "nothing was renamed")
  end

  local dir = scaffold.book_dir(root, book)
  local index_path = dir .. "/index.lua"
  local index_src = kwik.fs.read(index_path)
  local index_names = scaffold.parse_index(index_src)
  if index_src ~= nil and index_names == nil then
    log.failure(3, index_path .. " is not a scenes list",
      "nothing was renamed; fix it by hand, or use kwik page add")
  end

  local in_index = false
  for _, name in ipairs(index_names or {}) do
    if name == page then
      in_index = true
    elseif name == new_name then
      log.failure(3, new_name .. " is already a page of " .. book,
        "nothing was renamed; choose a name no page of the book uses")
    end
  end

  if not scaffold.page_exists(root, book, page) and not in_index then
    local available = {}
    for _, p in ipairs(scaffold.list_pages(root, book)) do
      available[#available + 1] = p.name
    end
    log.failure(3, "no page " .. page .. " in " .. dir,
      "nothing was renamed; existing pages: "
        .. (#available > 0 and table.concat(available, ", ") or "(none)"))
  end

  local plan = rename.new_plan("page", page, new_name)
  plan.book = book
  plan.page = page
  plan.dry_run = args.bool(ctx, "dry-run")
  plan.force = args.bool(ctx, "force")

  -- The five paths a page owns, in the order `page remove` lists them
  -- (SPEC.md §21.4, fixing 21.2.1: `models/<page>` is one of them).
  local owned = {
    { head = "/", tail = ".lua", kind = "file" },
    { head = "/components/", tail = "", kind = "dir" },
    { head = "/commands/", tail = "", kind = "dir" },
    { head = "/models/", tail = "", kind = "dir" },
    { head = "/assets/images/", tail = "", kind = "dir" },
  }
  for _, entry in ipairs(owned) do
    local from = dir .. entry.head .. page .. entry.tail
    local dest = dir .. entry.head .. new_name .. entry.tail
    if kwik.fs.exists(dest) then
      log.failure(3, dest .. " already exists",
        "nothing was renamed; an existing destination is always refused (--force included)")
    end
    if kwik.fs.exists(from) then
      rename.add_move(plan, from, dest, entry.kind)
    end
  end

  -- index.lua: the scene name, in place (the only reference outside the book's
  -- components tree that is not `env.page`).
  if in_index then
    local updated, changed = scaffold.rename_index(index_src, page, new_name)
    if not updated then
      log.failure(3, index_path .. ": " .. tostring(changed), "nothing was renamed")
    end
    if changed then
      plan.edits[#plan.edits + 1] = {
        path = index_path, role = "index", hits = {}, renamed = true, text = updated,
      }
    end
  else
    plan.notes[#plan.notes + 1] = page .. " is not in index.lua, so it was left alone there"
  end

  -- main.lua: `env.page`, when it selects this page (SPEC.md Q14 — the CLI only
  -- touches main.lua for an explicitly selected project).
  if scaffold.env_value(root, "page") == page then
    plan.env = { key = "page", from = page, to = new_name, path = scaffold.main_lua(root) }
    plan.hook = function()
      local changed, err = scaffold.set_env(root, "page", new_name)
      if changed == nil then
        log.failure(10, "cannot re-point " .. scaffold.main_lua(root) .. ": " .. tostring(err),
          "the new paths were copied, but nothing was deleted; edit env.page by hand")
      end
    end
  else
    plan.notes[#plan.notes + 1] =
      "Solar2D/main.lua does not select " .. page .. ", so env.page was left alone"
  end

  -- The references inside the book's components tree (gap 21.2.2). A file inside
  -- the page moves with it, so its rewrite is keyed at its new path.
  local components = dir .. "/components"
  local old_prefix = components .. "/" .. page .. "/"
  local new_prefix = components .. "/" .. new_name .. "/"
  for _, path in ipairs(rename.walk(components, function(name)
    return name:sub(-4) == ".lua"
  end)) do
    local src = kwik.fs.read(path)
    if src then
      local final = path
      if path:sub(1, #old_prefix) == old_prefix then
        final = new_prefix .. path:sub(#old_prefix + 1)
      end
      rename.add_edit(plan, final, component_role(path), src, page, new_name, function(hit)
        -- `<page>/<layer>` is the shared-asset path the plugin derives
        -- `imagePath` from (gap 21.2.2), wherever the file lives; a bare
        -- `<page>` is listed instead, for the user to accept with --force.
        if hit.after == "/" then
          return "expected"
        end
        return "ambiguous"
      end)
    end
  end

  plan.notes[#plan.notes + 1] =
    "the exporter regenerates <page>.lua, components/<page>/ and index.lua from the PSDs, "
      .. "so a page it still exports keeps its own name there (SPEC.md §20.4, Q19)"
  plan.notes[#plan.notes + 1] =
    "commands/<page>/ and models/<page>/ are the page's own and move with it; "
      .. "neither names the page inside"

  rename.finish(plan, root, ctx.flags.json == true)
  if ctx.flags.json ~= true then
    if plan.dry_run then
      log.note("--dry-run: nothing was written")
    else
      log.ok("renamed page %s to %s in book %s", page, new_name, book)
    end
  end
  return 0
end

function M.run(ctx)
  local root = args.value(ctx, "project", ".")
  project.require_project(root)

  local sub = ctx.positional[1]
  if sub == "add" then
    return add_pages(ctx, root)
  end
  if sub == "rename" or sub == "mv" then
    return rename_page(ctx, root)
  end
  if sub == "remove" or sub == "delete" or sub == "rm" then
    return remove_pages(ctx, root)
  end
  return list_command(ctx, root)
end

return M
