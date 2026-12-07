-- lib.icons — the icon catalog, the generation plan and its manifest
-- (`kwik icon`, SPEC.md §29, docs/ICONS.md).
--
-- The catalog lives HERE, in Lua, not in the bundled Python: `kwik icon` builds
-- the complete list of output files (path, size, which PSD layer, which mask,
-- alpha policy) and freezes it in `<out>/icons.json`, and share/create_icons.py
-- only composites what that manifest names (D-N). Two consequences worth
-- keeping: `--dry-run --json` is exact without Python, and `kwik icon check`
-- needs no Python at all.
--
-- The sizes are the template's `Photoshop/icon/` sample set plus what the
-- distribution doc (`app_icon_launch_splash.md`) asks for: iOS 10, Android <26
-- 5, Android >=26 foreground 5, iOS launch 3, splash 1, desktop 8 + iconset 10,
-- plus the opt-in store trio. `test/go/icons_test.go` pins these numbers.

local M = {}

-- The PSD master canvas. Everything is cut from it, so it is the resolution
-- ceiling: an icon is never upscaled.
M.MASTER = 1024
M.SPLASH_MASTER = 1536

-- Android >=26: a 108 dp canvas whose visible content must stay inside 66 dp.
M.SAFE_ZONE = 66
M.ADAPTIVE_CANVAS = 108

M.IO = { 40, 58, 76, 80, 87, 120, 152, 167, 180, 1024 }

M.ANDROID_LEGACY = {
  { "mdpi", 48 }, { "hdpi", 72 }, { "xhdpi", 96 }, { "xxhdpi", 144 }, { "xxxhdpi", 192 },
}

M.ANDROID_ADAPTIVE = {
  { "mdpi", 108 }, { "hdpi", 162 }, { "xhdpi", 216 }, { "xxhdpi", 324 }, { "xxxhdpi", 432 },
}

M.LAUNCH = { { "Launch.png", 512 }, { "Launch@2x.png", 1024 }, { "Launch@3x.png", 1536 } }

M.SPLASH = 1536

M.DESKTOP = { 16, 32, 48, 64, 128, 256, 512, 1024 }

