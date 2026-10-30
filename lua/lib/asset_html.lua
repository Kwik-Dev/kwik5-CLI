-- lib.asset_html — one browsable page for a book's `assets/` tree.
--
-- Why this exists: a design book is judged by its assets before its pages — a
-- sheet that is not 1280x960, a PNG with one colour, a video whose duration is
-- 0.2 s, an ambience loop that is not 20 s. Reading `ls` cannot show any of
-- that, and the Simulator shows one page at a time. This turns the tree into a
-- single HTML page: every image with its dimensions and colour count, every
-- video and audio file with its ffprobe duration, grouped by kind and by page.
--
-- Paths in the output are relative (`assets/…`), so the page opens from the
-- file system with no server, and nothing is embedded — the tree is tens of
-- megabytes and a base64 copy would be both slow and stale after the next
-- build. What is recorded instead is exactly what a reviewer needs to notice a
-- wrong asset.
--
-- `build(root, opts)` returns the report; the command prints it. Nothing here
-- prints, so the editor could call it later (docs/EDITOR.md §5).

local asset = require("lib.asset")
local shell = require("lib.shell")

local M = {}

local IMAGE_EXT = { png = true, jpg = true, jpeg = true, gif = true, webp = true }
local VIDEO_EXT = { mp4 = true, mov = true, m4v = true }
local AUDIO_EXT = { mp3 = true, wav = true, ogg = true, m4a = true }
local SIDECAR_EXT = { lua = true, json = true, yaml = true, yml = true, md5 = true, txt = true, plist = true, csv = true }

local function ext_of(name)
  return (name:match("%.([%w]+)$") or ""):lower()
end

-- esc keeps a file name from breaking the page; captions quote paths verbatim.
local function esc(s)
  s = tostring(s or "")
  s = s:gsub("&", "&amp;")
  s = s:gsub("<", "&lt;")
  s = s:gsub(">", "&gt;")
  s = s:gsub('"', "&quot;")
  return s
end

local function human(n)
  n = tonumber(n) or 0
  if n < 1024 then return string.format("%d B", n) end
  if n < 1024 * 1024 then return string.format("%.1f KB", n / 1024) end
  if n < 1024 * 1024 * 1024 then return string.format("%.1f MB", n / (1024 * 1024)) end
  return string.format("%.2f GB", n / (1024 * 1024 * 1024))
end

