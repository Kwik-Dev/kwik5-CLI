--- list_spec.lua
-- `kwik asset list` — the filesystem scan (SPEC.md §23.3, §23.7).
--
-- The scan, not `model.lua`, decides what exists; `--orphans` is the set of
-- files no entry records. The reference book's `assets/` holds the media for
-- nine pages, the `sprites/uma.lua` sheetInfo sibling, the `particles/` emitter
-- and texture, and one png sequence.

local S = require("asset_support")
local M = {}

S.suite(M)

-- The files no model entry records (SPEC.md §23.11): the sync script beside its
-- mp3, the web page's stylesheet and image, and the particle texture.
local ORPHANS = {
  "audios/sync/alphabet.txt",
  "particles/air_stars.png",
  "www/pages/app/1.jpg",
  "www/pages/app/style.css",
}

function M.test_scan_lists_the_files_and_flags_the_folder_asset()
  S.reset()
  local code, obj = S.json({ "asset", "list", "--project", S.root })
  lunatest.assert_equal(0, code)

  local files = S.files(obj)
  -- a few representative files, each in its own grouping
  for _, key in ipairs({
    "audios/short/Thunder.wav",
    "audios/long/Gentle-Rain.mp3",
    "audios/sync/alphabet.mp3",
    "videos/kwikplanet.mp4",
    "particles/air_stars.json",
    "sprites/uma.png",
    "www/pages/app/index.html",
    "images/image/bg.png",
    "thumbnails/landscape.png",
    "thumbnails/portrait.png",
    "fonts/Roboto-Regular.ttf",
  }) do
    lunatest.assert_true(files[key] ~= nil, "the scan dropped " .. key)
  end

  -- `videos/my_png_seq/` is the `video_png` folder asset, and its frames are
  -- not listed beside it
  lunatest.assert_equal(true, files["videos/my_png_seq"].folder)
  lunatest.assert_equal(nil, files["videos/my_png_seq/img0001.png"])

  -- `particles/` is the exception: the emitter `.json` survives the scan
  lunatest.assert_true(files["particles/air_stars.json"] ~= nil)

  -- `*.lua` is skipped outside `particles/`, so the sheetInfo sibling is absent
  lunatest.assert_equal(nil, files["sprites/uma.lua"])

  -- the media the model records is marked as recorded; the rest is not
  lunatest.assert_equal(true, files["videos/kwikplanet.mp4"].model)
  lunatest.assert_equal(false, files["particles/air_stars.png"].model)
end

function M.test_orphans_are_exactly_the_unreferenced_files()
  S.reset()
  local code, obj = S.json({ "asset", "list", "--orphans", "--project", S.root })
  lunatest.assert_equal(0, code)

  local actual, count = {}, 0
  for key in pairs(S.files(obj)) do
    actual[#actual + 1] = key
    count = count + 1
  end
  table.sort(actual)

  lunatest.assert_equal(#ORPHANS, count)
  lunatest.assert_equal(table.concat(ORPHANS, ","), table.concat(actual, ","))
end

function M.test_the_folder_filter_restricts_the_scan()
  S.reset()
  local _, obj = S.json({ "asset", "list", S.BOOK, "videos", "--project", S.root })
  local files = S.files(obj)
  for key in pairs(files) do
    lunatest.assert_true(key:sub(1, 7) == "videos/", "videos scan leaked " .. key)
  end
  lunatest.assert_true(files["videos/my_png_seq"] ~= nil)

  -- the editor's `sync` folder is `audios/sync`
  local _, sync = S.json({ "asset", "list", S.BOOK, "sync", "--project", S.root })
  local sync_files = S.files(sync)
  lunatest.assert_true(sync_files["audios/sync/alphabet.mp3"] ~= nil)
  lunatest.assert_true(sync_files["audios/short/Thunder.wav"] == nil)
end

function M.test_page_filter_shows_the_images_folder_and_the_pages_assets()
  S.reset()
  local _, obj = S.json({ "asset", "list", "--page", "image", "--project", S.root })
  local files = S.files(obj)
  lunatest.assert_true(files["images/image/bg.png"] ~= nil)

  local _, audio = S.json({ "asset", "list", "--page", "audio", "--project", S.root })
  local audio_files = S.files(audio)
  lunatest.assert_true(audio_files["audios/short/Thunder.wav"] ~= nil)
  lunatest.assert_true(audio_files["videos/kwikplanet.mp4"] == nil)
end

function M.test_linked_and_bare_run_clean()
  S.reset()
  lunatest.assert_equal(0, S.cmd("list", "--linked"))
  lunatest.assert_equal(0, S.cmd("list", "--orphans", "--linked"))
  -- bare `asset` is `list`
  lunatest.assert_equal(0, S.cmd())
end

function M.test_list_never_writes()
  S.reset()
  local before = S.read(S.model_path())
  S.cmd("list")
  S.json({ "asset", "list", "--orphans", "--project", S.root })
  lunatest.assert_equal(before, S.read(S.model_path()))
end

return M
