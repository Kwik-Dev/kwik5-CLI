-- lib.shell — running external commands.
--
-- The CLI shells out to git and curl (SPEC.md D-E). Quoting is platform-aware
-- because a Windows build must still work when it runs `cmd /c`.

local log = require("lib.log")

local M = {}

local is_windows = kwik.platform().os == "windows"

-- quote makes a value safe to embed in a command string.
function M.quote(s)
  s = tostring(s)
  if is_windows then
    return '"' .. s:gsub('"', '""') .. '"'
  end
  return "'" .. s:gsub("'", "'\\''") .. "'"
end

-- run(cmd, opts) -> code, stdout, stderr. Never raises for a non-zero exit.
function M.run(cmd, opts)
  local r, err = kwik.exec(cmd, opts)
  if not r then
    return 127, "", tostring(err)
  end
  return r.code, r.stdout, r.stderr
end

-- stream(cmd, opts) -> code, with the child's output inherited by the terminal.
function M.stream(cmd, opts)
  local code, err = kwik.exec_stream(cmd, opts)
  if not code then
    log.failure(10, "cannot run " .. cmd .. ": " .. tostring(err))
  end
  return code
end

-- available(name) -> bool, by asking the shell to run it.
function M.available(name)
  local code = M.run(name .. " --version")
  return code == 0
end

-- which(name) -> bool, by asking the shell where the program is.
--
-- `available` above probes with `<name> --version`, which is wrong for tools that
-- only accept `-version` (ffmpeg, ffprobe): they exit non-zero and the probe
-- reports a false negative. Use `which` for anything that is not a git-style CLI.
function M.which(name)
  return M.run("command -v " .. name .. " >/dev/null 2>&1") == 0
end

-- spawn(cmd, opts) starts a detached process (used to launch the Simulator,
-- which is a GUI app that would otherwise block the CLI).
function M.spawn(cmd, opts)
  local pid, err = kwik.spawn(cmd, opts)
  if not pid then
    return nil, tostring(err)
  end
  return pid
end

-- which_path(name) -> the path the shell resolves, or nil.
--
-- The shell's own answer, kept rather than reduced to a boolean: `kwik doctor`
-- has to say *which* interpreter it used, and the toolchain install plans have to
-- quote the binary they run.
function M.which_path(name)
  local code, out
  if is_windows then
    code, out = M.run("where " .. name)
  else
    code, out = M.run("command -v " .. name)
  end
  if code ~= 0 then
    return nil
  end
  local first = tostring(out or ""):match("^%s*([^\r\n]+)")
  if not first or first == "" then
    return nil
  end
  return (first:gsub("%s+$", ""))
end

return M
