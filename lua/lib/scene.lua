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
--
-- Real scenes carry comments, and the reference books comment out alternative
-- class lists *inside* an entry (`-- class={ "linear4test" }  }`). Brace
-- matching therefore skips comments and string literals, so their braces do not
-- unbalance the scan and a commented entry is not mistaken for a live one.

local M = {}

local function trim(s)
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

-- long_bracket(src, i) -> eqs | nil
--
-- At src[i] == "[", returns the equals-run when the source opens a long string
-- or long comment (`[[`, `[=[`, …); nil for an ordinary `[`.
local function long_bracket(src, i)
  if src:sub(i, i) ~= "[" then
    return nil
  end
  local eqs = src:sub(i + 1):match("^(=*)%[")
  return eqs
end

-- next_code(src, i) -> j, ch | nil
--
-- The next byte from `i` that is actual Lua code: comments (`--` to end of line,
-- and `--[[ … ]]`/`--[=[ … ]=]`) and string literals (`"…"`, `'…'`, `[[ … ]]`)
-- are skipped whole. Returns nil past the end.
local function next_code(src, i)
  local n = #src
  while i <= n do
    local c = src:sub(i, i)

    if c == "-" and src:sub(i + 1, i + 1) == "-" then
      local eqs = long_bracket(src, i + 2)
      if eqs then
        local close = "]" .. eqs .. "]"
        local s = src:find(close, i + 4 + #eqs, true)
        i = s and (s + #close) or (n + 1)
      else
        local nl = src:find("\n", i, true)
        i = nl and (nl + 1) or (n + 1)
      end
    elseif c == "[" and long_bracket(src, i) then
      local eqs = long_bracket(src, i)
      local close = "]" .. eqs .. "]"
      local s = src:find(close, i + 2 + #eqs, true)
      i = s and (s + #close) or (n + 1)
    elseif c == '"' or c == "'" then
      local j = i + 1
      while j <= n do
        local d = src:sub(j, j)
        if d == "\\" then
          j = j + 2
        elseif d == c then
          j = j + 1
          break
        else
          j = j + 1
        end
      end
      i = j
    else
      return i, c
    end
  end
  return nil
end

-- match_brace(src, open) -> close | nil
--
-- The offset of the `}` that closes the `{` at `open`, counting only code
-- braces. Returns nil when it is never closed.
local function match_brace(src, open)
  local depth, i = 0, open
  while true do
    local j, c = next_code(src, i)
    if not j then
      return nil
    end
    if c == "{" then
      depth = depth + 1
    elseif c == "}" then
      depth = depth - 1
      if depth == 0 then
        return j
      end
    end
    i = j + 1
  end
end

-- without_comments(src) -> src' keeps string literals and code, drops comments.
-- Used when reading an entry's `class={ … }` clause, so a commented-out clause
-- cannot be read as the live one.
local function without_comments(src)
  local out, i, n = {}, 1, #src
  while i <= n do
    local c = src:sub(i, i)
    if c == "-" and src:sub(i + 1, i + 1) == "-" then
      local eqs = long_bracket(src, i + 2)
      if eqs then
        local close = "]" .. eqs .. "]"
        local s = src:find(close, i + 4 + #eqs, true)
        i = s and (s + #close) or (n + 1)
      else
        local nl = src:find("\n", i, true)
        if nl then
          out[#out + 1] = "\n"
          i = nl + 1
        else
          i = n + 1
        end
      end
    elseif c == '"' or c == "'" then
      local quote, j = c, i + 1
      while j <= n do
        local d = src:sub(j, j)
        if d == "\\" then
          j = j + 2
        elseif d == quote then
          j = j + 1
          break
        else
          j = j + 1
        end
      end
      out[#out + 1] = src:sub(i, j)
      i = j + 1
    else
      out[#out + 1] = c
      i = i + 1
    end
  end
  return table.concat(out)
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

  local close = match_brace(src, open)
  if not close then
    return nil, "`layers = {` is never closed"
  end

  return { open = open, close = close }
end

local function entry_classes(text)
  local classes = {}
  local body = without_comments(text):match("class%s*=%s*{([^}]*)}")
  if body then
    for c in body:gmatch('"([^"]+)"') do
      classes[#classes + 1] = c
    end
  end
  return classes
end

-- scan_entries(src, open, close) -> { { name, first, last }, … }
--
-- The entries at the top level of the table whose braces are `open`/`close`:
-- each `{ <name> = … }` span, in order. Used both for the layers table itself
-- and for a parent layer's child list (SPEC.md §26.2).
local function scan_entries(src, open, close)
  local out = {}
  local i = open + 1
  while i < close do
    local s, c = next_code(src, i)
    if not s or s >= close then
      break
    end
    if c == "{" then
      local last = match_brace(src, s)
      if not last then
        break
      end
      local name = src:sub(s, last):match("^%s*{%s*([%w_]+)")
      if name then
        out[#out + 1] = { name = name, first = s, last = last }
      end
      i = last + 1
    else
      i = s + 1
    end
  end
  return out
end

-- value_span(src, first, last) -> open, close | nil
--
-- The braces of an entry's own table: the `{ … }` after its `name =`, inside
-- the entry's span. A parent's child list lives here (SPEC.md §26.2).
local function value_span(src, first, last)
  local _, open = src:find("%s*=%s*{", first)
  if not open or open > last then
    return nil
  end
  local close = match_brace(src, open)
  if not close or close > last then
    return nil
  end
  return open, close
end

-- fill_entry(src, entry) -> entry
--
-- A parent's value is a list of child entries; a flat layer's value is its
-- `class= { … }` clause. Decide per entry, recursively, so a parent with
-- children never reports a child's class as its own (SPEC.md §26.2).
local function fill_entry(src, entry)
  local open, close = value_span(src, entry.first, entry.last)
  local children = open and scan_entries(src, open, close) or {}
  if #children > 0 then
    entry.children = children
    entry.classes = {}
    for _, c in ipairs(children) do
      fill_entry(src, c)
    end
    return entry
  end
  entry.children = nil
  entry.classes = entry_classes(src:sub(entry.first, entry.last))
  return entry
end

-- parse(src) -> { { name, classes, children, first, last } } | nil, reason
--
-- Entries are the top-level `{ … }` spans inside the layers table; a parent
-- entry carries its `children` (`{ { name, classes, first, last }, … }`), which
-- is how a nested layer is represented (SPEC.md §26.2). Both the CLI's inline
-- shape and the editor/exporter's multiline one are covered by the same scan.
function M.parse(src)
  local block, reason = M.locate(src)
  if not block then
    return nil, reason
  end
  local out = {}
  for _, e in ipairs(scan_entries(src, block.open, block.close)) do
    out[#out + 1] = fill_entry(src, e)
  end
  return out, nil, block
end

-- split_path(name) -> { "a", "b", … }
local function split_path(name)
  local parts = {}
  for seg in (name or ""):gmatch("[^/]+") do
    parts[#parts + 1] = seg
  end
  return parts
end

-- find(src, name) -> entry | nil
--
-- `name` is a top-level layer (`bg`) or a nested path (`readMe/en`). A nested
-- entry comes back with `path`/`parent` set, so a caller can build its file
-- paths the same way it builds a flat layer's (SPEC.md §26.3).
function M.find(src, name)
  local entries = M.parse(src)
  if not entries then
    return nil
  end
  local parts = split_path(name)
  if #parts == 0 then
    return nil
  end

  local current
  for _, e in ipairs(entries) do
    if e.name == parts[1] then
      current = e
      break
    end
  end
  if not current then
    return nil
  end
  current.path = current.name
  if #parts == 1 then
    return current
  end

  local prefix = current.name
  for i = 2, #parts do
    local next_entry
    for _, c in ipairs(current.children or {}) do
      if c.name == parts[i] then
        next_entry = c
        break
      end
    end
    if not next_entry then
      return nil
    end
    prefix = prefix .. "/" .. next_entry.name
    next_entry.path = prefix
    next_entry.parent = prefix:match("^(.*)/[^/]+$")
    current = next_entry
  end
  return current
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

-- insert_child(src, parent, child, classes) -> new src | nil, reason
--
-- Add `{ child = { class= { … } } }` to the parent's child list, creating the
-- list when the parent has none (SPEC.md §26.5). A duplicate child is a
-- conflict, not a no-op — `layer add` reports it.
function M.insert_child(src, parent, child, classes)
  local p = M.find(src, parent)
  if not p then
    return nil, "no layer " .. parent
  end
  if p.parent then
    return nil, "layer " .. parent .. " is nested; --parent takes a top-level layer"
  end
  if #(p.children or {}) == 0 and p.classes and #p.classes > 0 then
    return nil, "layer " .. parent .. " has a class, not a child list"
  end
  for _, c in ipairs(p.children or {}) do
    if c.name == child then
      return nil, "layer " .. parent .. "/" .. child .. " is already in the scene"
    end
  end

  local open, close = value_span(src, p.first, p.last)
  if not open then
    return nil, "cannot find " .. parent .. "'s table in its scene entry"
  end

  local entry = M.render_entry(child, classes)
  local inner = src:sub(open + 1, close - 1)
  if trim(inner) == "" then
    return src:sub(1, open) .. " " .. entry .. " " .. src:sub(close)
  end
  if inner:find("\n") then
    return src:sub(1, close - 1) .. "\n        " .. entry .. "," .. src:sub(close)
  end
  -- inline: drop the space before the closing brace, like a flat insert
  local head = src:sub(1, close - 1):gsub(" +$", "")
  return head .. ", " .. entry .. src:sub(close)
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

-- rename(src, name, new_name) -> new src | nil, reason
--
-- The layer key inside its scene entry, changed in place: only the key is
-- touched, so the entry's formatting, its commented-out clauses and the rest of
-- the scene survive (SPEC.md §21.4). nil when the layer is not there, or when the
-- entry does not start with it.
--
-- The key is located by the same prefix `parse` reads
-- (`^%s*{%s*[%w_]+`), so a byte is never matched inside a longer key: an entry
-- named `hat` is only reached when the scene's entry really is `hat`.
function M.rename(src, name, new_name)
  local e = M.find(src, name)
  if not e then
    return nil, "no layer " .. name
  end

  local text = src:sub(e.first, e.last)
  local prefix = text:match("^(%s*{%s*)")
  local start = #prefix + 1
  if text:sub(start, start + #name - 1) ~= name then
    return nil, "cannot find the layer's table in its scene entry"
  end
  if text:sub(start + #name, start + #name):match("[%w_]") then
    return nil, "cannot find the layer's table in its scene entry"
  end

  return src:sub(1, e.first - 1)
    .. prefix .. new_name .. text:sub(start + #name)
    .. src:sub(e.last + 1)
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
  -- the live clause, not a commented-out one
  local live = without_comments(text)
  local cs, ce
  if live:find("class%s*=%s*{") then
    cs, ce = text:find("class%s*=%s*{([^}]*)}")
  end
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

-- ---------------------------------------------------------------------------
-- the scene's `commands = { "a", "b" }` list
-- ---------------------------------------------------------------------------

-- locate the `commands = { … }` list of a scene, in either shape.
function M.locate_commands(src)
  if not src then
    return nil, "no scene"
  end
  local s, open = src:find("commands%s*=%s*{")
  if not s then
    return nil, "no `commands = { … }` list"
  end
  local close = match_brace(src, open)
  if not close then
    return nil, "`commands = {` is never closed"
  end
  return { open = open, close = close }
end

-- parse_commands(src) -> { name, … } | nil, reason
function M.parse_commands(src)
  local block, reason = M.locate_commands(src)
  if not block then
    return nil, reason
  end
  local names = {}
  for name in src:sub(block.open + 1, block.close - 1):gmatch("['\"]([^'\"]+)['\"]") do
    names[#names + 1] = name
  end
  return names
end

-- has_command(src, name) -> bool
function M.has_command(src, name)
  for _, n in ipairs(M.parse_commands(src) or {}) do
    if n == name then
      return true
    end
  end
  return false
end

-- insert_command(src, name) -> src', added | nil, reason
--
-- Idempotent: an already-named command returns the source unchanged with
-- added = false.
function M.insert_command(src, name)
  local block, reason = M.locate_commands(src)
  if not block then
    return nil, reason
  end
  if M.has_command(src, name) then
    return src, false
  end

  local inner = src:sub(block.open + 1, block.close - 1)
  if trim(inner) == "" then
    return src:sub(1, block.open) .. ' "' .. name .. '" ' .. src:sub(block.close), true
  end
  if inner:find("\n") then
    return src:sub(1, block.close - 1) .. '\n      "' .. name .. '",' .. src:sub(block.close), true
  end

  -- inline: keep the list on one line, with a comma before the new entry
  local head = src:sub(1, block.close - 1)
  local tail = head:match("([ \t]*)$") or ""
  local body = head:sub(1, #head - #tail)
  if body:sub(-1) ~= "," then
    body = body .. ","
  end
  return body .. ' "' .. name .. '"' .. tail .. src:sub(block.close), true
end

-- remove_command(src, name) -> src' | nil, reason
function M.remove_command(src, name)
  local block, reason = M.locate_commands(src)
  if not block then
    return nil, reason
  end
  local inner = src:sub(block.open + 1, block.close - 1)

  local start, stop
  for _, quote in ipairs({ '"', "'" }) do
    local quoted = quote .. name .. quote
    local s, e = inner:find(quoted, 1, true)
    if s then
      start, stop = s, e
      break
    end
  end
  if not start then
    return nil, "no command " .. name
  end

  if inner:sub(stop + 1):match("^%s*,") then
    -- drop the entry and the comma that followed it
    local comma = inner:find(",", stop + 1, true)
    inner = inner:sub(1, start - 1) .. inner:sub(comma + 1)
  else
    -- last entry: drop the comma that preceded it
    local before = inner:sub(1, start - 1)
    local comma = before:match(",%s*$")
    if comma then
      before = before:sub(1, #before - #comma)
    end
    inner = before .. inner:sub(stop + 1)
  end

  return src:sub(1, block.open) .. inner .. src:sub(block.close)
end

-- locate_table(src, name) -> open, close | nil, nil, reason
--
-- The braces of a `name = { … }` table, skipping comments and strings so a
-- commented-out `audios = { … }` cannot be mistaken for the live one. `reason`
-- is `"missing"` when there is no such table, or the malformed message.
local function locate_table(src, name)
  -- `find` returns (start, end); end is the `{` itself. Match on the original
  -- source (like `M.locate`): `match_brace` skips comments/strings by scanning
  -- code, and `without_comments` is not length-preserving here.
  local _, open = src:find(name .. "%s*=%s*{")
  if not open or src:sub(open, open) ~= "{" then
    return nil, nil, "missing"
  end
  local close = match_brace(src, open)
  if not close then
    return nil, nil, "the `" .. name .. "` table is not closed"
  end
  return open, close
end

-- insert_audio(src, kind, name) -> src' | nil, reason
--
-- Append an audio component's name to `components.audios.<kind>` in a page
-- scene, or create the `<kind>` list. The scene's audio list is the only place
-- a page-level audio component is named (SPEC.md §23.4); it is read by
-- `lib.asset.referenced`. A name that is already there is left alone.
function M.insert_audio(src, kind, name)
  local aopen, aclose, reason = locate_table(src, "audios")
  if not aopen then
    return nil, reason == "missing" and "no `audios = {` table in the scene" or reason
  end

  local quoted = '"' .. name .. '"'
  local body = src:sub(aopen + 1, aclose - 1)

  local topen, tclose, terr = locate_table(body, kind)
  if not topen and terr ~= "missing" then
    return nil, terr
  end
  if topen then
    local inner = body:sub(topen + 1, tclose - 1)
    if inner:find(quoted, 1, true) then
      return src
    end
    local trimmed = inner:gsub("[ \t\r\n]+$", "")
    local insert = trimmed == "" and (" " .. quoted .. " ") or (trimmed .. ", " .. quoted)
    local updated = body:sub(1, topen) .. insert .. inner:sub(#trimmed + 1) .. body:sub(tclose)
    return src:sub(1, aopen) .. updated .. src:sub(aclose)
  end

  if body:match("^%s*$") then
    -- an inline empty list: `audios = { }`
    return src:sub(1, aopen) .. " " .. kind .. " = { " .. quoted .. " } " .. src:sub(aclose)
  end
  local indent = body:match("\n([ \t]*)%S") or "  "
  return src:sub(1, aopen) .. "\n" .. indent .. kind .. " = { " .. quoted .. " }," .. body
    .. src:sub(aclose)
end

return M
