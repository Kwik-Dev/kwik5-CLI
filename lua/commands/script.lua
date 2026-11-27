-- commands/script — run and inspect the embedded book-pipeline set (D19).
--
--   kwik script list  [--json]
--   kwik script which <name> [--script <path>] [--json]
--   kwik script run   [--project <dir>] [--script <path>] [--dry-run] [--json] <name> [args…]
--   kwik script diff  <name> [--script <path>] [--json]
--
-- The set is embedded (`share/scripts/`), verified against its manifest, and
-- materialised into a temporary directory per run (lib/scripts.lua). A project
-- never carries a copy: the template ships no `Scripts/` at all, and `kwik`
-- never looks there.
--
-- **Everything after `<name>` belongs to the script**, verbatim — flags
-- included — so this works without a `--`:
--
--   kwik script run chroma_key probe clip.mp4 --color '#00B140'
--
-- CLI flags therefore go *before* the name for `run`; the other verbs accept them
-- on either side, since they run nothing. That is why this command parses its
-- own prefix instead of using `lib.args`: the generic parser treats
-- `--dry-run <name>` as `dry_run = "<name>"` (any flag followed by a non-dash
-- token takes it as a value), which would swallow the script name. Declaring the
-- arity per flag here makes the split unambiguous.
--
-- Exit codes follow SPEC.md §13: 1 usage, 3 a bad path or config, 8 the Python
-- toolchain missing or the script failing, 10 a packaging bug in this binary.

local log = require("lib.log")
local scripts = require("lib.scripts")

local M = {}

local VERBS = { list = true, run = true, which = true, diff = true }

local USAGE = table.concat({
  "usage: kwik script list [--json]",
  "       kwik script which <name> [--script <path>] [--json]",
  "       kwik script run [--project <dir>] [--script <path>] [--dry-run] [--json] <name> [args…]",
  "       kwik script diff <name> [--script <path>] [--json]",
  "",
  "       everything after <name> is passed to the script, flags included",
}, "\n       ")

--: The flags this command owns, and whether each takes a value.
local CLI_FLAGS = {
  project = "value",
  script = "value",
  ["dry-run"] = "bool",
  json = "bool",
  quiet = "bool",
}

-- ---------------------------------------------------------------------------
-- parsing
-- ---------------------------------------------------------------------------

