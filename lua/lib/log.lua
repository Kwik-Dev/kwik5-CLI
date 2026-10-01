-- lib.log — output helpers and the structured-failure convention.
--
-- A command signals failure by calling log.failure(code, message, hint), which
-- raises a table that cli.lua turns into a stderr message plus an exit code
-- (SPEC.md §13). Anything else that escapes a command is reported as exit 10,
-- meaning "bug in the CLI".

local M = {}

local stdout = io.stdout
local stderr = io.stderr
local quiet = false

-- set_quiet(on) suppresses step/ok/warn/fail/note output. `kwik test` turns it on
-- so a spec's CLI calls do not drown out the test runner; real failures still
-- reach stderr through cli.lua. A command that emits machine-readable output
-- with --json turns it on too (cli.lua resets it after every dispatch).
function M.set_quiet(on)
  quiet = on and true or false
end

-- is_quiet() -> bool. A caller can save it and restore it around a command,
-- so a command that muted its own progress cannot leak that state (cli.lua).
function M.is_quiet()
  return quiet
end

local function emit(stream, marker, fmt, ...)
  if quiet then
    return
  end
  local msg
  if select("#", ...) > 0 then
    msg = string.format(fmt, ...)
  else
    msg = tostring(fmt)
  end
  stream:write(marker .. " " .. msg .. "\n")
end

function M.step(fmt, ...) emit(stdout, "==>", fmt, ...) end
function M.ok(fmt, ...) emit(stdout, " ok", fmt, ...) end
function M.warn(fmt, ...) emit(stdout, "warn", fmt, ...) end
function M.fail(fmt, ...) emit(stdout, "fail", fmt, ...) end
function M.note(fmt, ...) emit(stdout, "   ", fmt, ...) end

-- failure(code, message, hint) — raise a diagnosed, user-facing failure.
function M.failure(code, message, hint)
  error({ kwikError = true, code = code, message = message, hint = hint })
end

return M
