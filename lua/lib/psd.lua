-- lib.psd — the `kwik psd` YAML reader, canvas rule and bounds check
-- (SPEC.md §27.4, docs/UTILITIES.md §3).
--
-- `kwik psd check` is native: it reads a `*_scene_layers.yaml` — the shape the
-- template's create_layered_psd.py consumes — validates it, resolves the canvas
-- from the project's build.settings orientation, and reports each layer's
-- bounds. No Python, no PSD, so the command is fully testable offline.
--
-- The reader covers exactly the shape those configs use: a top-level sequence
-- (optionally under a `layers:` key) of mappings whose values are scalars. It
-- does not guess: anything else — a nested mapping, a flow sequence, a tab
-- indent — is a diagnosed parse error rather than a partial read.

local layer = require("lib.layer")

local M = {}

-- The keys the bundled create_layered_psd.py reads.
local SCRIPT_KEYS = {
  name = true, x = true, y = true, width = true, height = true,
  color = true, text = true, font_size = true, text_color = true,
  image = true, transparent_color = true, transparent_tolerance = true,
}

-- Keys the reference YAML carries but the bundled script never reads; they are
-- accepted and reported as `ignored` (docs/UTILITIES.md §3.3).
local IGNORED_KEYS = { z_index = true, visible = true, opacity = true }

-- `type` is the reference's scene-layer classification: not a script input, but
-- part of the shape the CLI accepts, so it is neither unknown nor ignored.
local EXTRA_KEYS = { type = true }

-- The geometry the script needs; `name` is validated separately (a string).
local GEOMETRY = { "x", "y", "width", "height" }

-- The optional string / number / boolean fields, in a fixed order so the
-- validation message is deterministic.
local STRING_KEYS = { "color", "text", "text_color", "image", "transparent_color", "type" }
local NUMBER_KEYS = { "font_size", "transparent_tolerance" }

-- ---------------------------------------------------------------------------
-- the YAML reader
-- ---------------------------------------------------------------------------

-- scan_quoted(s, q) -> the index of the closing quote in s, or nil.
--
-- Double quotes honour backslash escapes; single quotes honour the YAML `''`.
local function scan_quoted(s, q)
  local i, n = 1, #s
  while i <= n do
    local c = s:sub(i, i)
    if q == '"' and c == "\\" then
      i = i + 2
    elseif c == q then
      if q == "'" and s:sub(i + 1, i + 1) == "'" then
        i = i + 2
      else
        return i
      end
    else
      i = i + 1
    end
  end
  return nil
end

-- strip_comment(line) -> the line with a trailing `# …` comment removed.
--
-- A `#` starts a comment only when it is outside quotes and at the start of the
-- line or preceded by whitespace, so a `#RRGGBB` value survives.
local function strip_comment(line)
  local i, n = 1, #line
  local quote = nil
  while i <= n do
    local c = line:sub(i, i)
    if quote then
      if quote == '"' and c == "\\" then
        i = i + 2
      elseif c == quote then
        quote = nil
        i = i + 1
      else
        i = i + 1
      end
    elseif c == '"' or c == "'" then
      quote = c
      i = i + 1
    elseif c == "#" and (i == 1 or line:sub(i - 1, i - 1):match("%s")) then
      return line:sub(1, i - 1)
    else
      i = i + 1
    end
  end
  return line
end

-- parse_scalar(raw) -> value | nil, err
--
-- Quoted -> a string (possibly empty); `true`/`false` -> boolean; `null`/`~` ->
-- nil; a number -> number; anything else -> the raw string. An empty value is
-- nil (absent).
local function parse_scalar(raw)
  raw = (raw or ""):gsub("%s+$", "")
  if raw == "" then
    return nil
  end

  local q = raw:sub(1, 1)
  if q == '"' or q == "'" then
    local inner = raw:sub(2)
    local close = scan_quoted(inner, q)
    if not close then
      return nil, (q == '"' and "unterminated double-quoted" or "unterminated single-quoted")
        .. " string"
    end
    if inner:sub(close + 1):match("%S") then
      return nil, "unexpected text after the quoted value"
    end
    local body = inner:sub(1, close - 1)
    if q == '"' then
      body = body:gsub("\\(.)", function(c)
        if c == "n" then return "\n" end
        if c == "t" then return "\t" end
        if c == "r" then return "\r" end
        return c
      end)
    else
      body = body:gsub("''", "'")
    end
    return body
  end

  local lower = raw:lower()
  if lower == "true" then return true end
  if lower == "false" then return false end
  if lower == "null" or raw == "~" then return nil end
  return tonumber(raw) or raw
end

