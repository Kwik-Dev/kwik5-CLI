-- lib.diff — the unified line diff `layer diff` and `command diff` print.
--
-- A plain LCS line diff; the files are small enough that O(n·m) is free. It
-- replaces runs of unchanged lines longer than twice the context with an
-- ellipsis line, so a diff of two similar files stays readable.
--
-- Extracted from `commands/layer.lua` when `command diff` (ROADMAP 4.2) needed
-- the same output; the two verbs must not drift.

local M = {}

local function split_lines(text)
  local out = {}
  for line in (text .. "\n"):gmatch("([^\n]*)\n") do
    out[#out + 1] = line
  end
  return out
end

-- lcs_ops(a, b) -> { {op, text} }, op in "same" | "del" | "add"
local function lcs_ops(a, b)
  local n, m = #a, #b
  local dp = {}
  for i = 0, n do
    dp[i] = {}
    for j = 0, m do
      dp[i][j] = 0
    end
  end
  for i = n - 1, 0, -1 do
    for j = m - 1, 0, -1 do
      if a[i + 1] == b[j + 1] then
        dp[i][j] = dp[i + 1][j + 1] + 1
      else
        dp[i][j] = math.max(dp[i + 1][j], dp[i][j + 1])
      end
    end
  end

  local ops = {}
  local i, j = 0, 0
  while i < n and j < m do
    if a[i + 1] == b[j + 1] then
      ops[#ops + 1] = { "same", a[i + 1] }
      i, j = i + 1, j + 1
    elseif dp[i + 1][j] >= dp[i][j + 1] then
      ops[#ops + 1] = { "del", a[i + 1] }
      i = i + 1
    else
      ops[#ops + 1] = { "add", b[j + 1] }
      j = j + 1
    end
  end
  while i < n do
    ops[#ops + 1] = { "del", a[i + 1] }
    i = i + 1
  end
  while j < m do
    ops[#ops + 1] = { "add", b[j + 1] }
    j = j + 1
  end
  return ops
end

-- unified(a, b, label_a, label_b, context) -> text, added, removed
function M.unified(a, b, label_a, label_b, context)
  context = context or 3
  local ops = lcs_ops(split_lines(a), split_lines(b))
  local lines = { "--- " .. label_a, "+++ " .. label_b }
  local added, removed = 0, 0
  local i = 1
  while i <= #ops do
    if ops[i][1] == "same" then
      local j = i
      while j <= #ops and ops[j][1] == "same" do
        j = j + 1
      end
      local run = j - i
      if run > context * 2 then
        for k = i, i + context - 1 do
          lines[#lines + 1] = " " .. ops[k][2]
        end
        lines[#lines + 1] = "  … " .. (run - context * 2) .. " unchanged line(s)"
        for k = j - context, j - 1 do
          lines[#lines + 1] = " " .. ops[k][2]
        end
      else
        for k = i, j - 1 do
          lines[#lines + 1] = " " .. ops[k][2]
        end
      end
      i = j
    elseif ops[i][1] == "del" then
      lines[#lines + 1] = "-" .. ops[i][2]
      removed = removed + 1
      i = i + 1
    else
      lines[#lines + 1] = "+" .. ops[i][2]
      added = added + 1
      i = i + 1
    end
  end
  return table.concat(lines, "\n"), added, removed
end

return M