-- The ten names `iconutil` requires (desktop/mac_icon.command's mv/cp list).
M.ICONSET = {
  { "icon_16x16.png", 16 }, { "icon_16x16@2x.png", 32 },
  { "icon_32x32.png", 32 }, { "icon_32x32@2x.png", 64 },
  { "icon_128x128.png", 128 }, { "icon_128x128@2x.png", 256 },
  { "icon_256x256.png", 256 }, { "icon_256x256@2x.png", 512 },
  { "icon_512x512.png", 512 }, { "icon_512x512@2x.png", 1024 },
}

M.ICO_SIZES = { 16, 32, 48, 64, 128, 256 }

M.TARGETS = { "ios", "android", "launch", "splash", "desktop", "store" }
M.DEFAULT_TARGETS = { "ios", "android", "launch", "splash", "desktop" }

M.MANIFEST = "icons.json"
M.VERSION = 1

-- The reserved PSD layer names (D-M). Anything else is ignored, and a `_`
-- prefix marks guides that exist for the human, never for the renderer.
M.LAYERS = { background = true, icon = true, foreground = true, splash = true }
M.REQUIRED_LAYER = "icon"

local FIT = { contain = true, cover = true, stretch = true, none = true }
local MASK = { none = true, rounded = true, squircle = true, circle = true }

-- ---------------------------------------------------------------------------
-- catalog
-- ---------------------------------------------------------------------------

-- catalog() -> the data `kwik icon list` prints
function M.catalog()
  local targets = {}
  for _, name in ipairs(M.TARGETS) do
    local sizes = {}
    if name == "ios" then
      for _, n in ipairs(M.IO) do
        sizes[#sizes + 1] = { file = "ios/Icon-" .. n .. ".png", size = n }
      end
      sizes[#sizes + 1] = { file = "ios/Contents.json", size = 0 }
    elseif name == "android" then
      for _, e in ipairs(M.ANDROID_LEGACY) do
        sizes[#sizes + 1] = { file = "android/mipmap-" .. e[1] .. "/ic_launcher.png", size = e[2] }
      end
      for _, e in ipairs(M.ANDROID_ADAPTIVE) do
        sizes[#sizes + 1] = { file = "android/mipmap-" .. e[1] .. "/ic_launcher_foreground.png",
          size = e[2], safeZone = M.SAFE_ZONE }
      end
    elseif name == "launch" then
      for _, e in ipairs(M.LAUNCH) do
        sizes[#sizes + 1] = { file = "launch/" .. e[1], size = e[2] }
      end
    elseif name == "splash" then
      sizes[#sizes + 1] = { file = "splash/mySplashScreen.png", size = M.SPLASH }
    elseif name == "desktop" then
      for _, n in ipairs(M.DESKTOP) do
        sizes[#sizes + 1] = { file = "desktop/desktop_icon-assets/icon_" .. n .. "x" .. n .. ".png", size = n }
      end
      for _, e in ipairs(M.ICONSET) do
        sizes[#sizes + 1] = { file = "desktop/icon.iconset/" .. e[1], size = e[2] }
      end
      sizes[#sizes + 1] = { file = "desktop/Icon-osx.icns", size = 0 }
      sizes[#sizes + 1] = { file = "desktop/Icon-win32.ico", size = 0 }
    elseif name == "store" then
      sizes[#sizes + 1] = { file = "store/AppStore-1024.png", size = 1024 }
      sizes[#sizes + 1] = { file = "store/PlayStore-512.png", size = 512 }
      sizes[#sizes + 1] = { file = "store/play-feature-1024x500.png", size = 1024,
        height = 500 }
    end
    targets[#targets + 1] = { name = name, outputs = #sizes, files = sizes }
  end
  return {
    master = { width = M.MASTER, height = M.MASTER },
    splashMaster = M.SPLASH_MASTER,
    safeZone = M.SAFE_ZONE,
    adaptiveCanvas = M.ADAPTIVE_CANVAS,
    layers = { "background", "icon (required)", "foreground", "splash" },
    targets = targets,
    defaults = M.DEFAULT_TARGETS,
  }
end

-- parse_targets(values, empty_means_all) -> ordered names | nil, err
--
-- Accepts `--target a,b` and `--target a --target b`; `all` is the default set.
function M.parse_targets(values)
  local wanted = {}
  if not values or #values == 0 then
    for _, t in ipairs(M.DEFAULT_TARGETS) do
      wanted[t] = true
    end
  else
    for _, raw in ipairs(values) do
      for piece in tostring(raw):gmatch("[^,]+") do
        local name = piece:gsub("%s", "")
        if name == "all" then
          for _, t in ipairs(M.DEFAULT_TARGETS) do
            wanted[t] = true
          end
        elseif name ~= "" then
          local known = false
          for _, t in ipairs(M.TARGETS) do
            if t == name then
              known = true
            end
          end
          if not known then
            return nil, string.format("unknown target %q: use %s (or all)", name,
              table.concat(M.TARGETS, ", "))
          end
          wanted[name] = true
        end
      end
    end
  end
  local ordered = {}
  for _, t in ipairs(M.TARGETS) do
    if wanted[t] then
      ordered[#ordered + 1] = t
    end
  end
  return ordered
end

-- ---------------------------------------------------------------------------
-- options
-- ---------------------------------------------------------------------------

local function clamp_number(v, lo, hi, default)
  v = tonumber(v)
  if not v then
    return default
  end
  if v < lo then
    return lo
  end
  if v > hi then
    return hi
  end
  return v
end

-- normalize_options(raw) -> options | nil, err
--
-- One place decides the defaults, so `new --dry-run`, the manifest and the
-- Python script cannot disagree about what "padding 10" means.
function M.normalize_options(raw)
  raw = raw or {}
  local fit = tostring(raw.fit or "contain")
  if not FIT[fit] then
    return nil, string.format("invalid fit %q: use contain, cover, stretch or none", fit)
  end
  local mask = tostring(raw.mask or "none")
  if not MASK[mask] then
    return nil, string.format("invalid mask %q: use none, rounded, squircle or circle", mask)
  end

  local background = tostring(raw.background or "none")
  if background ~= "none" and not background:match("^#%x%x%x%x%x%x$")
    and not background:match("^#%x%x%x$") then
    -- not a colour: it has to be a readable image file
    if not kwik.fs.is_file(background) then
      return nil, string.format("background %q is neither a colour nor a readable image", background)
    end
  end

  local adaptive = tostring(raw.adaptiveBackground or "color")
  if adaptive ~= "color" and adaptive ~= "image" then
    return nil, string.format("invalid adaptive-background %q: use color or image", adaptive)
  end

  return {
    fit = fit,
    padding = clamp_number(raw.padding, 0, 45, 10),
    mask = mask,
    radius = clamp_number(raw.radius, 0, 50, 22.5),
    background = background,
    adaptiveBackground = adaptive,
    splashScale = clamp_number(raw.splashScale, 10, 100, 60),
    iosOpaque = raw.iosOpaque ~= false,
    foreground = raw.foreground,
    splash = raw.splash,
    -- nil means "not asked", which plans the `.icns` (the macOS default); `false` is the answer a
    -- host without `iconutil` gives. Recorded in the manifest like every other option, so `render`
    -- and `check` on another machine cannot disagree with what was planned here.
    icns = raw.icns,
  }
end

-- ---------------------------------------------------------------------------
-- the plan
-- ---------------------------------------------------------------------------

local function entry(path, width, height, role, extra)
  local o = { path = path, width = width, height = height, role = role or "icon", alpha = true }
  for k, v in pairs(extra or {}) do
    o[k] = v
  end
  return o
end

local function xml_escape(s)
  return (tostring(s):gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"))
end

local function adaptive_xml(bg_image)
  local bg = bg_image and "@mipmap/ic_launcher_background" or "@color/ic_launcher_background"
  return table.concat({
    '<?xml version="1.0" encoding="utf-8"?>',
    '<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">',
    '    <background android:drawable="' .. bg .. '"/>',
    '    <foreground android:drawable="@mipmap/ic_launcher_foreground"/>',
    '</adaptive-icon>',
    '',
  }, "\n")
end

local function values_xml(color)
  return table.concat({
    '<?xml version="1.0" encoding="utf-8"?>',
    '<resources>',
    '    <color name="ic_launcher_background">' .. xml_escape(color) .. '</color>',
    '</resources>',
    '',
  }, "\n")
end

-- The iOS Contents.json, generated complete (the reference file leaves some
-- entries without a filename; every entry we can fill, we fill).
local IOS_CONTENTS = {
  { size = "20x20", idiom = "iphone", scale = "2x", file = "Icon-40.png" },
  { size = "20x20", idiom = "iphone", scale = "3x", file = "Icon-60.png" },
  { size = "29x29", idiom = "iphone", scale = "2x", file = "Icon-58.png" },
  { size = "29x29", idiom = "iphone", scale = "3x", file = "Icon-87.png" },
  { size = "40x40", idiom = "iphone", scale = "2x", file = "Icon-80.png" },
  { size = "40x40", idiom = "iphone", scale = "3x", file = "Icon-120.png" },
  { size = "60x60", idiom = "iphone", scale = "2x", file = "Icon-120.png" },
  { size = "60x60", idiom = "iphone", scale = "3x", file = "Icon-180.png" },
  { size = "20x20", idiom = "ipad", scale = "1x", file = "Icon-20.png" },
  { size = "20x20", idiom = "ipad", scale = "2x", file = "Icon-40.png" },
  { size = "29x29", idiom = "ipad", scale = "1x", file = "Icon-29.png" },
  { size = "29x29", idiom = "ipad", scale = "2x", file = "Icon-58.png" },
  { size = "40x40", idiom = "ipad", scale = "1x", file = "Icon-40.png" },
  { size = "40x40", idiom = "ipad", scale = "2x", file = "Icon-80.png" },
  { size = "76x76", idiom = "ipad", scale = "1x", file = "Icon-76.png" },
  { size = "76x76", idiom = "ipad", scale = "2x", file = "Icon-152.png" },
  { size = "83.5x83.5", idiom = "ipad", scale = "2x", file = "Icon-167.png" },
  { size = "1024x1024", idiom = "ios-marketing", scale = "1x", file = "Icon-1024.png" },
}

local function contents_json()
  -- Only the entries this catalog actually writes; a filename pointing at a PNG
  -- that was never generated is how an Xcode asset catalog fails silently.
  local available = {}
  for _, n in ipairs(M.IO) do
    available["Icon-" .. n .. ".png"] = true
  end
  local images = {}
  for _, e in ipairs(IOS_CONTENTS) do
    if available[e.file] then
      images[#images + 1] = string.format(
        '    {\n      "filename" : "%s",\n      "idiom" : "%s",\n      "scale" : "%s",\n      "size" : "%s"\n    }',
        e.file, e.idiom, e.scale, e.size)
    end
  end
  return table.concat({
    '{',
    '  "images" : [',
    table.concat(images, ",\n"),
    '  ],',
    '  "info" : {',
    '    "author" : "kwik icon",',
    '    "version" : 1',
    '  }',
    '}',
    '',
  }, "\n")
end

-- plan(options, targets) -> {outputs, masters, targets, notes}
function M.plan(options, targets)
  local outputs, notes = {}, {}
  local function add(o)
    outputs[#outputs + 1] = o
  end
  local function has(t)
    for _, x in ipairs(targets) do
      if x == t then
        return true
      end
    end
    return false
  end

  local flat = options.background ~= "none" and options.background or "#ffffff"
  if options.iosOpaque and options.background == "none" then
    notes[#notes + 1] = "no --background: the iOS icons are flattened onto white"
  end

  local icon_mask = options.mask ~= "none" and options.mask or nil

  if has("ios") then
    for _, n in ipairs(M.IO) do
      add(entry("ios/Icon-" .. n .. ".png", n, n, "icon", {
        flatten = options.iosOpaque and flat or nil,
        alpha = not options.iosOpaque,
      }))
    end
    add(entry("ios/Contents.json", 0, 0, "text", { content = contents_json() }))
  end

  if has("android") then
    for _, e in ipairs(M.ANDROID_LEGACY) do
      add(entry("android/mipmap-" .. e[1] .. "/ic_launcher.png", e[2], e[2], "icon", {
        mask = icon_mask, radius = options.radius, alpha = true,
      }))
    end
    for _, e in ipairs(M.ANDROID_ADAPTIVE) do
      add(entry("android/mipmap-" .. e[1] .. "/ic_launcher_foreground.png", e[2], e[2],
        "foreground", { safeZone = M.SAFE_ZONE, alpha = true }))
    end
    local bg_image = options.adaptiveBackground == "image"
    if bg_image then
      for _, e in ipairs(M.ANDROID_ADAPTIVE) do
        add(entry("android/mipmap-" .. e[1] .. "/ic_launcher_background.png", e[2], e[2],
          "background", { alpha = false }))
      end
    end
    add(entry("android/mipmap-anydpi-v26/ic_launcher.xml", 0, 0, "text",
      { content = adaptive_xml(bg_image) }))
    add(entry("android/values/values.xml", 0, 0, "text", { content = values_xml(flat) }))
  end

  if has("launch") then
    for _, e in ipairs(M.LAUNCH) do
      add(entry("launch/" .. e[1], e[2], e[2], "splash", { alpha = true }))
    end
  end

  if has("splash") then
    add(entry("splash/mySplashScreen.png", M.SPLASH, M.SPLASH, "splash", { alpha = true }))
  end

  if has("desktop") then
    for _, n in ipairs(M.DESKTOP) do
      add(entry("desktop/desktop_icon-assets/icon_" .. n .. "x" .. n .. ".png", n, n, "icon", {
        mask = icon_mask, radius = options.radius, alpha = true,
      }))
    end
    for _, e in ipairs(M.ICONSET) do
      add(entry("desktop/icon.iconset/" .. e[1], e[2], e[2], "icon", {
        mask = icon_mask, radius = options.radius, alpha = true,
      }))
    end
    -- `.icns` is built by `iconutil`, which is macOS-only: the renderer skips the file when the tool
    -- is absent (share/create_icons.py `_icns`), so planning it on Linux/WSL made every default-target
    -- run fail its own post-render verify with exit 10 "the generated files do not match the plan"
    -- (kwik5-CLI#36). `options.icns` carries the answer; `desktop/mac_icon.command` below regenerates
    -- it from the iconset on a Mac.
    if options.icns ~= false then
      add(entry("desktop/Icon-osx.icns", 0, 0, "icns", { iconset = "desktop/icon.iconset" }))
    end
    add(entry("desktop/Icon-win32.ico", 0, 0, "ico", { sizes = M.ICO_SIZES, mask = icon_mask,
      radius = options.radius }))
    add(entry("desktop/mac_icon.command", 0, 0, "text", { executable = true, content = table.concat({
      "#!/bin/sh",
      "# Regenerate Icon-osx.icns from desktop_icon-assets (kwik icon does this",
      "# directly on macOS; this script stays for parity with the template).",
      "set -e",
      'cd "$(dirname "$0")"',
      "rm -r icon.iconset 2>/dev/null || true",
      "cp -r desktop_icon-assets icon.iconset",
      'cd icon.iconset',
      "rm -f icon_48x48.png",
      "cp icon_32x32.png icon_16x16@2x.png",
      "mv icon_64x64.png icon_32x32@2x.png",
      "cp icon_256x256.png icon_128x128@2x.png",
      "cp icon_512x512.png icon_256x256@2x.png",
      "mv icon_1024x1024.png icon_512x512@2x.png",
      "cd ..",
      "iconutil --convert icns --output Icon-osx.icns icon.iconset",
      "",
    }, "\n") }))
    add(entry("desktop/win_icon.bat", 0, 0, "text", { content = table.concat({
      "@echo off",
      "REM Regenerate Icon-win32.ico from desktop_icon-assets (kwik icon writes the",
      "REM .ico directly; this stays for parity with the template).",
      "set MYDIR=desktop_icon-assets",
      "set ICON_FILE=Icon-win32.ico",
      "convert ./%MYDIR%/icon_16x16.png ./%MYDIR%/icon_32x32.png ./%MYDIR%/icon_48x48.png %ICON_FILE%",
      "",
    }, "\n") }))
  end

  if has("store") then
    add(entry("store/AppStore-1024.png", 1024, 1024, "icon", { flatten = flat, alpha = false }))
    add(entry("store/PlayStore-512.png", 512, 512, "icon", { flatten = flat, alpha = false }))
    add(entry("store/play-feature-1024x500.png", 1024, 500, "feature", {
      background = options.background,
    }))
  end

  local masters = { icon = "icon.psd" }
  if has("splash") or has("launch") then
    masters.splash = "splash.psd"
  end

  return { outputs = outputs, masters = masters, targets = targets, notes = notes }
end

-- ---------------------------------------------------------------------------
-- manifest
-- ---------------------------------------------------------------------------

-- default_out(root) -> where `kwik icon new` writes by default
function M.default_out(root)
  if root and kwik.fs.is_dir(root) and kwik.fs.exists(root .. "/.kwik/project.json") then
    return root .. "/Photoshop/icon"
  end
  return "icon"
end

-- build(source, options, plan) -> the manifest table
function M.build(source, options, plan, extra)
  local doc = {
    version = M.VERSION,
    created = os.date("!%Y-%m-%dT%H:%M:%SZ"),
    source = source,
    master = { width = M.MASTER, height = M.MASTER },
    splashMaster = M.SPLASH_MASTER,
    safeZone = M.SAFE_ZONE,
    adaptiveCanvas = M.ADAPTIVE_CANVAS,
    options = options,
    masters = plan.masters,
    targets = plan.targets,
    outputs = plan.outputs,
  }
  for k, v in pairs(extra or {}) do
    doc[k] = v
  end
  return doc
end

function M.save(dir, doc)
  local written, err = kwik.fs.write(dir .. "/" .. M.MANIFEST, kwik.json_encode(doc))
  if not written then
    return nil, err
  end
  return doc
end

function M.load(dir)
  local path = dir .. "/" .. M.MANIFEST
  if not kwik.fs.is_file(path) then
    return nil, "no " .. M.MANIFEST .. " in " .. dir
  end
  local data, err = kwik.fs.read(path)
  if not data then
    return nil, tostring(err)
  end
  local doc, derr = kwik.json_decode(data)
  if not doc then
    return nil, M.MANIFEST .. " is not valid JSON: " .. tostring(derr)
  end
  if doc.version ~= M.VERSION then
    return nil, string.format("%s is version %s, this CLI writes version %d",
      M.MANIFEST, tostring(doc.version), M.VERSION)
  end
  if type(doc.outputs) ~= "table" then
    return nil, M.MANIFEST .. " has no outputs list"
  end
  return doc
end

-- ---------------------------------------------------------------------------
-- verification (native; shared by `new` after generation and by `check`)
-- ---------------------------------------------------------------------------

-- check(dir, doc, master_dir) -> findings, checked
--
-- Each finding is {path, code, message}. `code` is one of missing, size, alpha,
-- master. Dimensions and the alpha channel come from kwik.image.info, so this
-- runs with no Python and no network. `master_dir` defaults to `dir`; it differs
-- only when `render --out` writes elsewhere than the manifest.
function M.check(dir, doc, master_dir)
  master_dir = master_dir or dir
  local findings, checked = {}, 0
  local names = {}
  for _, name in pairs(doc.masters or {}) do
    names[#names + 1] = name
  end
  table.sort(names)
  -- `--no-psd` trees have no masters by design, so they are not findings.
  for _, name in ipairs(names) do
    if not doc.noPsd and not kwik.fs.is_file(master_dir .. "/" .. name) then
      findings[#findings + 1] = { path = name, code = "master",
        message = "the PSD master named by " .. M.MANIFEST .. " is missing" }
    end
  end
  if doc.psdOnly then
    -- a `--psd-only` tree deliberately has no images yet
    return findings, checked
  end

  for _, o in ipairs(doc.outputs) do
    checked = checked + 1
    local path = dir .. "/" .. o.path
    if not kwik.fs.is_file(path) then
      findings[#findings + 1] = { path = o.path, code = "missing", message = "file is missing" }
    elseif o.role == "icon" or o.role == "foreground" or o.role == "splash"
      or o.role == "background" or o.role == "feature" then
      local info, err = kwik.image.info(path, { colours = false })
      if not info then
        findings[#findings + 1] = { path = o.path, code = "size",
          message = "cannot be decoded: " .. tostring(err) }
      else
        if tonumber(info.width) ~= tonumber(o.width) or tonumber(info.height) ~= tonumber(o.height) then
          findings[#findings + 1] = { path = o.path, code = "size",
            message = string.format("is %dx%d, the manifest says %dx%d",
              tonumber(info.width), tonumber(info.height), o.width, o.height) }
        end
        if o.alpha == false and info.alpha == true then
          findings[#findings + 1] = { path = o.path, code = "alpha",
            message = "has an alpha channel; the App Store rejects that in an icon" }
        end
      end
    end
  end
  return findings, checked
end

return M
