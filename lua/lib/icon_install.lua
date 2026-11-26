-- lib.icon_install — the `kwik icon install` copy table (SPEC.md §29.5).
--
-- The generated tree under `Photoshop/icon/` is an artist's folder; Solar2D
-- reads its icons from specific paths. This module maps one to the other and
-- keeps the mapping as data, so `--dry-run`, the text report and the copy loop
-- cannot disagree.
--
-- Files are compared by sha256 (`kwik.fs.sha256`), so a re-run that changes
-- nothing reports `current` and writes nothing; a differing file is a
-- `conflict` until `--force`. `values.xml` is the one text file: it is patched
-- at the `ic_launcher_background` colour only, because a project may have added
-- other resources to it.

local M = {}

-- iOS: everything in ios/ is an asset-catalog member.
local IOS_DIR = "Solar2D/Images.xcassets/AppIcon.appiconset"

-- Android: res/ holds the mipmap folders, the adaptive-icon XML and values/.
local ANDROID_DIR = "Solar2D/AndroidResources/res"

-- ---------------------------------------------------------------------------
-- the table
-- ---------------------------------------------------------------------------

-- route(rel) -> {from, to, action} for one generated file, or nil to skip
--
-- `action` is filled by `plan` (it depends on the disk); the routing does not.
local function route(rel)
  local from = rel
  local to

  if rel:match("^ios/") then
    to = IOS_DIR .. "/" .. rel:sub(5)
  elseif rel:match("^android/mipmap%-[%w%-]+/") then
    to = ANDROID_DIR .. "/" .. rel:sub(9)
  elseif rel == "android/mipmap-anydpi-v26/ic_launcher.xml" then
    to = ANDROID_DIR .. "/mipmap-anydpi-v26/ic_launcher.xml"
  elseif rel == "android/values/values.xml" then
    to = ANDROID_DIR .. "/values/values.xml"
  elseif rel == "splash/mySplashScreen.png" then
    to = "Solar2D/mySplashScreen.png"
  elseif rel:match("^launch/") then
    to = "Solar2D/" .. rel:sub(8)
  elseif rel == "desktop/Icon-osx.icns" or rel == "desktop/Icon-win32.ico" then
    to = "Solar2D/" .. rel:sub(9)
  end

  if not to then
    return nil
  end
  return { from = from, to = to }
end

-- plan(doc, dir, root) -> rows[{from, to, source, action}]
--
-- action: current (identical), new (target absent), update (identical policy,
-- differing bytes but safe to replace), conflict (differing bytes), patch
-- (values.xml colour).
function M.plan(doc, dir, root)
  local rows = {}
  for _, o in ipairs(doc.outputs) do
    local r = route(o.path)
    if r then
      local src = dir .. "/" .. r.from
      local dst = root .. "/" .. r.to
      local row = { from = r.from, to = r.to, source = src, target = dst }

      if kwik.fs.is_file(src) and kwik.fs.is_file(dst) then
        if r.from == "android/values/values.xml" then
          -- The colour is the CLI's; another colour is somebody else's choice
          -- and needs --force, so a build cannot change the launcher's
          -- background colour by surprise.
          row.action = M.values_changed(src, dst) and "conflict" or "current"
        else
          local a = kwik.fs.sha256(src)
          local b = kwik.fs.sha256(dst)
          row.action = (a and b and a.sha256 == b.sha256) and "current" or "conflict"
        end
      elseif kwik.fs.is_file(src) then
        row.action = "new"
      else
        row.action = "missing-source"
      end
      rows[#rows + 1] = row
    end
  end
  return rows
end

-- values_changed(src, dst) -> true when the background colour differs
--
-- Only that one colour is the CLI's; any other difference in the file is the
-- project's and is preserved (see `patch_values`).
function M.values_changed(src, dst)
  local want = M.read_color(src)
  local have = M.read_color(dst)
  if not want then
    return false
  end
  return want ~= have
end

function M.read_color(path)
  local data = kwik.fs.read(path)
  if not data then
    return nil
  end
  return data:match('<color%s+name="ic_launcher_background"%s*>([^<]*)</color>')
end

-- patch_values(text, color) -> new text
--
-- Replaces the existing `ic_launcher_background` entry, appends one when the
-- file has none, and leaves every other byte alone.
function M.patch_values(text, color)
  local entry = '<color name="ic_launcher_background">' .. color .. "</color>"
  local replaced, n = text:gsub('<color%s+name="ic_launcher_background"%s*>[^<]*</color>', entry)
  if n > 0 then
    return replaced
  end
  if text:match("</resources>") then
    return (text:gsub("</resources>", "    " .. entry .. "\n</resources>"))
  end
  return text .. "\n" .. entry .. "\n"
end

-- apply(rows, force) -> installed, skipped
function M.apply(rows, force)
  local installed, skipped = 0, 0
  for _, row in ipairs(rows) do
    if row.action == "current" or row.action == "missing-source" then
      skipped = skipped + 1
    elseif row.action == "conflict" and not force then
      skipped = skipped + 1
    elseif row.from == "android/values/values.xml" then
      local src = kwik.fs.read(row.source) or ""
      local color = M.read_color(row.source) or "#ffffff"
      local dst = kwik.fs.read(row.target)
      local text = dst and M.patch_values(dst, color) or src
      kwik.fs.write(row.target, text)
      installed = installed + 1
    else
      local data, err = kwik.fs.read(row.source)
      if data then
        kwik.fs.write(row.target, data)
        installed = installed + 1
      else
        skipped = skipped + 1
        row.error = tostring(err)
      end
    end
  end
  return installed, skipped
end

return M
