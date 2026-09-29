-- lib.scene — reading and editing the `layers` list inside a `<page>.lua`.
--
-- A page scene comes in two shapes and both use the same entry syntax — a list
-- of `{ <layer> = { class= { … } } }`:
--
--   CLI (SPEC.md §19.5)          editor / exporter
--   layers = { { bg={} }, … },   layers = {
--                                  { bg = { } },
--                                },
--
-- Rather than parse the file into a model and re-render it (which would throw
-- away comments and hand formatting), the CLI edits the `layers` block
-- textually: brace matching to find entries, insertion before the block's
-- closing brace, deletion of an entry plus one comma. This is what §20.1's
-- "refuses rather than guesses" rule needs: a file with no recognisable
-- `layers = { … }` is reported, not rewritten.

local M = {}

local function trim(s)
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

-- locate(src) -> { open, close } | nil, reason
--
-- open/close are the byte offsets of the layers table's braces. `layers = {`
-- inside a comment would confuse this, which is acceptable: a scene the CLI
-- cannot read is refused, never rewritten.
function M.locate(src)
  if not src then
    return nil, "no scene"
  end

  -- find() with a pattern returns (start, end); end is the `{` itself
  local s, open = src:find("layers%s*=%s*{")
  if not s then
    return nil, "no `layers = { … }` list"
  end

  local depth, i = 0, open
  repeat
    local c = src:sub(i, i)
    if c == "{" then
      depth = depth + 1
    elseif c == "}" then
      depth = depth - 1
    elseif c == "" then
      return nil, "`layers = {` is never closed"
    end
    i = i + 1
  until depth == 0

  return { open = open, close = i - 1 }
end

local function entry_classes(text)
  local classes = {}
  local body = text:match("class%s*=%s*{([^}]*)}")
  if body then
    for c in body:gmatch('"([^"]+)"') do
      classes[#classes + 1] = c
    end
  end
  return classes
end

-- parse(src) -> { { name, classes, first, last } } | nil, reason
--
-- Entries are the top-level `{ … }` spans inside the layers table, so both
-- shapes are covered by the same scan.
function M.parse(src)
  local block, reason = M.locate(src)
  if not block then
    return nil, reason
  end

  local out = {}
  local i = block.open + 1
  while i < block.close do
    local s = src:find("{", i, true)
    if not s or s >= block.close then
      break
    end

    local depth, j = 0, s
    repeat
      local c = src:sub(j, j)
      if c == "{" then
        depth = depth + 1
      elseif c == "}" then
        depth = depth - 1
      end
      j = j + 1
    until depth == 0

    local text = src:sub(s, j - 1)
    local name = text:match("^%s*{%s*([%w_]+)")
    if name then
      out[#out + 1] = {
        name = name,
        classes = entry_classes(text),
        first = s,
        last = j - 1,
      }
    end
    i = j
  end

  return out, nil, block
end

-- find(src, name) -> entry | nil
function M.find(src, name)
  local entries = M.parse(src)
  if not entries then
    return nil
  end
  for _, e in ipairs(entries) do
    if e.name == name then
      return e
    end
  end
  return nil
end

-- render_entry(name, classes) -> one entry, in the CLI's shape.
function M.render_entry(name, classes)
  if classes and #classes > 0 then
    local quoted = {}
    for _, c in ipairs(classes) do
      quoted[#quoted + 1] = '"' .. c .. '"'
    end
    return "{ " .. name .. " = { class= { " .. table.concat(quoted, ", ") .. " } } }"
  end
  return "{ " .. name .. "={} }"
end

-- insert(src, name, classes) -> new src | nil, reason
function M.insert(src, name, classes)
  local block, reason = M.locate(src)
  if not block then
    return nil, reason
  end

  local entry = M.render_entry(name, classes)
  local inner = src:sub(block.open + 1, block.close - 1)
  local multiline = inner:find("\n") ~= nil

  if trim(inner) == "" then
    local text = multiline and ("\n      " .. entry .. ",") or entry
    return src:sub(1, block.close - 1) .. text .. src:sub(block.close)
  end
  if multiline then
    return src:sub(1, block.close - 1) .. "\n      " .. entry .. "," .. src:sub(block.close)
  end
  -- inline: drop the space before the closing brace so `{ a } , { b }` stays tidy
  local head = src:sub(1, block.close - 1):gsub(" +$", "")
  return head .. ", " .. entry .. src:sub(block.close)
end

-- remove(src, name) -> new src | nil  (nil when the layer is not there)
function M.remove(src, name)
  local e = M.find(src, name)
  if not e then
    return nil
  end

  local after = src:sub(e.last + 1)
  if after:match("^%s*,") then
    -- drop the entry and the comma that followed it; collapse the space it left
    local comma = src:find(",", e.last + 1, true)
    local rest = src:sub(comma + 1):gsub("^ +", " ", 1)
    return src:sub(1, e.first - 1) .. rest
  end
  -- last entry: drop the comma that preceded it
  local before = src:sub(1, e.first - 1)
  local comma = before:match(",%s*$")
  if comma then
    before = before:sub(1, #before - #comma)
  end
  return before .. src:sub(e.last + 1)
end

-- set_classes(src, name, classes) -> new src | nil, reason
--
-- With an empty list the `class= { … }` clause is removed entirely, so the
-- entry returns to `{ name = { } }` (SPEC.md §20.3).
function M.set_classes(src, name, classes)
  local e = M.find(src, name)
  if not e then
    return nil, "no layer " .. name
  end

  local text = src:sub(e.first, e.last)
  local quoted = {}
  for _, c in ipairs(classes or {}) do
    quoted[#quoted + 1] = '"' .. c .. '"'
  end
  local list = table.concat(quoted, ", ")

  local replaced
  local cs, ce = text:find("class%s*=%s*{([^}]*)}")
  if cs then
    if list == "" then
      replaced = text:sub(1, cs - 1) .. text:sub(ce + 1)
    else
      replaced = text:sub(1, cs - 1) .. "class= { " .. list .. " }" .. text:sub(ce + 1)
    end
  else
    if list == "" then
      return src -- nothing to detach
    end
    local ns, ne = text:find("{%s*[%w_]+%s*=%s*{")
    if not ns then
      return nil, "cannot find the layer's table in its scene entry"
    end
    replaced = text:sub(1, ne) .. " class= { " .. list .. " }" .. text:sub(ne + 1)
  end

  return src:sub(1, e.first - 1) .. replaced .. src:sub(e.last + 1)
end

return M
