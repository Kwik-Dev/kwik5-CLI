-- lib.editor_session — the headless JSONL protocol of `kwik editor`
-- (docs/EDITOR.md §6, §7).
--
-- One JSON object per line on stdin, one response per line on stdout. The
-- request's `id` is mandatory and echoed in every response; a line that cannot
-- be parsed answers `{"id":null,"ok":false,"error":{"code":1,…}}` and the stream
-- stays in sync.
--
--   {"id":1,"cmd":"state"}
--   {"id":2,"cmd":"layer.set","book":"B","page":"p","layer":"readMe/en","args":{"width":200},"dryRun":true}
--   {"id":3,"cmd":"select","layer":"rect_0","table":"layerTable"}
--   {"id":4,"cmd":"screenshot"}
--   {"id":5,"cmd":"quit"}
--
-- `cmd` is `<noun>[.<verb>]` (`state`, `layer.set`, `select`, `quit`). The
-- mapping onto the controller's `{noun, verb, target, args, flags}` (§4.1) is
-- the one the request names, key by key:
--
--   * the address keys (`lib.editor_tables.ADDRESS_KEYS`: `book`, `page`,
--     `layer`, `class`, `action`, `command`, `asset`), at the top level or
--     inside `target`, become the command's `target`;
--   * `args` is the verb's own argument map, passed through unchanged;
--   * the `flags` object and every other top-level key are the option set,
--     passed through unchanged (a dashed spelling is the controller's own);
--   * `id` is the protocol's id, never a flag — a live row's own `id` goes in
--     `args.id` or `flags.id`.
--
-- Default is **stop-on-error**: the first `ok:false` ends the stream and the
-- process exits with that code. `--continue` keeps reading and exits with the
-- first error's code. `quit` answers and exits 0, even mid-stream. Exit codes
-- are SPEC.md §13's (0 ok, 1 usage, 3 miss, 4 live, 9 not a project, 10 bug).
--
-- `--out <file>` tees the request+response log: the line as received, then the
-- line answered, in order. Blank (whitespace-only) lines are not commands and
-- are skipped, so a formatted script or a trailing newline answers nothing.

local Editor = require("lib.editor_controller")
local editor_tables = require("lib.editor_tables")
local log = require("lib.log")

local M = {}

-- The option names the controller's rows read (docs/EDITOR.md §4.7), every
-- spelling included. A `--flag` that is not one of these is a usage error, so a
-- typo cannot be silently ignored on the way to a write; the spelling is kept as
-- typed and the controller accepts the dashed aliases too.
M.FLAGS = {
  actions = true, actionsFile = true, ["actions-file"] = true,
  against = true, alt = true, asset = true, channel = true, classes = true,
  color = true, ["dummy-color"] = true, control = true,
  ["delta-x"] = true, ["delta-y"] = true, deltaX = true, deltaY = true,
  direction = true, dryRun = true, ["dry-run"] = true, empty = true,
  edit = true, folder = true, force = true, from = true, id = true, image = true,
  images = true, index = true, new = true, noAttach = true, ["no-attach"] = true,
  noDummy = true,
  ["no-dummy"] = true, noReplace = true, ["no-replace"] = true,
  noTarget = true, ["no-target"] = true, ["num-taps"] = true, numTaps = true,
  orphans = true, out = true, pages = true, parent = true, phase = true,
  propsFile = true, ["props-file"] = true, props = true, prune = true,
  replace = true, rotation = true, ["settle-ms"] = true, settleMs = true,
  shape = true, size = true, ["dummy-size"] = true, source = true,
  summary = true, table = true, editorTable = true, ["editor-table"] = true,
  type = true, unset = true, x = true, y = true,
}

-- Keys that are the protocol's or the command table's own, never an option.
local RESERVED = { id = true, cmd = true, args = true, flags = true, target = true }

local function default_read()
  return io.read("*l")
end

local function default_write(text)
  print(text)
end

-- encode(response) -> one JSON line
--
-- Lua has no null, so a response with no `id` (an unparsable line) cannot carry
-- the required `"id":null` through kwik.json_encode: the key is spliced back
-- after the opening brace, which the encoder always writes first.
local function encode(response)
  local text
  if response.id ~= nil then
    text = kwik.json_encode(response)
  else
    local rest = {}
    for key, value in pairs(response) do
      if key ~= "id" then
        rest[key] = value
      end
    end
    text = '{"id":null,' .. kwik.json_encode(rest):sub(2)
  end
  -- An empty Lua table encodes as {} (host/json.go); `warnings` is an array, so
  -- spell the empty case [] the way docs/EDITOR.md section 7 does.
  return (text:gsub('"warnings":{}', '"warnings":[]'))
end

-- is_object(value) -> bool. A decoded JSON object has string keys only; an array
-- (or a scalar) is not a command.
local function is_object(value)
  if type(value) ~= "table" then
    return false
  end
  for key in pairs(value) do
    if type(key) ~= "string" then
      return false
    end
  end
  return true
end

local function unparsable()
  return {
    id = nil,
    ok = false,
    error = { code = 1, message = "unparsable command", hint = "one JSON object per line" },
  }
end

-- command_of(request, opts) -> cmd — the controller's {noun, verb, target, args,
-- flags}, or a usage error (raised, and answered with the request's id).
local function command_of(request, opts)
  local text = request.cmd
  if type(text) ~= "string" or text == "" then
    log.failure(1, "cmd must be a non-empty string",
      'for example: {"id":1,"cmd":"state"}')
  end

  local noun, verb = text:match("^([^.]+)%.(.+)$")
  if not noun then
    noun = text
  end

  if request.args ~= nil and type(request.args) ~= "table" then
    log.failure(1, "args must be an object", 'for example: {"id":1,"cmd":"layer.set","args":{"width":200}}')
  end
  if request.target ~= nil and type(request.target) ~= "table" then
    log.failure(1, "target must be an object", 'for example: {"id":1,"cmd":"layer.get","target":{"layer":"bg"}}')
  end
  if request.flags ~= nil and type(request.flags) ~= "table" then
    log.failure(1, "flags must be an object", 'for example: {"id":1,"cmd":"layer.set","flags":{"dryRun":true}}')
  end

  local target, flags = {}, {}
  for key, value in pairs(request.target or {}) do
    if editor_tables.is_address(key) then
      target[key] = value
    else
      log.failure(1, "unknown target field " .. tostring(key),
        editor_tables.address_hint())
    end
  end
  for key, value in pairs(request.flags or {}) do
    flags[key] = value
  end
  for key, value in pairs(request) do
    if editor_tables.is_address(key) then
      target[key] = value
    elseif not RESERVED[key] then
      flags[key] = value
    end
  end

  -- `--book`/`--page` select the session's default target (docs/EDITOR.md §6):
  -- a command that names its own keeps it.
  if opts.book and target.book == nil then
    target.book = opts.book
  end
  if opts.page and target.page == nil then
    target.page = opts.page
  end
  if opts.dry_run and flags.dryRun == nil and flags["dry-run"] == nil then
    flags.dryRun = true
  end

  for key in pairs(flags) do
    if not M.FLAGS[key] then
      log.failure(1, "unknown editor option --" .. tostring(key),
        "run `kwik editor --help` for the option list")
    end
  end

  return { noun = noun, verb = verb, target = target, args = request.args, flags = flags }
end

-- respond(editor, line, opts) -> response
--
-- Every exit path answers: a request that cannot be parsed, a command the
-- controller rejects (its own code), and a bug (10) all become one line, so the
-- stream stays in sync whatever happens.
local function respond(editor, line, opts)
  local request = kwik.json_decode(line)
  if not is_object(request) then
    return unparsable()
  end

  if request.cmd == "quit" then
    return { id = request.id, ok = true, cmd = "quit" }
  end

  local ok, result = pcall(function()
    local cmd = command_of(request, opts)
    local result = editor:dispatch(cmd)
    return {
      id = request.id,
      ok = true,
      cmd = result.cmd,
      changed = result.changed,
      target = result.target,
      data = result.data,
      warnings = result.warnings,
    }
  end)
  if ok then
    return result
  end

  local cmd = type(request.cmd) == "string" and request.cmd or nil
  if type(result) == "table" and result.kwikError then
    return {
      id = request.id,
      ok = false,
      cmd = cmd,
      error = { code = result.code, message = result.message, hint = result.hint },
    }
  end
  return {
    id = request.id,
    ok = false,
    cmd = cmd,
    error = { code = 10, message = "internal error: " .. tostring(result) },
  }
end

-- run(opts) -> exit code
--
--   opts.root              -- the project root (absolute)
--   opts.live              -- { url, timeout } for the live rows, or nil
--   opts.timeout           -- the live bound, seconds
--   opts.book / opts.page  -- the session's default target
--   opts.dry_run           -- plan every write
--   opts.continue_on_error -- keep reading after a failure
--   opts.out               -- tee the request+response log to this file
--   opts.read / opts.write -- the stream, for tests (io.read/print by default)
function M.run(opts)
  opts = opts or {}

  local read = opts.read or default_read
  local write = opts.write or default_write
  local editor = Editor.attach{
    project = opts.root,
    live = opts.live,
    timeout = opts.timeout,
  }

  local log_lines = {}
  local first_error, quit = nil, false

  while not quit do
    local line = read()
    if line == nil then
      break
    end
    if line:match("%S") then
      local response = respond(editor, line, opts)
      local text = encode(response)
      write(text)
      log_lines[#log_lines + 1] = line
      log_lines[#log_lines + 1] = text

      if response.ok ~= true then
        local code = (response.error and response.error.code) or 1
        first_error = first_error or code
        if not opts.continue_on_error then
          break
        end
      end
      -- quit is the operator's stop: it answers and the process exits 0, even
      -- mid-stream (docs/EDITOR.md §7).
      if response.cmd == "quit" then
        quit = true
      end
    end
  end

  if opts.out then
    local text = #log_lines > 0 and (table.concat(log_lines, "\n") .. "\n") or ""
    local _, err = kwik.fs.write(opts.out, text)
    if err then
      log.failure(1, "cannot write --out " .. opts.out .. ": " .. tostring(err),
        "pass a writable path")
    end
  end

  if quit then
    return 0
  end
  return first_error or 0
end

return M
