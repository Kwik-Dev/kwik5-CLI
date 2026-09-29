-- commands/page — list a book's pages and add pages to it (SPEC.md §19).
--
-- Ports Scripts/create_book_class.command. The page skeleton, the scene file and
-- the class-layer copy all come from lib.scaffold, which never overwrites an
-- existing page unless --force is given, and merges index.lua rather than
-- replacing it.

local args = require("lib.args")
local log = require("lib.log")
local project = require("lib.project")
local scaffold = require("lib.scaffold")

local M = {}

local USAGE = "usage: kwik page [list] [<book>] | kwik page add [<book>] [<page>…] [options]"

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

function M.run(ctx)
  local root = args.value(ctx, "project", ".")
  project.require_project(root)

  if ctx.positional[1] == "add" then
    return add_pages(ctx, root)
  end
  return list_command(ctx, root)
end

return M
