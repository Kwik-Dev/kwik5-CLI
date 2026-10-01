-- lib.rename — planning a rename: name validation, word-boundary hits, and the
-- copy → write → delete apply (SPEC.md §21).
--
-- A rename is worth more than `mv` only because it knows every reference. Two
-- rules make that safe, and both come from SPEC.md:
--
--   * §21.2.5 — the new name is validated before anything moves: empty, `/`,
--     `.`, whitespace, the old name itself, and an existing destination are all
--     refused (exit 3). A half-renamed project is worse than a refusal.
--   * §21.4 — a reference is found with the editor's own rule, the frontier
--     pattern `%f[%w]<name>%f[%W]` (§21.1), and *reported*: a hit the command did
--     not expect is listed and needs `--force` (Q28), so no blind `sed`-style
--     substring rewrite can corrupt `hat2` or a string value (§21.2.4).
--
-- `hits` spells the frontier rule out by hand rather than using `%f[…]`: the
-- CLI's VM is gopher-lua, whose pattern engine has no frontier pattern — the
-- pattern matches nothing at all there (§21.2.7). The hand-written rule agrees
-- with the editor's byte for byte, `_` included: `_` is not a `%w` character, so
-- `<name>_<class>` is a hit for `<name>` (which is how a class reference is
-- found) and the boundary the rule gives is not an identifier boundary.
--
-- A plan is built in full, then applied copy → write → delete: every path is
-- copied first, then every rewritten text is written, then the old paths are
-- removed. A failure in the middle leaves both copies, never a hole.

local log = require("lib.log")

local M = {}

M.RULE = "%f[%w]<name>%f[%W] (the editor's frontier rule, SPEC.md §21.1)"

-- ---------------------------------------------------------------------------
-- validating the new name
-- ---------------------------------------------------------------------------

-- validate(new_name, old_name) -> true | nil, reason (SPEC.md §21.2.5)
--
-- Book, page and layer names all become directory names (and, for a layer, a
-- scene key and a file prefix), so the same rules apply to the three. The
-- reason is meant to be printed: it says which rule was broken.
function M.validate(new_name, old_name)
  if new_name == nil or new_name == "" then
    return nil, "the new name is empty"
  end
  if new_name == old_name then
    return nil, string.format("the new name is the same as the old one (%s)", old_name)
  end
  if new_name:find("[/\\]") then
    return nil, string.format("a name cannot contain a path separator: %s", new_name)
  end
  if new_name:find("%.") then
    return nil, string.format("a name cannot contain a dot: %s", new_name)
  end
  if new_name:find("%s") then
    return nil, string.format("a name cannot contain whitespace: %q", new_name)
  end
  return true
end

-- layer_name(new_name) -> true | nil, reason
--
-- A layer name becomes a scene key (`{ <layer> = { … } }`) and the prefix of its
-- files, so it must be a Lua identifier: the CLI could otherwise write a scene
-- its own reader cannot parse (`scene.parse` reads `[%w_]+` keys).
function M.layer_name(new_name)
  if new_name:match("^[%a_][%w_]*$") then
    return true
  end
  return nil, string.format(
    "%s cannot name a layer: a layer name is a scene key and a file prefix, so use letters, digits and _",
    new_name)
end

-- new_name_arg(ctx, what, example[, extra]) -> the new name, or exit 1.
--
-- All three renames take `<old> <newName>`; `extra` is how many further
-- positionals the verb allows after those two (1 for the optional `<book>` of
-- `page rename` / `layer rename`, 0 for `book rename`).
function M.new_name_arg(ctx, what, example, extra)
  local new_name = ctx.positional[3]
  if new_name == nil or new_name == "" then
    log.failure(1, "kwik " .. what .. " rename needs a new name", example)
  end
  if #ctx.positional > 3 + (extra or 0) then
    log.failure(1, "kwik " .. what .. " rename takes two names", example)
  end
  return new_name
end

-- ---------------------------------------------------------------------------
-- the frontier rule, by hand
-- ---------------------------------------------------------------------------

