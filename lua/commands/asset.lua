-- commands/asset — the asset library (`kwik asset`, SPEC.md §23).
--
-- The console half of the editor's asset panel:
--
--   * `show`  — read `<book>/assets/model.lua` and print its sections, entries
--               and links (`lib.asset` parses the literal in an empty env);
--   * `list`  — scan `<book>/assets/` the way the editor's asset table does,
--               marking the linked and the unreferenced files;
--   * `check` — the read-only report: compare the model with the code and the
--               filesystem, exit 3 when anything is found;
--   * `link`  — bind an asset to a layer's class: write (or edit) the class
--               file, attach the class in the scene, and merge `model.lua`;
--   * `unlink` — the inverse: drop the link and clear the class property;
--   * `sync`  — reconcile `model.lua` with the code and the files (`--prune`
--               drops what nothing references).
--
-- The `--asset` shortcut on `layer add`/`layer set` (SPEC.md §23.6) reuses
-- `lib.asset`'s binding table and writer, so it and `link` cannot drift; the
-- page-level `link --class audio` form writes an audio component, the scene's
-- `components.audios.<type>` list and a `{ page = … }` link. `list`/`show`/`check`
-- never write; the writers are all-or-nothing across the selected pages and
-- `model.lua`.
--
-- This file is argv, presentation and exit codes only. The operations live in
-- `lib/asset_ops.lua`, which takes `(root, opts)` and returns the report printed
-- here (the same core the editor controller calls — docs/EDITOR.md §5), so the
-- `--json` document is the report itself and did not change when it moved.
--
-- Exit codes follow SPEC.md §23.7/§13: 9 not a project, 3 conflicts (`check`
-- findings included) and 1 usage.

local args = require("lib.args")
local asset = require("lib.asset")
local log = require("lib.log")
local ops = require("lib.asset_ops")
local html_lib = require("lib.asset_html")
local project = require("lib.project")

local M = {}

-- `check`'s summary lists the finding kinds in their canonical order, which the
-- report's `counts` (a tally keyed by kind) does not carry.
local KINDS = ops.KINDS

-- The verb's first positional is a verb only when it names one (SPEC.md §23.2);
-- `ls` → `list`, `doctor` → `check`, `use` → `link`.
local VERBS = {
  list = "list", ls = "list",
  show = "show",
  check = "check", doctor = "check",
  link = "link", use = "link",
  html = "html", page = "html", report = "html",
  unlink = "unlink",
  sync = "sync",
}

local function split(ctx)
  local first = ctx.positional[1]
  if first and VERBS[first] then
    return VERBS[first], ctx.positional[2], ctx.positional[3]
  end
  return "list", first, ctx.positional[2]
end

-- read_target(ctx, root, arg1, arg2) -> the parsed `(root, opts)` values of the
-- read verbs and `sync`
--
-- `--book` displaces the positional book, so the first positional is the folder
-- then (`kwik asset show --book asset videos`); `--folder` wins over it.
local function read_target(ctx, arg1, arg2)
  local book_flag = args.value(ctx, "book")
  local book_pos, folder_pos = arg1, arg2
  if book_flag then
    book_pos, folder_pos = nil, arg1
  end
  return {
    book = book_flag,
    book_positional = book_pos,
    folder = args.value(ctx, "folder") or folder_pos,
  }
end

