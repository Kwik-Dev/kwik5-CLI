-- lib.layer — layer kinds, sizes and assets (SPEC.md §19.9).
--
-- A layer draws one of two things, and only one of them needs pixels:
--
--   shape  components.kwik.layer_shape / display.newText  — vector, no asset
--   image  components.kwik.layer_image                    — needs a png/jpg
--
-- Shape is the default for `kwik layer add` because it can always be created.
-- An image layer reuses `assets/images/<page>/<layer>.{png,jpg,jpeg}` when it is
-- already there, and otherwise gets a generated flat dummy (size and colour by
-- flag) so it still renders.

local mustache = require("lib.mustache")
local template_tree = require("lib.template_tree")
local luaformat = require("lib.luaformat")

local M = {}

-- Landscape / portrait canvas, in the design coordinates a layer's x/y/width/
-- height live in. 4 × Solar2D's config.lua content size (320 × 480), which is
-- what app.getPosition's `x * 0.25` maps onto and what Scripts/background.lua
-- hard-codes as 1920/4, 1280/4.
M.CANVAS = {
  landscape = { width = 1920, height = 1280 },
  portrait = { width = 1280, height = 1920 },
}

-- Preset -> fraction of the canvas (so the aspect ratio is kept).
M.SIZES = { ss = 1 / 8, s = 1 / 4, m = 1 / 2, l = 3 / 4, ll = 1 }

-- `ss` is the small swatch: an explicit size, not a fraction of the canvas. A
-- fraction of 1920×1280 (÷8 → 240×160) dwarfs the reference's own `rect_0`
-- (62×59) and `ellipse_0` (67×67), so it is a fixed 64×64 instead.
M.FIXED_SIZES = { ss = { width = 64, height = 64 } }

M.COLORS = {
  magenta = "#ff00ff",
  gray = "#808080",
  grey = "#808080",
  white = "#ffffff",
  black = "#000000",
  red = "#ff0000",
  green = "#00ff00",
  blue = "#0000ff",
  yellow = "#ffff00",
  cyan = "#00ffff",
}

M.SHAPES = { new_rectangle = "new_rectangle", new_ellipse = "new_ellipse", new_text = "new_text" }

-- Exporter-generated layer files are marked with `-- $weight=…` as their first
-- line (§20.1). The CLI only ever *imports* one of those because the caller
-- asked for it with `--layer <file>`; it never reads them by itself.
M.EXPORTER_MARKER = "-- $weight"