-- parse_pair(text, lineno) -> key, value | nil, nil, err
local function parse_pair(text, lineno)
  local key, raw = text:match("^([%w_%-%.]+)%s*:%s?(.*)$")
  if not key then
    return nil, nil, string.format("line %d: expected `key: value`, got %q", lineno, text)
  end
  local value, err = parse_scalar(raw)
  if err then
    return nil, nil, string.format("line %d: %s", lineno, err)
  end
  return key, value
end

-- parse(text) -> layers | nil, err
--
-- The supported subset: an optional `layers:` wrapper, then a sequence of
-- mappings. Each list item's keys share one indent; a deeper line is a nested
-- mapping, which is refused.
function M.parse(text)
  if type(text) ~= "string" or text == "" then
    return nil, "the config is empty"
  end

  local layers = {}
  local current = nil
  local base_indent, key_indent
  local seen = false

  local lineno = 0
  for raw in (text .. "\n"):gmatch("([^\n]*)\n") do
    lineno = lineno + 1
    if raw:find("\t", 1, true) then
      return nil, string.format("line %d: tab characters are not supported", lineno)
    end

    local code = strip_comment(raw):gsub("%s+$", "")
    if code:match("%S") then
      local indent = #(code:match("^ *"))
      local body = code:sub(indent + 1)

      if not seen and body:match("^layers%s*:") then
        -- The script accepts `layers:` around the sequence; an inline value is
        -- only valid when it is the empty sequence.
        local rest = body:match("^layers%s*:%s*(.*)$")
        seen = true
        if rest ~= "" and not rest:match("^%[%s*%]$") then
          return nil, string.format(
            "line %d: only a top-level sequence of layers is supported (found `layers: %s`)",
            lineno, rest)
        end
      elseif body:sub(1, 1) == "-" then
        if body ~= "-" and not body:match("^%-%s") then
          return nil, string.format("line %d: expected `- ` before a layer", lineno)
        end
        seen = true
        if base_indent == nil then
          base_indent = indent
        elseif indent ~= base_indent then
          return nil, string.format("line %d: inconsistent indentation for a list item", lineno)
        end

        current = {}
        layers[#layers + 1] = current
        key_indent = nil

        local after = body:sub(2)
        local spaces = #(after:match("^ *"))
        local rest = after:sub(spaces + 1)
        if rest ~= "" then
          key_indent = indent + 1 + spaces
          local key, value, err = parse_pair(rest, lineno)
          if err then
            return nil, err
          end
          current[key] = value
        end
      else
        if current == nil then
          return nil, string.format("line %d: expected a layer starting with `-`", lineno)
        end
        seen = true
        if key_indent == nil then
          key_indent = indent
        elseif indent ~= key_indent then
          return nil, string.format(
            "line %d: nested mappings are not supported (indent %d, expected %d)",
            lineno, indent, key_indent)
        end
        local key, value, err = parse_pair(body, lineno)
        if err then
          return nil, err
        end
        current[key] = value
      end
    end
  end

  if #layers == 0 then
    return nil, "the config has no layers"
  end
  return layers
end

-- validate(layers) -> nil | err
--
-- The schema the bundled script needs: a non-empty `name` and the four
-- geometry numbers, plus the optional fields' types. `width`/`height` must be
-- positive, since a zero-size image is meaningless.
function M.validate(layers)
  if type(layers) ~= "table" or #layers == 0 then
    return "the config has no layers"
  end

  for i, l in ipairs(layers) do
    local where = "layer " .. i
    if type(l.name) == "string" and l.name ~= "" then
      where = string.format("layer %d (%q)", i, l.name)
    end

    if type(l.name) ~= "string" or l.name == "" then
      return where .. ": `name` is required and must be a non-empty string"
    end
    for _, key in ipairs(GEOMETRY) do
      if type(l[key]) ~= "number" then
        return where .. ": `" .. key .. "` is required and must be a number"
      end
    end
    if l.width <= 0 or l.height <= 0 then
      return where .. string.format(": `width` and `height` must be positive (got %sx%s)",
        tostring(l.width), tostring(l.height))
    end
    for _, key in ipairs(NUMBER_KEYS) do
      if l[key] ~= nil and type(l[key]) ~= "number" then
        return where .. ": `" .. key .. "` must be a number"
      end
    end
    for _, key in ipairs(STRING_KEYS) do
      if l[key] ~= nil and type(l[key]) ~= "string" then
        return where .. ": `" .. key .. "` must be a string"
      end
    end
    if l.visible ~= nil and type(l.visible) ~= "boolean" then
      return where .. ": `visible` must be true or false"
    end
  end
  return nil
end

-- ---------------------------------------------------------------------------
-- the canvas rule (the CLI's correction to the script)
-- ---------------------------------------------------------------------------

-- canvas(root, size) -> {width, height, source[, orientation]} | nil, err
--
-- `--size` wins outright (source `--size`); otherwise the project's
-- build.settings orientation decides, exactly as `kwik layer` reads it
-- (layer.orientation). This corrects create_layered_psd.py's hard-coded
-- 1920x1080 (docs/UTILITIES.md §3.1): the kwik canvas is 1920x1280 landscape /
-- 1280x1920 portrait.
function M.canvas(root, size)
  if size and size ~= "" then
    local w, h = size:match("^(%d+)[xX](%d+)$")
    if not w then
      return nil, "invalid --size " .. tostring(size) .. ": use <WxH>, e.g. 1920x1280"
    end
    w, h = tonumber(w), tonumber(h)
    if w <= 0 or h <= 0 then
      return nil, "invalid --size " .. tostring(size) .. ": width and height must be positive"
    end
    return { width = w, height = h, source = "--size" }
  end

  local orientation = layer.orientation(root)
  local c = layer.CANVAS[orientation]
  local source = "default"
  if kwik.fs.is_file(root .. "/Solar2D/build.settings") then
    source = "build.settings"
  end
  return { width = c.width, height = c.height, source = source, orientation = orientation }
end

-- ---------------------------------------------------------------------------
-- reading and reporting
-- ---------------------------------------------------------------------------

-- load(path) -> layers | nil, err  — read + parse + validate.
function M.load(path)
  local text = kwik.fs.read(path)
  if not text then
    return nil, "cannot read " .. path
  end
  local layers, perr = M.parse(text)
  if not layers then
    return nil, path .. ": " .. perr
  end
  local verr = M.validate(layers)
  if verr then
    return nil, path .. ": " .. verr
  end
  return layers
end

-- report(layers, canvas) -> report
--
-- One entry per layer with its rectangle and the out-of-bounds reasons, plus
-- the accepted-but-unused keys and duplicate names as warnings. `findings` is
-- what makes `check` exit non-zero; warnings never do.
function M.report(layers, canvas)
  local out = { canvas = canvas, layers = {}, findings = {}, warnings = {} }
  local seen = {}

  for i, l in ipairs(layers) do
    local x, y, w, h = l.x, l.y, l.width, l.height
    local entry = {
      name = l.name,
      x = x, y = y, width = w, height = h,
      bounds = { left = x, top = y, right = x + w, bottom = y + h },
      outOfBounds = {},
      warnings = {},
    }

    if x < 0 then
      entry.outOfBounds[#entry.outOfBounds + 1] = "x < 0 (x=" .. x .. ")"
    end
    if y < 0 then
      entry.outOfBounds[#entry.outOfBounds + 1] = "y < 0 (y=" .. y .. ")"
    end
    if x + w > canvas.width then
      entry.outOfBounds[#entry.outOfBounds + 1] =
        "right edge > " .. canvas.width .. " (x+width=" .. (x + w) .. ")"
    end
    if y + h > canvas.height then
      entry.outOfBounds[#entry.outOfBounds + 1] =
        "bottom edge > " .. canvas.height .. " (y+height=" .. (y + h) .. ")"
    end
    for _, reason in ipairs(entry.outOfBounds) do
      out.findings[#out.findings + 1] = { kind = "out-of-bounds", layer = l.name, message = reason }
    end

    -- Keys in a fixed (sorted) order, so the report is deterministic.
    local keys = {}
    for key in pairs(l) do
      keys[#keys + 1] = key
    end
    table.sort(keys)
    for _, key in ipairs(keys) do
      local msg
      if IGNORED_KEYS[key] then
        msg = "`" .. key .. "` is not read by the bundled script"
        out.warnings[#out.warnings + 1] = { kind = "ignored", layer = l.name, key = key, message = msg }
      elseif not SCRIPT_KEYS[key] and not EXTRA_KEYS[key] then
        msg = "unknown key `" .. key .. "`"
        out.warnings[#out.warnings + 1] = { kind = "unknown", layer = l.name, key = key, message = msg }
      end
      if msg then
        entry.warnings[#entry.warnings + 1] = msg
      end
    end

    if seen[l.name] then
      local msg = "duplicate layer name (one PNG would overwrite the other)"
      entry.warnings[#entry.warnings + 1] = msg
      out.warnings[#out.warnings + 1] = { kind = "duplicate", layer = l.name, message = msg }
    end
    seen[l.name] = true

    out.layers[i] = entry
  end

  out.ok = #out.findings == 0
  return out
end

return M