-- parse(argv, verb) -> { flags, name, tail }
--
-- Walks the raw argv: `kwik` and `script` (already consumed by cli.lua) are
-- skipped, the verb is matched, then flags are read until the first token that
-- is not one of them — that token is the script name. Everything after the name
-- is the script's, untouched.
local function parse(argv, verb)
  local out = { flags = {}, tail = {}, name = nil }
  local i = 1

  -- skip: `<kwik> script <verb>`
  while i <= #argv and argv[i] ~= verb do
    i = i + 1
  end
  if i > #argv then
    return out
  end
  i = i + 1

  while i <= #argv do
    local a = argv[i]

    if a == "--" then
      -- explicit separator: the next token is the name (if any), the rest is the
      -- script's
      i = i + 1
      if i <= #argv then
        out.name = argv[i]
        i = i + 1
      end
      break
    end

    local key, inline = a:match("^%-%-([%w%-_]+)=(.*)$")
    if key then
      out.flags[key] = inline
      i = i + 1
    elseif a:sub(1, 2) == "--" then
      local k = a:sub(3)
      if CLI_FLAGS[k] == "value" then
        local nxt = argv[i + 1]
        if nxt ~= nil and nxt:sub(1, 1) ~= "-" then
          out.flags[k] = nxt
          i = i + 2
        else
          out.flags[k] = true
          i = i + 1
        end
      else
        out.flags[k] = true
        i = i + 1
      end
    elseif a:sub(1, 1) == "-" and #a > 1 then
      out.flags[a:sub(2)] = true
      i = i + 1
    else
      out.name = a
      i = i + 1
      break
    end
  end

  for j = i, #argv do
    out.tail[#out.tail + 1] = argv[j]
  end

  -- For the verbs that run nothing, a trailing flag is still a CLI flag
  -- (`kwik script which render_pages --json` must work). For `run` the tail is
  -- the script's, verbatim, because a pipeline tool has its own `--check`,
  -- `--project` and `--json`.
  if verb ~= "run" then
    local kept = {}
    local k = 1
    while k <= #out.tail do
      local a = out.tail[k]
      local key, inline = a:match("^%-%-([%w%-_]+)=(.*)$")
      if key and CLI_FLAGS[key] then
        out.flags[key] = inline
        k = k + 1
      elseif a:sub(1, 2) == "--" and CLI_FLAGS[a:sub(3)] then
        local name = a:sub(3)
        if CLI_FLAGS[name] == "value" and out.tail[k + 1] and out.tail[k + 1]:sub(1, 1) ~= "-" then
          out.flags[name] = out.tail[k + 1]
          k = k + 2
        else
          out.flags[name] = true
          k = k + 1
        end
      else
        kept[#kept + 1] = a
        k = k + 1
      end
    end
    out.tail = kept
  end

  return out
end

local function require_name(parsed, verb)
  if not parsed.name then
    log.failure(1, "kwik script " .. verb .. " needs a script name", USAGE)
  end
  return parsed.name
end

local function short(digest)
  return digest and digest:sub(1, 12) or "—"
end

-- ---------------------------------------------------------------------------
-- list
-- ---------------------------------------------------------------------------

local function list(ctx, parsed)
  local entries = scripts.list()
  if not entries then
    log.failure(10, "the embedded script set is unreadable", "this is a CLI packaging bug")
  end
  local counts = scripts.counts()
  local python, py_source = scripts.python()

  if parsed.flags.json then
    log.set_quiet(true)
    local out = {
      count = #entries,
      counts = counts,
      python = python,
      pythonSource = py_source,
      scripts = {},
    }
    for _, entry in ipairs(entries) do
      out.scripts[#out.scripts + 1] = {
        name = entry.name,
        file = entry.file,
        kind = entry.kind,
        sha256 = entry.sha256,
        requires = entry.requires or {},
        minPython = entry.min_python,
      }
    end
    print(kwik.json_encode(out))
    return 0
  end

  log.step("%d scripts, %d templates (embedded)", counts.scripts, counts.templates)
  local width = 0
  for _, entry in ipairs(entries) do
    width = math.max(width, #entry.name)
  end
  for _, entry in ipairs(entries) do
    local requires = (entry.requires and #entry.requires > 0)
      and ("  [" .. table.concat(entry.requires, ", ") .. "]") or ""
    log.note("%-" .. (width + 2) .. "s %s  %s%s", entry.name,
      entry.kind == "template" and "tpl" or "py ", short(entry.sha256), requires)
  end
  if python then
    log.note("python: %s (%s)", python, py_source)
  else
    log.warn("python3 was not found — `kwik script run` needs it (kwik setup)")
  end
  return 0
end

-- ---------------------------------------------------------------------------
-- which
-- ---------------------------------------------------------------------------

local function which(ctx, parsed)
  local name = require_name(parsed, "which")
  local external = parsed.flags.script
  local entry, err = scripts.get(name)

  if not entry and not external then
    log.failure(1, tostring(err), "run `kwik script list` to see the set")
  end

  local source = "embedded"
  if external then
    source = "--script"
    if not kwik.fs.is_file(external) then
      log.failure(3, "cannot read " .. external, "pass --script <path to a .py>")
    end
  end

  local python, py_source = scripts.python()

  if parsed.flags.json then
    log.set_quiet(true)
    print(kwik.json_encode({
      name = name,
      source = source,
      path = external or (entry and ("share/" .. scripts.DIR .. "/" .. entry.file)) or nil,
      file = (entry and entry.file) or external,
      kind = entry and entry.kind or nil,
      sha256 = entry and entry.sha256 or nil,
      requires = (entry and entry.requires) or {},
      python = python,
      pythonSource = py_source,
    }))
    return 0
  end

  log.ok("%s (%s)", name, source)
  if entry then
    log.note("file: share/%s/%s", scripts.DIR, entry.file)
    log.note("kind: %s", entry.kind or "script")
    log.note("sha256: %s", entry.sha256)
    if entry.requires and #entry.requires > 0 then
      log.note("requires: %s", table.concat(entry.requires, ", "))
    end
  end
  if external then
    log.note("external: %s", tostring(kwik.fs.sha256(external)))
  end
  if python then
    log.note("python: %s (%s)", python, py_source)
  else
    log.warn("python3 was not found on PATH")
  end
  return 0
end

-- ---------------------------------------------------------------------------
-- run
-- ---------------------------------------------------------------------------

local function run(ctx, parsed)
  local name = parsed.name
  if not name then
    log.failure(1, "kwik script run needs a script name", USAGE)
  end

  -- `--json` is a machine-readable contract: stdout carries the document and
  -- nothing else, so mute human progress before anything can write (the rule
  -- `kwik psd --json` already follows).
  local json = parsed.flags.json == true
  if json then
    log.set_quiet(true)
  end

  local opts = {
    project = type(parsed.flags.project) == "string" and parsed.flags.project or ".",
    script = type(parsed.flags.script) == "string" and parsed.flags.script or nil,
  }
  if not kwik.fs.is_dir(opts.project) then
    log.failure(3, "no such directory: " .. tostring(opts.project), "pass --project <dir>")
  end

  local plan = scripts.resolve(name, parsed.tail, opts)

  -- A project is where book.yaml and the art live. It is not required — `--help`
  -- and single-image tools run anywhere — but a missing one is worth saying out
  -- loud before a script writes into the wrong tree.
  if not json and not kwik.fs.is_file(opts.project .. "/book.yaml")
    and not require("lib.project").load(opts.project) then
    log.warn("%s has no book.yaml: the scripts resolve their data from here anyway",
      opts.project)
  end

  if json then
    local out = {
      name = plan.name,
      file = plan.file,
      kind = plan.kind,
      sha256 = plan.digest,
      requires = plan.requires,
      project = plan.project,
      python = plan.python,
      pythonSource = plan.pythonSource,
      argv = plan.argv,
      dryRun = parsed.flags["dry-run"] == true,
      ran = false,
    }
    if out.dryRun then
      print(kwik.json_encode(out))
      return 0
    end
    local code, stdout = scripts.run(name, parsed.tail, {
      project = opts.project,
      script = opts.script,
      capture = true,
    })
    out.ran = true
    out.stdout = stdout or ""
    print(kwik.json_encode(out))
    return code
  end

  if parsed.flags["dry-run"] then
    log.step("planning `kwik script run %s` (dry run): nothing is written", name)
    log.note("file: %s (%s)", tostring(plan.file), plan.kind)
    if plan.digest then
      log.note("sha256: %s", plan.digest)
    end
    log.note("python: %s (%s)", plan.python, plan.pythonSource)
    log.note("cwd: %s", plan.project)
    log.note("argv: %s", #parsed.tail > 0 and table.concat(parsed.tail, " ") or "(none)")
    return 0
  end

  return scripts.run(name, parsed.tail, opts)
end

-- ---------------------------------------------------------------------------
-- diff
-- ---------------------------------------------------------------------------

-- There is no project copy to diff against any more (§8.7: existing projects are
-- recreated, not migrated). `diff` therefore compares the embedded file with a
-- file named by --script, and otherwise states the rule rather than pretending to
-- compare something.
local function diff(ctx, parsed)
  local name = require_name(parsed, "diff")
  local entry, err = scripts.get(name)
  if not entry then
    log.failure(1, tostring(err), "run `kwik script list` to see the set")
  end
  local external = parsed.flags.script

  if not external then
    if parsed.flags.json then
      log.set_quiet(true)
      print(kwik.json_encode({
        name = name, source = "embedded", same = true, embedded = entry.sha256,
        projectCopy = false,
      }))
      return 0
    end
    log.ok("%s: embedded only (no project copy exists by design)", name)
    log.note("sha256: %s", entry.sha256)
    log.note("to compare a working copy: kwik script diff %s --script <path>", name)
    return 0
  end

  if not kwik.fs.is_file(external) then
    log.failure(3, "cannot read " .. external, "pass --script <path to a .py>")
  end
  local actual = kwik.fs.sha256(external)
  local same = actual == entry.sha256

  if parsed.flags.json then
    log.set_quiet(true)
    print(kwik.json_encode({
      name = name, same = same, embedded = entry.sha256, external = actual, path = external,
    }))
    return 0
  end
  if same then
    log.ok("%s matches the embedded copy", external)
    return 0
  end
  log.warn("%s differs from the embedded %s", external, entry.file)
  log.note("embedded: %s", entry.sha256)
  log.note("external: %s", tostring(actual))
  return 0
end

local HANDLERS = { list = list, run = run, which = which, diff = diff }

function M.run(ctx)
  local verb = ctx.positional[1]
  if verb == nil then
    log.failure(1, "kwik script needs a verb", USAGE)
  end
  if not VERBS[verb] then
    log.failure(1, string.format("unknown `kwik script` verb %q", verb), USAGE)
  end
  return HANDLERS[verb](ctx, parse(ctx.argv or {}, verb))
end

return M
