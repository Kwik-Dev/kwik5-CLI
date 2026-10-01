--- show_spec.lua
-- `kwik asset show` — reads `<book>/assets/model.lua` (SPEC.md §23.3, §23.11).
--
-- The assertion is against the fixture itself: `setUp` loads the model file the
-- way `lib.asset` does (an empty-environment `loadfile`) but derives the keys
-- independently, and every entry `show --json` reports must be one the file
-- holds — the same entry for entry, links included.

local S = require("asset_support")
local M = {}

S.suite(M)

local SECTIONS = {
  "audios", "syncs", "videos", "particles", "sprites", "www",
  "images", "thumbnails", "fonts",
}

-- load_model(path) -> the table literal, evaluated with no globals.
local function load_model(path)
  local chunk = loadfile(path)
  local env = setmetatable({}, {
    __index = function()
      return nil
    end,
  })
  setfenv(chunk, env)
  return chunk()
end

-- expected_keys() -> { "<section>|<key>" = true } straight from model.lua.
--
-- The key rule (SPEC.md §23.10) is re-derived here rather than imported, so a
-- bug in `lib.asset.key` cannot make the assertion pass by agreeing with itself.
local function expected_keys()
  local model = load_model(S.model_path())
  local out = {}
  for _, section in ipairs(SECTIONS) do
    for _, entry in ipairs(model[section] or {}) do
      local path = entry.path or ""
      local name = entry.name or ""
      local folder = path ~= "" and path:match("[^/]+$") == name
      local key
      if folder then
        key = path
      elseif path == "" then
        key = name
      else
        key = path .. "/" .. name
      end
      out[section .. "|" .. key] = true
    end
  end
  return out
end

-- ---------------------------------------------------------------------------

function M.test_json_is_the_model_entry_for_entry()
  S.reset()
  local code, obj = S.json({ "asset", "show", "--project", S.root })
  lunatest.assert_equal(0, code)
  lunatest.assert_equal(S.BOOK, obj.book)
  lunatest.assert_equal(9, #obj.sections)

  local expected = expected_keys()
  local actual, count = {}, 0
  for _, section in ipairs(obj.sections) do
    for _, entry in ipairs(section.entries) do
      actual[section.name .. "|" .. entry.key] = true
      count = count + 1
    end
  end

  lunatest.assert_equal(12, count)
  for key in pairs(expected) do
    lunatest.assert_true(actual[key] == true, "show dropped " .. key)
  end
  for key in pairs(actual) do
    lunatest.assert_true(expected[key] == true, "show invented " .. key)
  end

  lunatest.assert_equal(12, #S.keys(obj, "audios") + #S.keys(obj, "syncs")
    + #S.keys(obj, "videos") + #S.keys(obj, "particles") + #S.keys(obj, "sprites")
    + #S.keys(obj, "www") + #S.keys(obj, "images") + #S.keys(obj, "thumbnails")
    + #S.keys(obj, "fonts"))
end

function M.test_links_have_the_model_shape()
  S.reset()
  local _, obj = S.json({ "asset", "show", "--project", S.root })

  local function entry(section, key)
    for _, s in ipairs(obj.sections) do
      if s.name == section then
        for _, e in ipairs(s.entries) do
          if e.key == key then
            return e
          end
        end
      end
    end
  end

  -- a page-level link carries no `layers`; a layer link carries them
  local thunder = entry("audios", "audios/short/Thunder.wav")
  lunatest.assert_equal("audio", thunder.links[1].page)
  lunatest.assert_equal(nil, thunder.links[1].layers)

  local planet = entry("videos", "videos/kwikplanet.mp4")
  lunatest.assert_equal("video", planet.links[1].page)
  lunatest.assert_equal(2, #planet.links[1].layers)
  lunatest.assert_equal("rect_0", planet.links[1].layers[1])
  lunatest.assert_equal("ellipse_0", planet.links[1].layers[2])

  -- the folder asset and the sheetInfo sibling
  local seq = entry("videos", "videos/my_png_seq")
  lunatest.assert_equal(true, seq.folder)
  lunatest.assert_equal(true, seq.exists)

  local uma = entry("sprites", "sprites/uma.png")
  lunatest.assert_equal("sprites/uma.lua", uma.sheetInfo)

  -- a registry section is a plain file list: no links key at all
  local images = entry("images", "images/image/bg.png")
  lunatest.assert_equal(nil, images.links)
  lunatest.assert_equal(true, images.exists)
end

function M.test_the_folder_filter_and_the_text_output()
  S.reset()
  local _, obj = S.json({ "asset", "show", S.BOOK, "videos", "--project", S.root })
  lunatest.assert_equal(1, #obj.sections)
  lunatest.assert_equal("videos", obj.sections[1].name)
  lunatest.assert_equal(2, #obj.sections[1].entries)

  -- the editor's singular folder name reaches the section
  local _, one = S.json({ "asset", "show", S.BOOK, "sync", "--project", S.root })
  lunatest.assert_equal("syncs", one.sections[1].name)

  -- `--book` displaces the positional book, so the folder is the first positional
  local _, flagged = S.json({ "asset", "show", "--book", S.BOOK, "videos", "--project", S.root })
  lunatest.assert_equal("videos", flagged.sections[1].name)

  lunatest.assert_equal(0, S.cmd("show", S.BOOK, "sync"))
  lunatest.assert_equal(0, S.cmd("show"))
end

function M.test_show_missing_model_still_reports()
  S.reset()
  S.rm(S.model_path())
  local code, obj = S.json({ "asset", "show", "--project", S.root })
  lunatest.assert_equal(0, code)
  lunatest.assert_equal("missing", obj.model)
  lunatest.assert_equal(0, #obj.sections)
end

function M.test_show_never_writes()
  S.reset()
  local before = S.read(S.model_path())
  S.cmd("show")
  S.json({ "asset", "show", "--project", S.root })
  S.cmd("list")
  S.cmd("check")
  lunatest.assert_equal(before, S.read(S.model_path()))
end

return M