-- is_word(c) -> bool. Lua's `%w`: letters and digits only; `_` is not one.
local function is_word(c)
  return c ~= "" and c:match("^%w$") ~= nil
end

-- hits(text, name) -> { offset, … }, ascending
--
-- Every position where `name` is word-bounded, exactly as
-- `%f[%w]<name>%f[%W]` finds it: the name has to start and end on a word
-- character (`%f[%w]` needs its first byte to be in `%w`, and `%f[%W]` its
-- last), and the bytes on either side must not be word characters.
function M.hits(text, name)
  local out = {}
  if type(text) ~= "string" or type(name) ~= "string" or name == "" then
    return out
  end
  if not is_word(name:sub(1, 1)) or not is_word(name:sub(-1)) then
    return out
  end

  local from = 1
  while true do
    local s, e = text:find(name, from, true)
    if not s then
      return out
    end
    if not is_word(text:sub(s - 1, s - 1)) and not is_word(text:sub(e + 1, e + 1)) then
      out[#out + 1] = s
    end
    from = s + 1
  end
end

-- describe(text, offsets) -> { {offset, line, column, source}, … }
--
-- The offsets are ascending, so the line scan is done once, in step.
function M.describe(text, offsets)
  local out = {}
  local line, start, i = 1, 1, 1
  for _, offset in ipairs(offsets) do
    while i < offset do
      if text:sub(i, i) == "\n" then
        line = line + 1
        start = i + 1
      end
      i = i + 1
    end
    local nl = text:find("\n", offset, true)
    out[#out + 1] = {
      offset = offset,
      line = line,
      column = offset - start + 1,
      source = text:sub(start, nl and (nl - 1) or #text),
    }
  end
  return out
end

-- qualifier(text, hit) -> word | nil
--
-- The `<qualifier>` of a `<qualifier>/<name>` path (a shared-asset reference:
-- `name = "page1/Layer_1"`), so a caller can tell the layer's own page from
-- another one. nil when the hit is not part of such a path.
function M.qualifier(text, hit)
  if text:sub(hit.offset - 1, hit.offset - 1) ~= "/" then
    return nil
  end
  local i, chars = hit.offset - 2, {}
  while i >= 1 do
    local c = text:sub(i, i)
    if not is_word(c) and c ~= "_" then
      break
    end
    table.insert(chars, 1, c)
    i = i - 1
  end
  if #chars == 0 then
    return nil
  end
  return table.concat(chars)
end

-- scan(text, name, classify) -> { expected = {…}, ambiguous = {…}, reported = {…} }
--
-- `classify(hit)` returns:
--
--   "expected"   the command meant to rewrite it
--   "ambiguous"  report it; `--force` accepts it
--   "report"     report it and never rewrite it — the hit is not a reference to
--                the name, it is a longer name that merely contains it
--   "ignore"     not a reference at all, not worth printing
--
-- A hit carries `offset, line, column, source, before, after` and `embedded`:
-- true when the name is part of a longer identifier or file name (`gp_hat` for
-- `hat`, `snowman_tremble` for `snowman`). The frontier rule calls both a hit,
-- because `_` is not a `%w` character, so `embedded` is what the report uses to
-- say that accepting the hit would rename the longer name too.
function M.scan(text, name, classify)
  local out = { expected = {}, ambiguous = {}, reported = {} }
  for _, hit in ipairs(M.describe(text, M.hits(text, name))) do
    hit.before = text:sub(hit.offset - 1, hit.offset - 1)
    hit.after = text:sub(hit.offset + #name, hit.offset + #name)
    hit.embedded = hit.before == "_" or hit.after == "_"
    local kind = classify and classify(hit) or "expected"
    if kind == "expected" then
      out.expected[#out.expected + 1] = hit
    elseif kind == "ambiguous" then
      out.ambiguous[#out.ambiguous + 1] = hit
    elseif kind == "report" then
      out.reported[#out.reported + 1] = hit
    end
  end
  return out
end

-- sub(text, name, new_name, hits) -> text'
--
-- The hits are replaced right to left, so their original offsets stay valid.
function M.sub(text, name, new_name, hits)
  local offsets = {}
  for _, hit in ipairs(hits) do
    offsets[#offsets + 1] = hit.offset or hit
  end
  table.sort(offsets)
  local out = text
  for i = #offsets, 1, -1 do
    local s = offsets[i]
    out = out:sub(1, s - 1) .. new_name .. out:sub(s + #name)
  end
  return out
end

-- ---------------------------------------------------------------------------
-- files
-- ---------------------------------------------------------------------------

-- rel(root, path) -> path relative to the project, for output
function M.rel(root, path)
  local prefix = root .. "/"
  if path:sub(1, #prefix) == prefix then
    return path:sub(#prefix + 1)
  end
  return path
end

-- walk(dir[, filter]) -> { paths }, recursively, in the filesystem's sorted
-- order (Go's ReadDir sorts), so a `--dry-run` plan is deterministic.
function M.walk(dir, filter, out)
  out = out or {}
  for _, name in ipairs(kwik.fs.list(dir) or {}) do
    local path = dir .. "/" .. name
    if kwik.fs.is_dir(path) then
      M.walk(path, filter, out)
    elseif not filter or filter(name, path) then
      out[#out + 1] = path
    end
  end
  return out
end

-- ---------------------------------------------------------------------------
-- the plan
-- ---------------------------------------------------------------------------

-- new_plan(kind, old, new) -> plan
--
-- kind is "book", "page" or "layer". moves/edits/ambiguous are flat lists, so
-- the same shape serves the human report and `--json`; an entry carries `page`
-- when one page owns it.
function M.new_plan(kind, old, new_name)
  return {
    kind = kind,
    old = old,
    new = new_name,
    moves = {},
    edits = {},
    ambiguous = {},
    reported = {},
    notes = {},
    applied = false,
  }
end

function M.add_move(plan, from, to, kind, page)
  plan.moves[#plan.moves + 1] = { from = from, to = to, kind = kind, page = page }
end

-- add_edit(plan, path, role, text, name, new_name, classify[, page])
--
-- Scans `text` once for `name` and rewrites the hits the classifier calls
-- "expected". A hit the classifier calls "ambiguous" is recorded on the plan and
-- is only rewritten when the plan carries `--force` — the flag *is* the
-- acceptance (SPEC.md §21.6 Q28) — so a refusal leaves the file byte-identical.
--
-- An edit is only added when something was actually rewritten, so the plan lists
-- the files the rename touches rather than every file it looked at; the edit's
-- `text` is the rewritten source, keyed at the path it ends up at (a file inside
-- a moved directory is keyed at its new path).
function M.add_edit(plan, path, role, text, name, new_name, classify, page)
  local found = M.scan(text, name, classify)

  local hits = {}
  for _, hit in ipairs(found.expected) do
    hits[#hits + 1] = hit
  end
  if plan.force then
    for _, hit in ipairs(found.ambiguous) do
      hits[#hits + 1] = hit
    end
    table.sort(hits, function(a, b)
      return a.offset < b.offset
    end)
  end

  if #hits > 0 then
    plan.edits[#plan.edits + 1] = {
      path = path,
      role = role,
      page = page,
      hits = hits,
      renamed = true,
      text = M.sub(text, name, new_name, hits),
    }
  end

  if #found.ambiguous > 0 then
    plan.ambiguous[#plan.ambiguous + 1] = {
      path = path,
      role = role,
      page = page,
      hits = found.ambiguous,
      accepted = plan.force == true,
    }
  end

  if #found.reported > 0 then
    plan.reported[#plan.reported + 1] = {
      path = path,
      role = role,
      page = page,
      hits = found.reported,
    }
  end
end

-- count_ambiguous(plan) -> n, the number of hits `--force` would accept
function M.count_ambiguous(plan)
  local n = 0
  for _, entry in ipairs(plan.ambiguous) do
    n = n + #entry.hits
  end
  return n
end

-- apply(plan, root) — copy every move, write every rewrite (and plan.hook),
-- then delete the old paths (SPEC.md §21.4's all-or-nothing, as far as a
-- filesystem allows: a copy that fails leaves the original in place, and the
-- copies are only removed once every rewrite has landed).
--
-- plan.hook is a step that belongs with the writes but is not a word-boundary
-- rewrite: the `env.book` / `env.page` repoint in Solar2D/main.lua, which
-- `lib.scaffold` already does idempotently.
function M.apply(plan, root)
  for _, m in ipairs(plan.moves) do
    local _, err = kwik.fs.copy_tree(m.from, m.to)
    if err then
      log.failure(10, "cannot copy " .. M.rel(root, m.from) .. " to " .. M.rel(root, m.to) .. ": " .. tostring(err),
        "nothing was deleted; the original paths are all still there")
    end
  end

  for _, edit in ipairs(plan.edits) do
    if edit.text ~= nil then
      local _, err = kwik.fs.write(edit.path, edit.text)
      if err then
        log.failure(10, "cannot write " .. M.rel(root, edit.path) .. ": " .. tostring(err),
          "the old paths were not deleted; the new ones may hold unrewritten copies")
      end
    end
  end

  if plan.hook then
    plan.hook(plan, root)
  end

  for _, m in ipairs(plan.moves) do
    kwik.fs.rm_rf(m.from)
  end

  plan.applied = true
end

-- ---------------------------------------------------------------------------
-- reporting
-- ---------------------------------------------------------------------------

-- hits_json(hits) -> { {line, column, source, embedded}, … }
function M.hits_json(hits)
  local out = {}
  for _, hit in ipairs(hits or {}) do
    out[#out + 1] = {
      line = hit.line,
      column = hit.column,
      source = hit.source,
      embedded = hit.embedded == true,
    }
  end
  return out
end

-- payload(plan) -> the `--json` report (the plan itself, hits included)
function M.payload(plan)
  local moves = {}
  for _, m in ipairs(plan.moves) do
    moves[#moves + 1] = { from = m.from, to = m.to, kind = m.kind, page = m.page }
  end
  local edits = {}
  for _, e in ipairs(plan.edits) do
    edits[#edits + 1] = {
      path = e.path,
      role = e.role,
      page = e.page,
      hits = M.hits_json(e.hits),
    }
  end
  local ambiguous = {}
  for _, a in ipairs(plan.ambiguous) do
    ambiguous[#ambiguous + 1] = {
      path = a.path,
      role = a.role,
      page = a.page,
      accepted = a.accepted == true,
      hits = M.hits_json(a.hits),
    }
  end
  local reported = {}
  for _, r in ipairs(plan.reported) do
    reported[#reported + 1] = {
      path = r.path,
      role = r.role,
      page = r.page,
      hits = M.hits_json(r.hits),
    }
  end

  return {
    kind = plan.kind,
    old = plan.old,
    new = plan.new,
    book = plan.book,
    page = plan.page,
    pages = plan.pages,
    env = plan.env,
    dry_run = plan.dry_run,
    force = plan.force,
    rule = M.RULE,
    moves = moves,
    edits = edits,
    ambiguous = ambiguous,
    reported = reported,
    notes = plan.notes,
    applied = plan.applied,
  }
end

-- embedded_mark(hit) -> the suffix the report adds to a hit line
--
-- A hit that is part of a longer name rewrites that longer name too when it is
-- accepted: `gp_hat` becomes `gp_cap`, `snowman_tremble` becomes
-- `cap_tremble`. The report has to say so — that is the whole point of
-- reporting a hit instead of applying one.
function M.embedded_mark(hit)
  if hit.embedded then
    return "   (part of a longer name: a rewrite takes the whole name with it)"
  end
  return ""
end

-- print_plan(plan, root) — the human plan: every move, every rewrite, every hit
function M.print_plan(plan, root)
  local what = { book = "book", page = "page", layer = "layer" }
  log.step("%s %s %s -> %s", plan.dry_run and "would rename" or "rename",
    what[plan.kind] or plan.kind, plan.old, plan.new)
  if plan.book then
    log.note("book %s%s", plan.book, plan.page and ("  page " .. plan.page) or "")
  end
  for _, p in ipairs(plan.pages or {}) do
    if p ~= plan.page then
      log.note("page %s", p)
    end
  end

  for _, m in ipairs(plan.moves) do
    log.note("  move  %s -> %s", M.rel(root, m.from), M.rel(root, m.to))
  end
  for _, edit in ipairs(plan.edits) do
    local where = M.rel(root, edit.path)
    if #edit.hits == 0 then
      log.note("  edit  %s  (%s%s)", where, edit.role,
        edit.role == "index" and ", scene name" or "")
    else
      log.note("  edit  %s  (%s, %d reference(s))", where, edit.role, #edit.hits)
      for _, hit in ipairs(edit.hits) do
        log.note("          %d:%d  %s%s", hit.line, hit.column, hit.source, M.embedded_mark(hit))
      end
    end
  end

  if plan.env then
    log.note("  edit  %s  env.%s = \"%s\"", M.rel(root, plan.env.path), plan.env.key, plan.env.to)
  end

  for _, entry in ipairs(plan.ambiguous) do
    local where = M.rel(root, entry.path)
    if entry.accepted then
      log.warn("  %s  %s: %d reference(s) accepted with --force", where, entry.role, #entry.hits)
    else
      log.warn("  %s  %s: %d possible reference(s)", where, entry.role, #entry.hits)
      for _, hit in ipairs(entry.hits) do
        log.note("          %d:%d  %s%s", hit.line, hit.column, hit.source, M.embedded_mark(hit))
      end
    end
  end

  for _, entry in ipairs(plan.reported) do
    local where = M.rel(root, entry.path)
    log.note("  %s  %s: %d reference(s) to another page or a longer name, left alone",
      where, entry.role, #entry.hits)
    for _, hit in ipairs(entry.hits) do
      log.note("          %d:%d  %s", hit.line, hit.column, hit.source)
    end
  end

  for _, note in ipairs(plan.notes) do
    log.note("%s", note)
  end
end

-- finish(plan, root, as_json)
--
-- The one order every rename uses, so the three verbs cannot drift:
--
--   1. report the plan (exit 3 first when a hit needs `--force`, printing the
--      plan either way, so a refusal says exactly which hits it means);
--   2. apply it, unless `--dry-run`;
--   3. re-emit the payload in `--json` mode, so `applied` is accurate.
function M.finish(plan, root, as_json)
  local function emit()
    if as_json then
      print(kwik.json_encode(M.payload(plan)))
    else
      M.print_plan(plan, root)
    end
  end

  if M.count_ambiguous(plan) > 0 and not plan.force then
    emit()
    M.refuse_ambiguous(plan, root)
  end

  if not as_json then
    emit()
  end

  if not plan.dry_run then
    M.apply(plan, root)
  end

  if as_json then
    emit()
  end
  return 0
end

-- refuse_ambiguous(plan, root) — exit 3 when a hit needs `--force` and it was
-- not given. Called after the plan has been printed, and before anything is
-- written, so the project is untouched (SPEC.md §21.4, Q28).
function M.refuse_ambiguous(plan, root)
  local n = M.count_ambiguous(plan)
  if n == 0 or plan.force then
    return
  end

  local where = {}
  for _, entry in ipairs(plan.ambiguous) do
    where[#where + 1] = string.format("%s (line %s)", M.rel(root, entry.path), tostring(entry.hits[1].line))
  end
  log.failure(3, string.format("%d reference(s) %s the command did not expect", n, plan.old),
    "nothing was renamed; pass --force to accept " .. table.concat(where, ", "))
end

return M