function M.is_exporter_file(content)
  return type(content) == "string" and content:sub(1, #M.EXPORTER_MARKER) == M.EXPORTER_MARKER
end

M.DUMMY_DEFAULT_COLOR = "magenta"
M.SHAPE_DEFAULT_COLOR = "gray"

-- ---------------------------------------------------------------------------
-- canvas and size
-- ---------------------------------------------------------------------------

-- orientation(root) -> "landscape" | "portrait"
--
-- `build.settings` ships the other orientation commented out
-- (`--  default = "portrait"`, then `default = "landscapeRight"`), so the
-- commented line has to be ignored or every landscape project reads as portrait.
function M.orientation(root)
  local settings = kwik.fs.read(root .. "/Solar2D/build.settings")
  if settings then
    local in_orientation = false
    for line in (settings .. "\n"):gmatch("([^\n]*)\n") do
      local code = line:gsub("%-%-.*$", "")
      if code:find("orientation%s*=%s*{") then
        in_orientation = true
      elseif in_orientation then
        local value = code:match('default%s*=%s*"([%w]+)"')
        if value then
          return value:lower():find("portrait") and "portrait" or "landscape"
        end
        if code:find("}") then
          in_orientation = false
        end
      end
    end
  end
  return "landscape"
end

function M.canvas(root)
  return M.CANVAS[M.orientation(root)]
end

-- preset_size(name, canvas) -> width, height | nil  — an explicit preset wins
-- over the fraction ones.
function M.preset_size(name, canvas)
  local fixed = M.FIXED_SIZES[name]
  if fixed then
    return fixed.width, fixed.height
  end
  local frac = M.SIZES[name]
  if frac then
    return math.floor(canvas.width * frac + 0.5), math.floor(canvas.height * frac + 0.5)
  end
  return nil
end

-- parse_size(text, canvas) -> width, height | nil, reason
--
-- `ss|s|m|l|ll` are presets (ss is a fixed 64×64; the rest scale with the
-- canvas); `<W>x<H>` is explicit.
function M.parse_size(text, canvas)
  if text == nil or text == "" then
    text = "m"
  end

  local w, h = M.preset_size(text, canvas)
  if w then
    return w, h
  end

  w, h = text:match("^(%d+)[xX](%d+)$")
  if w then
    return tonumber(w), tonumber(h)
  end

  return nil, "invalid size " .. tostring(text) .. ": use ss, s, m, l, ll or <WxH>"
end

-- parse_color(value) -> { r, g, b, a } (0..1) | nil, reason
function M.parse_color(value)
  if value == nil or value == "" then
    return nil, "no colour"
  end
  local v = value:lower()
  -- #rrggbb (opaque) or #rrggbbaa, so a dummy image can be translucent. The
  -- reference's image layers are transparent PNGs; an opaque stand-in would
  -- hide whatever its bounding box overlaps.
  local hex = M.COLORS[v] or (v:match("^#?%x%x%x%x%x%x%x%x$") and v)
    or (v:match("^#?%x%x%x%x%x%x$") and v) or nil
  if not hex then
    return nil, "invalid colour " .. tostring(value) .. ": use a name or #rrggbb[aa]"
  end
  hex = hex:gsub("^#", "")
  local r, g, b, a = hex:sub(1, 2), hex:sub(3, 4), hex:sub(5, 6), hex:sub(7, 8)
  local function part(p)
    return tonumber(p, 16) / 255
  end
  return { r = part(r), g = part(g), b = part(b), a = a ~= "" and part(a) or 1 }
end

function M.rgba_table(color)
  return { r = color.r or 0, g = color.g or 0, b = color.b or 0, a = color.a or 1 }
end

-- ---------------------------------------------------------------------------
-- template rendering
-- ---------------------------------------------------------------------------

function M.shape_dir(root)
  return template_tree.resolve(root, "components/pageX/shape")
end

-- layer_dir(root) -> the plugin's `pageX/layer` template directory
function M.layer_dir(root)
  return template_tree.resolve(root, "components/pageX/layer")
end

-- nested_index(root) -> source | nil, reason
--
-- The module stub the exporter writes into a nested layer's directory
-- (`layers/<parent>/index.lua`, SPEC.md §26.5). It has no placeholders, so it
-- is read verbatim.
function M.nested_index(root)
  local path = M.layer_dir(root) .. "/index.lua"
  local template = kwik.fs.read(path)
  if not template then
    return nil, "template missing: " .. path
  end
  return template
end

-- render(root, template_name, context) -> source | nil, reason
function M.render(root, template_name, context)
  local path = M.shape_dir(root) .. "/" .. template_name .. ".lua"
  local template = kwik.fs.read(path)
  if not template then
    return nil, "template missing: " .. path
  end
  local ok, rendered = pcall(mustache.render, template, context)
  if not ok then
    return nil, "cannot render " .. template_name .. ": " .. tostring(rendered)
  end
  return luaformat.format(rendered)
end

-- ---------------------------------------------------------------------------
-- image assets
-- ---------------------------------------------------------------------------

-- find_image(root, book, page, name) -> path | nil
--
-- The 1x file is preferred; a project that only ships `@2x`/`@4x` still counts
-- (Solar2D's suffix rules), and none of them is touched.
function M.find_image(root, book, page, name)
  local dir = root .. "/Solar2D/App/" .. book .. "/assets/images/" .. page
  local candidates = {}
  for _, ext in ipairs({ "png", "jpg", "jpeg" }) do
    candidates[#candidates + 1] = dir .. "/" .. name .. "." .. ext
    candidates[#candidates + 1] = dir .. "/" .. name .. "@2x." .. ext
    candidates[#candidates + 1] = dir .. "/" .. name .. "@4x." .. ext
  end
  for _, c in ipairs(candidates) do
    if kwik.fs.is_file(c) then
      return c
    end
  end
  return nil
end

local function capped(w, h, cap)
  local long = math.max(w, h)
  if long <= cap then
    return w, h
  end
  local k = cap / long
  return math.max(1, math.floor(w * k + 0.5)), math.max(1, math.floor(h * k + 0.5))
end

-- write_dummy(root, book, page, name, opts) -> { paths }, | nil, reason
--
-- A flat placeholder at 1x, @2x and @4x, matching the imageSuffix the project's
-- config.lua declares. Past a 4096 px long edge the @4x file is written at the
-- cap — for a flat colour that is visually identical (SPEC.md §19.9).
function M.write_dummy(root, book, page, name, opts)
  local dir = root .. "/Solar2D/App/" .. book .. "/assets/images/" .. page
  local ext = opts.type or "png"
  local color = opts.color or M.rgba_table({ r = 1, g = 0, b = 1, a = 1 })

  local paths = {}
  for _, scale in ipairs({ 1, 2, 4 }) do
    local suffix = scale == 1 and "" or ("@" .. scale .. "x")
    local w, h = capped(opts.width * scale, opts.height * scale, 4096)
    local path = dir .. "/" .. name .. suffix .. "." .. ext
    local format = (ext == "jpg" or ext == "jpeg") and "jpg" or "png"
    local ok, err = kwik.image.write(path, {
      width = w,
      height = h,
      color = color,
      format = format,
    })
    if not ok then
      return nil, string.format("cannot write %s: %s", path, tostring(err))
    end
    paths[#paths + 1] = path
  end
  return paths
end

-- path_json(x, y) -> the text of a minimal path curve, in design coords.
--
-- A `path` class reads `path.filename` at create time and fails if that file is
-- missing, so `layer add --class path` writes one when the exporter's JSON is
-- not there — the same idea as a dummy image for an image layer. Four points
-- around the layer's position, each with its control points on the anchor.
function M.path_json(x, y)
  local half = 95
  local points = {
    { x - half, y - half },
    { x + half, y - half },
    { x + half, y + half },
    { x - half, y + half },
  }
  local encoded = {}
  for _, p in ipairs(points) do
    local nums = {}
    for i = 1, 6 do
      -- [x, y, leftX, leftY, rightX, rightY]
      nums[i] = tostring(p[((i - 1) % 2) + 1])
    end
    encoded[#encoded + 1] = "[" .. table.concat(nums, ",") .. "]"
  end
  return "[" .. table.concat(encoded, ",") .. "]"
end

return M
