-- commands/book — list the project's books and create them (SPEC.md §19).
--
-- Ports Scripts/create_book.command. The book-level skeleton follows the
-- editor's own create_book, so a book made here matches one made in the editor
-- (SPEC.md §21.5). Assets are never touched: the CLI lays down code only.

local args = require("lib.args")
local log = require("lib.log")
local project = require("lib.project")
local scaffold = require("lib.scaffold")

local M = {}

local USAGE = "usage: kwik book [list] | kwik book new <book> [<page>…] [options]"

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

  log.failure(1, "unknown book subcommand " .. tostring(sub), USAGE)
end

return M
