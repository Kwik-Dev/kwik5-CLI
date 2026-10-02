-- commands/font — the pinned Google fonts (`kwik font`, SPEC.md §27.3).
--
--   * `list`  — print the catalog: name, file, sha256 and the pinned source.
--               Offline and project-free.
--   * `fetch` — download the selected files into the project's font directory,
--               verifying each sha256 through `kwik.http.download` (SPEC.md
--               D-L). A target whose digest already matches is skipped, so a
--               second run changes nothing; `--force` re-downloads and
--               `--dry-run` writes nothing at all.
--
-- This is the CLI port of the template's `Scripts/fetch_google_fonts.sh`. The
-- script's URLs are 404 (its two `google/fonts` paths no longer exist), so the
-- catalog pins sources that still serve the same **static** files under the
-- script's exact names — see `lib.fonts` for the two sources and the spike.
--
-- Exit codes follow SPEC.md §13: 1 usage (an unknown `--font`), 4 network or
-- checksum, 9 is not used — like the script, `fetch` needs no project when
-- `--target` names the directory.

local args = require("lib.args")
local fonts = require("lib.fonts")
local log = require("lib.log")
local scaffold = require("lib.scaffold")

local M = {}

-- `kwik font` defaults to `list`; anything else that is not a verb is a usage
-- error rather than a silently ignored positional.
local VERBS = { list = "list", ls = "list", fetch = "fetch" }

local USAGE = table.concat({
  "usage: kwik font [list] [--json]",
  "       kwik font fetch [--font <name>]… [--target <dir>] [--force] [--dry-run] [--json]",
}, "\n       ")

-- The stem's first 12 hex digits identify a file the way `git`'s short hash
-- does; the full digest stays in the JSON document.
local function short(sha256)
  return tostring(sha256):sub(1, 12)
end

-- ---------------------------------------------------------------------------
-- list — the catalog (offline)
-- ---------------------------------------------------------------------------

local function list_fonts(ctx, catalog)
  if args.bool(ctx, "json") then
    print(kwik.json_encode({ fonts = catalog }))
    return 0
  end

  log.step("%d pinned font(s)", #catalog)
  for _, entry in ipairs(catalog) do
    log.ok("%s  %s  %s", entry.file, short(entry.sha256), entry.url)
  end
  log.note("fetch them with: kwik font fetch [--font <name>]…")
  return 0
end

-- ---------------------------------------------------------------------------
-- fetch
-- ---------------------------------------------------------------------------

-- resolve_target(ctx) -> dir, source, book, unresolved_reason
--
-- `--target` wins outright and needs no project. Otherwise the book decides:
-- `--book`, then `env.book`, then the only book under `Solar2D/App`, giving
-- `Solar2D/App/<book>/assets/fonts` — where the asset scan looks. With no book
-- that resolves, the script's own `Solar2D/fonts` is used, with a warning
-- (SPEC.md §27.3); the reason is returned rather than printed so the plan line
-- can come first.
local function resolve_target(ctx)
  local given = args.value(ctx, "target")
  if given and given ~= "" then
    return given, "--target", nil, nil
  end

  local root = args.value(ctx, "project", ".")
  local book, why = scaffold.resolve_book(root, { flag = args.value(ctx, "book") })
  if book then
    return scaffold.book_dir(root, book) .. "/assets/fonts", why, book, nil
  end

  return scaffold.solar2d(root) .. "/fonts", "fallback", nil, why
end

-- select(ctx, catalog) -> {entries}
--
-- No `--font` means every entry; each name must be in the catalog, and an
-- unknown one is exit 1 listing it (SPEC.md §27.3).
local function select(ctx, catalog)
  local names = args.list(ctx, "font")
  if #names == 0 then
    return catalog
  end

  local out = {}
  for _, name in ipairs(names) do
    local entry = fonts.find(catalog, name)
    if not entry then
      log.failure(1, "unknown font " .. tostring(name),
        "the catalog is: " .. table.concat(fonts.names(catalog), ", "))
    end
    out[#out + 1] = entry
  end
  return out
end

-- one(entry, target, opts) -> the entry's report row
--
-- `skipped` is decided by the target's own digest, so a file this command (or
-- the script before it) already wrote is recognised without a network round
-- trip. Everything written goes through `kwik.http.download`, which verifies
-- `sha256` and only then renames the temporary file into place — a mismatch is
-- exit 4 and leaves no font behind.
local function one(entry, target, opts)
  local path = target .. "/" .. entry.file
  local digest
  if kwik.fs.is_file(path) then
    digest = kwik.fs.sha256(path)
  end
  local row = {
    name = entry.name,
    file = entry.file,
    path = path,
    sha256 = entry.sha256,
    status = nil,
    bytes = nil,
  }

  if digest and digest.sha256 == entry.sha256 and not opts.force then
    row.status = "skipped"
    row.bytes = digest.bytes
    log.ok("%s is up to date (%s)", entry.file, short(entry.sha256))
    return row
  end

  if opts.dry_run then
    row.status = "planned"
    log.ok("would fetch %s", entry.file)
    return row
  end

  local result, err = kwik.http.download(entry.url, path, { sha256 = entry.sha256 })
  if not result then
    log.failure(4, "cannot fetch " .. entry.file .. ": " .. tostring(err),
      "the catalog pins " .. entry.url)
  end

  row.status = "downloaded"
  row.bytes = result.bytes
  log.ok("%s (%d bytes)", entry.file, result.bytes)
  return row
end

local function fetch(ctx, catalog)
  local selected = select(ctx, catalog)
  local target, source, book, unresolved = resolve_target(ctx)
  local opts = { force = args.bool(ctx, "force"), dry_run = args.bool(ctx, "dry-run") }

  log.step("%s %d font(s) into %s",
    opts.dry_run and "planning" or "fetching", #selected, target)
  if unresolved then
    log.warn("no book resolved (%s); using %s", tostring(unresolved), target)
  end

  local rows, changed = {}, false
  for i, entry in ipairs(selected) do
    rows[i] = one(entry, target, opts)
    if rows[i].status == "downloaded" then
      changed = true
    end
  end

  if args.bool(ctx, "json") then
    print(kwik.json_encode({
      target = target,
      source = source,
      book = book,
      dryRun = opts.dry_run,
      changed = changed,
      fonts = rows,
    }))
    return 0
  end

  local counts = { downloaded = 0, skipped = 0, planned = 0 }
  for _, row in ipairs(rows) do
    counts[row.status] = counts[row.status] + 1
  end
  if opts.dry_run then
    log.note("dry run: nothing was written")
  elseif changed then
    log.ok("%d fetched, %d already up to date", counts.downloaded, counts.skipped)
  else
    log.ok("nothing to do: %d font(s) already up to date", counts.skipped)
  end
  return 0
end

function M.run(ctx)
  -- `--json` is the machine-readable contract: nothing but the JSON document
  -- on stdout (ISSUES #4).
  if ctx.flags.json == true then
    log.set_quiet(true)
  end

  local verb = VERBS[ctx.positional[1] or "list"]
  if not verb then
    log.failure(1, "unknown font verb " .. tostring(ctx.positional[1]), USAGE)
  end

  local catalog = fonts.catalog()
  if verb == "list" then
    return list_fonts(ctx, catalog)
  end
  return fetch(ctx, catalog)
end

return M