-- link_labels(links) -> { "<page>/<layer>", …, "<page>" }
--
-- The links the report carries, as the model file spells them: a page-level link
-- has no `layers` (an empty list has no JSON form, so it is left out).
local function link_labels(links)
  local out = {}
  for _, link in ipairs(links or {}) do
    if not link.layers or #link.layers == 0 then
      out[#out + 1] = link.page
    else
      for _, name in ipairs(link.layers) do
        out[#out + 1] = link.page .. "/" .. name
      end
    end
  end
  return out
end

-- ---------------------------------------------------------------------------
-- list — the console assetTable (SPEC.md §23.3)
-- ---------------------------------------------------------------------------

local function list_assets(ctx, root, arg1, arg2)
  local target = read_target(ctx, arg1, arg2)
  target.page = args.value(ctx, "page")
  target.orphans = args.bool(ctx, "orphans")

  local report = ops.list(root, target)

  if args.bool(ctx, "json") then
    print(kwik.json_encode(report))
    return 0
  end

  if #report.folders == 0 then
    log.note("no assets under %s", asset.assets_dir(root, report.book))
    return 0
  end
  local linked = args.bool(ctx, "linked")
  for _, group in ipairs(report.folders) do
    log.step("%s", group.name)
    for _, entry in ipairs(group.files) do
      local suffix = entry.folder and " (folder)" or ""
      if linked then
        local labels = link_labels(entry.links)
        suffix = suffix .. (#labels > 0 and ("  " .. table.concat(labels, ", ")) or "  (unlinked)")
      end
      log.note("%s%s", entry.key, suffix)
    end
  end
  return 0
end

-- ---------------------------------------------------------------------------
-- html — one browsable page for the whole assets/ tree (§23.12)
-- ---------------------------------------------------------------------------

local function html_assets(ctx, root, arg1, arg2)
  local target = read_target(ctx, arg1, arg2)
  local book = target.book_positional or target.book
  if not book then
    -- `kwik asset html` with no book means the project's only/default book
    local scaffold = require("lib.scaffold")
    local resolved = scaffold.resolve_book(root, { flag = nil, positional = nil })
    book = resolved
  end
  if not book then
    log.failure(3, "cannot tell which book to catalogue", "pass --book <book>")
  end
  if not kwik.fs.is_dir(asset.assets_dir(root, book)) then
    log.failure(3, "book " .. book .. " has no assets/ in " .. root,
      "is it a book? `kwik book` lists the project's books")
  end

  local report, err = html_lib.build(root, {
    book = book,
    out = args.value(ctx, "out"),
    durations = not args.bool(ctx, "no-durations"),
  })
  if not report then
    log.failure(3, tostring(err))
  end

  if args.bool(ctx, "json") then
    print(kwik.json_encode(report))
    return 0
  end

  log.ok("%s", report.out)
  log.note("%d files · %s · %d images, %d video, %d audio, %d sidecars",
    report.files, string.format("%.1f MB", report.bytes / (1024 * 1024)),
    report.counts.image, report.counts.video, report.counts.audio, report.counts.sidecar)
  if not report.ffprobe then
    log.warn("ffprobe not found: durations omitted")
  end
  if #report.empty_pages > 0 then
    log.note("%d page folders hold no images", #report.empty_pages)
  end
  return 0
end

-- ---------------------------------------------------------------------------
-- show — model.lua (SPEC.md §23.3)
-- ---------------------------------------------------------------------------

local function show_assets(ctx, root, arg1, arg2)
  local report = ops.show(root, read_target(ctx, arg1, arg2))

  if args.bool(ctx, "json") then
    print(kwik.json_encode(report))
    return 0
  end

  if report.model == "missing" then
    log.warn("no %s; no asset is recorded yet", asset.model_path(root, report.book))
  end
  for _, section in ipairs(report.sections) do
    log.step("%s%s", section.name, section.linkable and "" or " (registry)")
    if #section.entries == 0 then
      log.note("  (empty)")
    end
    for _, entry in ipairs(section.entries) do
      -- the report's `key` is "" for an entry the model gives no name
      -- (lib.asset.key returns nil for it), which is `(no name)` in the text
      local key = entry.key ~= "" and entry.key or "(no name)"
      local labels = link_labels(entry.links)
      log.note("%-44s %s  %s%s", key, entry.exists and "present" or "missing",
        #labels > 0 and ("links: " .. table.concat(labels, ", ")) or "links: none",
        entry.sheetInfo and ("  sheetInfo=" .. entry.sheetInfo) or "")
    end
  end
  return 0
end

-- ---------------------------------------------------------------------------
-- check — the read-only health report (SPEC.md §23.3)
-- ---------------------------------------------------------------------------

local function check_assets(ctx, root, arg1, arg2)
  local report = ops.check(root, read_target(ctx, arg1, arg2))
  local code = report.clean and 0 or 3

  if args.bool(ctx, "json") then
    print(kwik.json_encode(report))
    return code
  end

  log.step("checking %s", asset.model_path(root, report.book))
  if report.editorCanWriteModel then
    log.warn("the editor can still write model.lua: set env.props.assetModelWrite = false (SPEC.md §23.10)")
  end
  if report.clean then
    log.ok("model.lua is consistent with the code and the files")
  else
    for _, f in ipairs(report.findings) do
      log.fail("%-10s %s", f.kind, f.message)
    end
    local parts = {}
    for _, kind in ipairs(KINDS) do
      if report.counts[kind] > 0 then
        parts[#parts + 1] = report.counts[kind] .. " " .. kind
      end
    end
    log.note("%d finding(s): %s", #report.findings, table.concat(parts, ", "))
  end
  return code
end

-- ---------------------------------------------------------------------------
-- link / unlink — the writers (SPEC.md §23.4–§23.5)
-- ---------------------------------------------------------------------------

-- plan(report) — the dry-run write plan
--
-- The operations never print, so a `--dry-run` shows the files it would have
-- written from the report's `wrote`.
local function plan(report)
  if not report.dryRun then
    return
  end
  for _, path in ipairs(report.wrote) do
    log.note("would write %s", path)
  end
end

local function link_asset(ctx, root, arg1, arg2)
  local report = ops.link(root, {
    book = args.value(ctx, "book"),
    asset = arg1,
    layer = arg2,
    class = args.value(ctx, "class"),
    folder = args.value(ctx, "folder"),
    page = args.value(ctx, "page"),
    pages = args.list(ctx, "pages"),
    type = args.value(ctx, "type"),
    no_attach = args.bool(ctx, "no-attach"),
    dry_run = args.bool(ctx, "dry-run"),
  })

  if args.bool(ctx, "json") then
    print(kwik.json_encode(report))
    return 0
  end
  plan(report)

  -- `--class audio` is the page-level component: its report has no layer
  if report.class == "audio" then
    log.step("%s %s → audio/%s", report.dryRun and "would link" or "linking",
      report.asset, report.pages[1].type)
    for _, r in ipairs(report.pages) do
      log.note("%s  %s", r.page, r.file)
    end
    log.ok("%s %s", report.dryRun and "planned" or "linked", report.asset)
    return 0
  end

  log.step("%s %s → %s", report.dryRun and "would link" or "linking",
    report.asset, report.class)
  for _, r in ipairs(report.pages) do
    log.note("%s/%s  %s%s", r.page, r.layer, r.file, r.generated and "  (generated)" or "")
  end
  log.ok("%s %s on %d page(s)", report.dryRun and "planned" or "linked",
    report.asset, #report.pages)
  return 0
end

local function unlink_asset(ctx, root, arg1, arg2)
  local report = ops.unlink(root, {
    book = args.value(ctx, "book"),
    asset = arg1,
    layer = arg2,
    class = args.value(ctx, "class"),
    folder = args.value(ctx, "folder"),
    page = args.value(ctx, "page"),
    pages = args.list(ctx, "pages"),
    type = args.value(ctx, "type"),
    dry_run = args.bool(ctx, "dry-run"),
  })

  if args.bool(ctx, "json") then
    print(kwik.json_encode(report))
    return 0
  end
  plan(report)

  log.step("%s %s ← %s", report.dryRun and "would unlink" or "unlinking",
    report.asset, report.class)
  for _, r in ipairs(report.pages) do
    log.note("%s/%s", r.page, r.layer or "-")
  end
  log.ok("%s %s", report.dryRun and "planned" or "unlinked", report.asset)
  return 0
end

-- ---------------------------------------------------------------------------
-- sync — reconcile model.lua with the code and the files (SPEC.md §23.5)
-- ---------------------------------------------------------------------------

local function sync_assets(ctx, root, arg1, arg2)
  local target = read_target(ctx, arg1, arg2)
  target.prune = args.bool(ctx, "prune")
  target.dry_run = args.bool(ctx, "dry-run")

  local report = ops.sync(root, target)
  local dry = report.dryRun
  -- a broken entry the code does not back is a conflict until `--prune` repairs it
  local code = (#report.broken > 0 and not report.prune) and 3 or 0

  if args.bool(ctx, "json") then
    print(kwik.json_encode(report))
    return code
  end

  log.step("%s %s", dry and "would sync" or "syncing", report.model)
  log.note("%d link(s) already recorded", report.linked)
  for _, item in ipairs(report.missing) do
    log.note("%s %s/%s%s%s", dry and "would add" or "added", item.section, item.key,
      item.layer and ("  (" .. item.page .. "/" .. item.layer .. ")") or ("  (" .. item.page .. ")"),
      "")
  end
  for _, item in ipairs(report.broken) do
    log.fail("broken   %s", item.message)
  end
  for _, item in ipairs(report.stale) do
    log.warn("stale    %s", item.message)
  end
  for name, count in pairs(report.registry) do
    log.note("registry %s: %d file(s)", name, count)
  end
  if report.prune then
    -- a stale entry carries no `page`; a stale link always names the page it is on
    local entries, links = 0, 0
    for _, item in ipairs(report.stale) do
      if item.page then
        links = links + 1
      else
        entries = entries + 1
      end
    end
    log.note("pruned %d broken, %d stale entry/ies, %d stale link(s)",
      #report.broken, entries, links)
  elseif #report.stale > 0 then
    log.note("pass --prune to drop what nothing references")
  end
  log.ok("%s model.lua", dry and "planned" or "synced")
  return code
end

-- ---------------------------------------------------------------------------

function M.run(ctx)
  local root = args.value(ctx, "project", ".")
  project.require_project(root)

  local verb, arg1, arg2 = split(ctx)
  if verb == "link" then
    return link_asset(ctx, root, arg1, arg2)
  end
  if verb == "unlink" then
    return unlink_asset(ctx, root, arg1, arg2)
  end
  if verb == "html" then
    return html_assets(ctx, root, arg1, arg2)
  end
  if verb == "show" then
    return show_assets(ctx, root, arg1, arg2)
  end
  if verb == "check" then
    return check_assets(ctx, root, arg1, arg2)
  end
  if verb == "sync" then
    return sync_assets(ctx, root, arg1, arg2)
  end
  return list_assets(ctx, root, arg1, arg2)
end

return M