-- walk(abs, rel, out) collects `{ path, abs, name, ext, bytes }` depth-first.
local function walk(abs, rel, out)
  local entries = kwik.fs.list(abs)
  if not entries then return end
  local names = {}
  for _, name in ipairs(entries) do
    if name:sub(1, 1) ~= "." then names[#names + 1] = name end
  end
  table.sort(names)
  for _, name in ipairs(names) do
    local child_abs = abs .. "/" .. name
    local child_rel = rel .. "/" .. name
    local st = kwik.fs.stat(child_abs)
    if st and st.dir then
      walk(child_abs, child_rel, out)
    elseif st then
      out[#out + 1] = {
        path = child_rel, abs = child_abs, name = name,
        ext = ext_of(name), bytes = st.bytes,
      }
    end
  end
end

-- duration_of(path) -> seconds | nil, using ffprobe when it is installed.
-- A missing ffprobe is not an error: the page simply omits the durations.
local function duration_of(path, have_ffprobe)
  if not have_ffprobe then return nil end
  local code, out = shell.run(string.format(
    "ffprobe -v error -show_entries format=duration -of csv=p=0 %s", shell.quote(path)))
  if code ~= 0 then return nil end
  return tonumber((out or ""):match("([%d%.]+)"))
end

local function card(entry)
  local dims = "?"
  if entry.width then dims = string.format("%d×%d", entry.width, entry.height) end
  local meta = { dims, human(entry.bytes) }
  if entry.colours then
    meta[#meta + 1] = string.format("%d colour%s", entry.colours, entry.colours == 1 and "" or "s")
  end
  local class = "card"
  if entry.colours == 1 then class = "card flat" end
  return string.format([[
    <figure class="%s">
      <a href="%s" target="_blank"><img loading="lazy" src="%s" alt="%s"></a>
      <figcaption><code>%s</code><span class="meta">%s</span><span class="path">%s/</span></figcaption>
    </figure>]], class, esc(entry.path), esc(entry.path), esc(entry.name), esc(entry.name),
    table.concat(meta, " · "), esc((entry.path:match("^(.*)/[^/]+$") or "")))
end

local function section(id, title, count, body, note)
  local out = { string.format('<section id="%s"><h2>%s<span class="count">%s</span></h2>', id, title, count) }
  if note then out[#out + 1] = string.format('<p class="note">%s</p>', note) end
  out[#out + 1] = body
  out[#out + 1] = "</section>"
  return table.concat(out, "\n")
end

-- build(root, opts) -> report
--
-- opts: book (required), out (optional path), durations (default true)
function M.build(root, opts)
  local book = opts.book
  local assets = asset.assets_dir(root, book)
  local local_root = root .. "/Solar2D/App/" .. book

  local files = {}
  walk(assets, "assets", files)

  local have_ffprobe = false
  if opts.durations ~= false then
    have_ffprobe = shell.which("ffprobe")
  end

  local groups = { image = {}, video = {}, audio = {}, sidecar = {}, other = {} }
  local by_dir = {}

  for _, f in ipairs(files) do
    if IMAGE_EXT[f.ext] then
      f.kind = "image"
      local info = kwik.image.info(f.abs)
      if info then
        f.width, f.height, f.colours = info.width, info.height, info.colours
      end
    elseif VIDEO_EXT[f.ext] then
      f.kind = "video"
      f.duration = duration_of(f.abs, have_ffprobe)
    elseif AUDIO_EXT[f.ext] then
      f.kind = "audio"
      f.duration = duration_of(f.abs, have_ffprobe)
    elseif SIDECAR_EXT[f.ext] then
      f.kind = "sidecar"
    else
      f.kind = "other"
    end
    groups[f.kind][#groups[f.kind] + 1] = f
    if f.kind == "image" then
      local dir = f.path:match("^(.*)/[^/]+$") or ""
      by_dir[dir] = by_dir[dir] or {}
      table.insert(by_dir[dir], f)
    end
  end

  local excluded = { ["assets/images/shared"] = true, ["assets/sprites"] = true,
                     ["assets/thumbnails"] = true, ["assets/videos/design_seq"] = true }
  local page_dirs = {}
  for dir, _ in pairs(by_dir) do
    if not excluded[dir] then page_dirs[#page_dirs + 1] = dir end
  end
  table.sort(page_dirs)

  -- cards(list, class) always returns a wrapping grid: a bare run of <figure>
  -- elements stacks one per row, which is not a catalogue.
  local function cards(list, class)
    local out = {}
    for _, e in ipairs(list) do out[#out + 1] = card(e) end
    return string.format('<div class="%s">%s</div>', class or "grid", table.concat(out, "\n"))
  end

  local total = 0
  for _, f in ipairs(files) do total = total + f.bytes end

  -- sprites -------------------------------------------------------------
  local sprites, sprite_side = {}, {}
  for _, f in ipairs(groups.image) do
    if f.path:sub(1, 15) == "assets/sprites/" then sprites[#sprites + 1] = f end
  end
  for _, f in ipairs(groups.sidecar) do
    if f.path:sub(1, 15) == "assets/sprites/" then sprite_side[#sprite_side + 1] = f end
  end
  local sprite_body = cards(sprites, "grid wide")
  if #sprite_side > 0 then
    local rows = {}
    for _, f in ipairs(sprite_side) do
      rows[#rows + 1] = string.format("<tr><td><code>%s</code></td><td class='n'>%s</td></tr>",
        esc(f.name), human(f.bytes))
    end
    sprite_body = sprite_body .. '<h3>Sidecars</h3><table class="files"><tr><th>file</th><th>size</th></tr>'
      .. table.concat(rows, "") .. "</table>"
  end

  -- video ---------------------------------------------------------------
  local video_body = {}
  for _, f in ipairs(groups.video) do
    local dur = f.duration and string.format("%.3f s", f.duration) or "?"
    video_body[#video_body + 1] = string.format([[
    <figure class="card wide"><video controls preload="metadata" src="%s"></video>
      <figcaption><code>%s</code><span class="meta">%s · %s</span></figcaption></figure>]],
      esc(f.path), esc(f.name), dur, human(f.bytes))
  end
  local seq = {}
  for _, f in ipairs(groups.image) do
    if f.path:sub(1, 25) == "assets/videos/design_seq/" then seq[#seq + 1] = f end
  end
  if #seq > 0 then
    video_body[#video_body + 1] = string.format('<h3>design_seq — %d PNG frames</h3>%s',
      #seq, cards(seq, "grid small"))
  end

  -- audio ---------------------------------------------------------------
  local audio_rows = { '<table class="files"><tr><th>file</th><th>duration</th><th>size</th><th>play</th></tr>' }
  for _, f in ipairs(groups.audio) do
    local dur = f.duration and string.format("%.3f s", f.duration) or "?"
    audio_rows[#audio_rows + 1] = string.format(
      '<tr><td><code>%s</code></td><td class="n">%s</td><td class="n">%s</td>'
      .. '<td><audio controls preload="none" src="%s"></audio></td></tr>',
      esc(f.path:gsub("^assets/", "")), dur, human(f.bytes), esc(f.path))
  end
  audio_rows[#audio_rows + 1] = "</table>"

  -- thumbnails / shared / pages ----------------------------------------
  local thumbs, shared = {}, {}
  for _, f in ipairs(groups.image) do
    if f.path:sub(1, 18) == "assets/thumbnails/" then thumbs[#thumbs + 1] = f end
    if f.path:sub(1, 21) == "assets/images/shared/" then shared[#shared + 1] = f end
  end

  local pages_body = {}
  local empty_pages = {}
  for _, dir in ipairs(page_dirs) do
    local page = dir:match("([^/]+)$")
    pages_body[#pages_body + 1] = string.format('<h3 id="page-%s">%s<span class="count">%d</span></h3>%s',
      esc(page), esc(page), #by_dir[dir], cards(by_dir[dir]))
  end
  -- page folders that exist but hold no images (shape/text-only pages)
  local images_root = assets .. "/images"
  if kwik.fs.is_dir(images_root) then
    local names = kwik.fs.list(images_root) or {}
    table.sort(names)
    for _, name in ipairs(names) do
      local dir = "assets/images/" .. name
      local is_page = not excluded[dir]
      if is_page and not by_dir[dir] then empty_pages[#empty_pages + 1] = name end
    end
  end
  if #empty_pages > 0 then
    local quoted = {}
    for _, name in ipairs(empty_pages) do quoted[#quoted + 1] = "<code>" .. esc(name) .. "</code>" end
    pages_body[#pages_body + 1] = '<p class="note warn">Page folders with no images at all: '
      .. table.concat(quoted, ", ")
      .. " — these pages draw no image layers (or their assets live under <code>sprites/</code> or <code>videos/</code>).</p>"
  end

  -- sidecars ------------------------------------------------------------
  local side_rows = { '<table class="files"><tr><th>file</th><th>size</th></tr>' }
  for _, f in ipairs(groups.sidecar) do
    side_rows[#side_rows + 1] = string.format("<tr><td><code>%s</code></td><td class='n'>%s</td></tr>",
      esc(f.path:gsub("^assets/", "")), human(f.bytes))
  end
  for _, f in ipairs(groups.other) do
    side_rows[#side_rows + 1] = string.format("<tr><td><code>%s</code></td><td class='n'>%s</td></tr>",
      esc(f.path:gsub("^assets/", "")), human(f.bytes))
  end
  side_rows[#side_rows + 1] = "</table>"

  local function sum(list)
    local n = 0
    for _, f in ipairs(list) do n = n + f.bytes end
    return n
  end

  local page_image_count = 0
  for _, dir in ipairs(page_dirs) do page_image_count = page_image_count + #by_dir[dir] end

  local out_path = opts.out or (local_root .. "/DESIGN-BOOK-ASSET.html")

  local nav = [[
    <nav>
      <a href="#summary">Summary</a><a href="#sprites">Spritesheets</a><a href="#video">Video</a>
      <a href="#audio">Audio</a><a href="#thumbs">Thumbnails</a><a href="#shared">Shared</a>
      <a href="#pages">Page images</a><a href="#sidecars">Sidecars</a>
    </nav>]]

  local css = [[
  :root { --ink:#1d2024; --dim:#6b7280; --line:#e3e6ea; --bg:#fbfbfa; --card:#fff; }
  * { box-sizing:border-box; }
  body { margin:0; background:var(--bg); color:var(--ink);
    font:15px/1.55 -apple-system,BlinkMacSystemFont,"Helvetica Neue",Arial,sans-serif; }
  .wrap { max-width:1240px; margin:0 auto; padding:48px 28px 96px; }
  header { border-bottom:2px solid var(--ink); padding-bottom:22px; }
  .kicker { font-size:12px; letter-spacing:.16em; text-transform:uppercase; color:var(--dim); font-weight:600; }
  h1 { font-size:38px; letter-spacing:-.02em; margin:10px 0 6px; }
  .sub { color:#3f4650; max-width:80ch; }
  nav { display:flex; flex-wrap:wrap; gap:6px 14px; margin:18px 0 8px; font-size:13px; }
  nav a { color:#2a6f8f; text-decoration:none; border-bottom:1px solid transparent; }
  nav a:hover { border-color:#2a6f8f; }
  h2 { font-size:13px; letter-spacing:.14em; text-transform:uppercase; color:var(--dim);
    margin:52px 0 8px; padding-bottom:8px; border-bottom:1px solid var(--line);
    display:flex; justify-content:space-between; align-items:baseline; }
  h2 .count, h3 .count { font-size:12px; color:var(--dim); letter-spacing:0; }
  h3 { font-size:15px; margin:26px 0 10px; display:flex; gap:8px; align-items:baseline; }
  h3 .count { font-weight:400; }
  .grid { display:grid; grid-template-columns:repeat(auto-fill,minmax(180px,1fr)); gap:14px; }
  .grid.small { grid-template-columns:repeat(auto-fill,minmax(148px,1fr)); }
  .grid.wide { grid-template-columns:repeat(auto-fill,minmax(320px,1fr)); }
  .card { margin:0; background:var(--card); border:1px solid var(--line); border-radius:10px; overflow:hidden; }
  .card img { display:block; width:100%; height:150px; object-fit:contain;
    background:repeating-conic-gradient(#f2f3f5 0% 25%, #fff 0% 50%) 50% / 14px 14px; }
  .grid.small .card img { height:132px; }
  .grid.wide .card img { height:280px; }
  .card.wide { max-width:720px; }
  .card.wide video { display:block; width:100%; background:#000; }
  .card.flat img { background:#000; }
  .card.flat { border-color:#c43a3a; }
  figcaption { padding:8px 10px 10px; font-size:12px; display:flex; flex-direction:column; gap:2px; }
  figcaption code { font:12px/1.4 ui-monospace,SFMono-Regular,Menlo,monospace; overflow-wrap:anywhere; }
  .meta { color:var(--dim); }
  .path { color:#9aa2ab; font-size:11px; overflow-wrap:anywhere; }
  table.files { width:100%; border-collapse:collapse; font-size:13px; }
  table.files th { text-align:left; font-size:11px; letter-spacing:.08em; text-transform:uppercase;
    color:var(--dim); border-bottom:2px solid var(--line); padding:6px 8px; }
  table.files td { padding:5px 8px; border-bottom:1px solid var(--line); }
  table.files td.n, td.n { text-align:right; font-variant-numeric:tabular-nums; white-space:nowrap; }
  table.files audio { height:28px; }
  .note { color:var(--dim); font-size:13px; max-width:100ch; }
  .note.warn { border-left:3px solid #c43a3a; padding-left:12px; }
  .summary { display:grid; grid-template-columns:1fr auto auto; max-width:520px; font-size:13.5px; }
  .summary div { padding:5px 8px; border-bottom:1px solid var(--line); }
  .summary div:nth-child(3n+2), .summary div:nth-child(3n) {
    text-align:right; font-variant-numeric:tabular-nums; }
]]

  local html = table.concat({
    string.format([[
<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<title>%s — assets</title>
<style>%s</style></head>
<body><div class="wrap">
<header>
  <div class="kicker">Design book · asset catalogue</div>
  <h1>%s — assets</h1>
  <p class="sub">Everything under <code>Solar2D/App/%s/assets</code>, by kind and by page. Paths are
  relative, so this page works straight from the file system. Nothing is embedded: a base64 copy
  would be slow and would go stale on the next build.</p>
</header>
%s
]], esc(book), css, esc(book), esc(book), nav),

    section("summary", "Summary", string.format("%d files · %s", #files, human(total)), string.format([[
<div class="summary">
  <div>images</div><div>%d</div><div>%s</div>
  <div>videos</div><div>%d</div><div>%s</div>
  <div>audio</div><div>%d</div><div>%s</div>
  <div>sidecars</div><div>%d</div><div>%s</div>
  <div>other</div><div>%d</div><div>%s</div>
</div>
<p class="note">A red border means the PNG has a <strong>single colour</strong> — almost always a failed
render rather than art. Sprite sheets, page images and thumbnails are separated below so a wrong one is
easy to spot.</p>]],
      #groups.image, human(sum(groups.image)), #groups.video, human(sum(groups.video)),
      #groups.audio, human(sum(groups.audio)), #groups.sidecar, human(sum(groups.sidecar)),
      #groups.other, human(sum(groups.other)))),

    section("sprites", "Spritesheets", string.format("%d sheets", #sprites), sprite_body,
      "Loaded by the <code>sprite</code>, <code>sprite_texturepacker</code> and <code>sprite_animate</code> pages, "
      .. "each with its own metadata file (uniform grid / TexturePacker JSON / Animate JSON)."),

    section("video", "Video", string.format("%d files · %d frames", #groups.video, #seq),
      table.concat(video_body, "\n"),
      "The <code>video</code> page plays the mp4 through the native player; the <code>video_png</code> page "
      .. "walks the PNG sequence with a scripted frame player."),

    section("audio", "Audio", string.format("%d files", #groups.audio), table.concat(audio_rows, "\n"),
      have_ffprobe and "Durations are from ffprobe, not from the manifest."
        or "ffprobe is not installed, so durations are omitted."),

    section("thumbs", "Thumbnails", string.format("%d files", #thumbs), cards(thumbs),
      "What the navigation pages are supposed to show, one per page."),

    section("shared", "Shared images", string.format("%d files", #shared), cards(shared),
      "Reused by every page: the specimen card and its background, one digest for the whole book."),

    section("pages", "Page images",
      string.format("%d files across %d pages", page_image_count, #page_dirs),
      table.concat(pages_body, "\n")),

    section("sidecars", "Sidecars and other files",
      string.format("%d files", #groups.sidecar + #groups.other), table.concat(side_rows, "\n"),
      "Metadata the layers and the build read: sprite frame tables, the asset registry, checksums."),

    '<p class="note" style="margin-top:40px">Generated by <code>kwik asset html</code> — re-run it after a '
    .. "build to refresh sizes, dimensions and durations.</p>\n</div></body></html>",
  }, "")

  kwik.fs.mkdir((out_path:match("^(.*)/[^/]+$") or "."))
  local wrote, err = kwik.fs.write(out_path, html)
  if not wrote then
    return nil, string.format("cannot write %s: %s", out_path, tostring(err))
  end

  return {
    book = book,
    out = out_path,
    files = #files,
    bytes = total,
    counts = {
      image = #groups.image, video = #groups.video, audio = #groups.audio,
      sidecar = #groups.sidecar, other = #groups.other,
    },
    ffprobe = have_ffprobe,
    empty_pages = empty_pages,
    pages = page_dirs,
  }
end

return M
