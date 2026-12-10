-- lib.luaformat — the two whitespace transforms the Solar2D editor applies to
-- every Lua file it renders (kwik/editor/util.lua, `M.saveLua`):
--
--   1. `\r\n` → `\n`, then **every** run of newlines collapses to one, so the
--      generated file has no blank lines at all (`output:gsub("\n\n+", "\n")` —
--      not "duplicated" blank lines: a single blank line disappears too);
--   2. the code is re-indented, two spaces per level
--      (`formatter.indentcode(output, "\n", true, "  ")`).
--
-- The editor does (2) with Metalua, walking the Lua AST. gopher-lua has no
-- Metalua, so this is a line-based indenter. It only has to produce the same
-- readable shape — whitespace carries no meaning in Lua outside strings and
-- comments, and those are the one thing it refuses to touch:
--
--   * a line that starts inside a long string (`[[ … ]]`, `[==[ … ]==]`) or a
--     block comment (`--[[ … ]]`) is emitted verbatim, so `ActionCommand.model =
--     [[ {…} ]]` keeps its body byte-for-byte;
--   * a whitespace-only line is emitted verbatim too (Metalua does not own it,
--     and `"\n\n+" → "\n"` never matched it — an editor-saved action file still
--     carries `    ` lines);
--   * short strings, `--` line comments and long brackets are skipped when the
--     block/brace depth is counted, so a `}` or an `end` inside a string cannot
--     shift the indentation.
--
-- A file that the editor saved and one the CLI saved therefore differ only where
-- the templates differ, not in whitespace.

local M = {}

local UNIT = "  "

local function long_bracket_level(line, init)
  -- `^%[` anchors at `init`, so this matches `[[` / `[=[` starting there.
  local eq = line:match("^%[(=*)%[", init)
  if eq then
    return #eq
  end
  return nil
end

local function close_pattern(level)
  return "]" .. string.rep("=", level) .. "]"
end

-- scan(line, state) -> code
--
-- Returns the part of the line that is *code*, with strings and comments
-- replaced by spaces, and updates `state` when a long bracket stays open at the
-- end of the line (`state.long_level`) or a block comment does
-- (`state.comment_level`).
local function scan(line, state)
  local code = {}
  local i, n = 1, #line

  while i <= n do
    if state.long_level then
      local close = line:find(close_pattern(state.long_level), i, true)
      if not close then
        return table.concat(code)
      end
      i = close + state.long_level + 2
      state.long_level = nil
      code[#code + 1] = " "
    elseif state.comment_level then
      local close = line:find(close_pattern(state.comment_level), i, true)
      if not close then
        return table.concat(code)
      end
      i = close + state.comment_level + 2
      state.comment_level = nil
      code[#code + 1] = " "
    else
      local c = line:sub(i, i)
      if c == "-" and line:sub(i + 1, i + 1) == "-" then
        local level = line:match("^%-%-%[(=*)%[", i)
        if level then
          state.comment_level = #level
          i = i + 4 + #level
        else
          break -- line comment: the rest carries no code
        end
        code[#code + 1] = " "
      elseif c == '"' or c == "'" then
        local quote = c
        i = i + 1
        while i <= n do
          local d = line:sub(i, i)
          if d == "\\" then
            i = i + 2
          elseif d == quote then
            i = i + 1
            break
          else
            i = i + 1
          end
        end
        code[#code + 1] = " "
      else
        local level = c == "[" and long_bracket_level(line, i)
        if level then
          state.long_level = level
          i = i + 2 + level
          code[#code + 1] = " "
        else
          code[#code + 1] = c
          i = i + 1
        end
      end
    end
  end

  return table.concat(code)
end

-- Keywords that open and close an indented block. `for`/`while`/`if` are not
-- counted: their `do`/`then` already is, and counting both would over-indent.
-- `elseif` is a closer *and* re-opens with its own `then`, so the two cancel;
-- `else` is a display-only close (see `leading_closers`) and carries no delta.
local OPENERS = { ["do"] = true, ["then"] = true, ["repeat"] = true, ["function"] = true }
local CLOSERS = { ["end"] = true, ["until"] = true, ["elseif"] = true }

local function count_plain(s, needle)
  local _, n = s:gsub(needle, "")
  return n
end

-- analyse(code) -> depth delta carried by this line
--
-- A keyword that is a field name (`t.end`, `t:do`) or a table key (`do = 1`) is
-- not a block token, so it is skipped by looking at its neighbours.
local function analyse(code)
  local delta = 0
  for start, word, stop in code:gmatch("()([%a_][%w_]*)()") do
    local before = code:sub(start - 1, start - 1)
    local after = code:sub(stop):match("^%s*(.)")
    local is_name = before == "." or before == ":" or after == "="
    if not is_name then
      if OPENERS[word] then
        delta = delta + 1
      elseif CLOSERS[word] then
        delta = delta - 1
      end
    end
  end
  delta = delta + count_plain(code, "%{") - count_plain(code, "}")
  return delta
end

-- leading_closers(code) -> how many levels this line dedents before printing
--
-- `}` and the block-closing keywords: `end`, `until`, and `else`/`elseif`, whose
-- bodies print one level in even though the line itself dedents.
local function leading_closers(code)
  local rest = code:match("^%s*(.*)$")
  local n = 0
  while rest:sub(1, 1) == "}" do
    n = n + 1
    rest = rest:sub(2):match("^%s*(.*)$")
  end
  local word = rest:match("^([%a_][%w_]*)")
  if word == "end" or word == "until" or word == "else" or word == "elseif" then
    n = n + 1
  end
  return n
end

-- collapse_blank_lines(source) -> source with no blank lines
function M.collapse_blank_lines(source)
  return (source:gsub("\r\n", "\n"):gsub("\n\n+", "\n"))
end

-- indent(source[, unit]) -> source re-indented, long strings and block comments
-- left untouched
function M.indent(source, unit)
  unit = unit or UNIT

  if source:sub(-1) ~= "\n" then
    source = source .. "\n"
  end

  local state = {}
  local out = {}
  local depth = 0

  for line in source:gmatch("(.-)\n") do
    local inside = state.long_level ~= nil or state.comment_level ~= nil
    local code = scan(line, state)

    if inside then
      -- string/comment content: byte-for-byte, indentation is data here
      out[#out + 1] = line
      out[#out + 1] = "\n"
    else
      local trimmed = line:match("^%s*(.-)%s*$")
      if trimmed == "" then
        -- Metalua leaves a line it does not own exactly as it found it: this is
        -- why an editor-saved action file still carries `    ` lines. A line
        -- that is empty in the template stays empty.
        out[#out + 1] = line
        out[#out + 1] = "\n"
      else
        local level = depth - leading_closers(code)
        if level < 0 then
          level = 0
        end
        out[#out + 1] = unit:rep(level)
        out[#out + 1] = trimmed
        out[#out + 1] = "\n"
      end
      depth = depth + analyse(code)
      if depth < 0 then
        depth = 0
      end
    end
  end

  local formatted = table.concat(out)
  -- the editor's formatter guarantees exactly one trailing newline
  return (formatted:gsub("\n*$", "")) .. "\n"
end

-- format(source) -> what `saveLua` would have written
function M.format(source)
  if type(source) ~= "string" or source == "" then
    return source
  end
  return M.indent(M.collapse_blank_lines(source))
end

return M
