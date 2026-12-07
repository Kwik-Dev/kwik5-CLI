-- lib.toolchain — the external tools kwik shells out to but does not require.
--
-- Four tools sit outside the backend and outside a book build, and none of them
-- is a prerequisite: ffmpeg (`kwik record`, `ogv`), ffprobe (durations in the
-- `kwik asset` report), python3 + its packages (`kwik psd new`, `kwik icon`) and,
-- on macOS only, iconutil (the `.icns` half of `kwik icon`) — SPEC.md §30,
-- media-requirements.md REX.3c.
--
-- This module only *probes* and describes. It asks nothing and installs
-- nothing: `kwik doctor` prints what it finds beside the command it gates, and
-- `kwik setup` asks about whatever is not ok. Two rules live here because both
-- commands must share them:
--
--   * a present-but-wrong tool is not ✓. Stock Homebrew ffmpeg no longer ships
--     libtheora, so `ogv` is unavailable even though `ffmpeg` is on PATH
--     (RVC.3b): the probe runs `ffmpeg -encoders` and reports the reason.
--   * an install is offered only where it needs no privileges (REX.3a). Every
--     plan is therefore `kind = "exec"` (brew, winget, a venv) or
--     `kind = "print"` (apt/dnf/pacman, or no installer at all). Setup never
--     runs a `print` plan — it prints it and stops.

local shell = require("lib.shell")

local M = {}

-- The venv is the only Python kwik ever installs into (REX.3c); the system
-- interpreter is never touched.
M.VENV = ".kwik/venv"

-- import name -> distribution name, in the order the message lists them
M.PY_IMPORTS = {
  { module = "psd_tools", package = "psd-tools" },
  { module = "PIL", package = "pillow" },
  { module = "yaml", package = "pyyaml" },
  { module = "numpy", package = "numpy" },
}

-- The catalog, in the order doctor and setup walk it. `need` completes
-- "<label> is not installed — …", `gates` is the command list doctor prints as a
-- note, `skip` is the promise setup makes for "skip" (the tool stays missing and
-- only the commands named here degrade), and `missing` is what happens then.
M.TOOLS = {
  {
    id = "ffmpeg",
    label = "ffmpeg",
    need = "`kwik record` and `ogv` output need it",
    gates = "kwik record, ogv",
    skip = "skip — record and ogv stay unavailable; everything else works",
    missing = "`kwik record` exits 3 with the frames kept, and `ogv` refuses",
  },
  {
    id = "ffprobe",
    label = "ffprobe",
    need = "the durations in the `kwik asset` HTML report need it",
    gates = "kwik asset (the HTML report's durations)",
    skip = "skip — the asset report omits durations; everything else works",
    missing = "the report omits durations, with a warning",
  },
  {
    id = "python3",
    label = "python3",
    need = "`kwik psd new` and `kwik icon` need it",
    gates = "kwik psd new, kwik icon",
    skip = "skip — psd new and icon stay unavailable; everything else works",
    missing = "both exit 8 with the pip line to run",
  },
  {
    id = "iconutil",
    label = "iconutil",
    platforms = { darwin = true },
    need = "the `.icns` half of `kwik icon` needs it",
    gates = "kwik icon (Icon-osx.icns)",
    skip = "skip — kwik icon keeps its iconset and skips the .icns",
    missing = "the iconset is kept and the .icns is skipped",
  },
}

-- ---------------------------------------------------------------------------
-- platform, paths and the two probes' plumbing
-- ---------------------------------------------------------------------------

local function platform_name(opts)
  if opts and opts.platform then
    return opts.platform
  end
  -- Test hook, in the same spirit as KWIK_TEST_RELEASE_API: the apt and winget
  -- branches must be exercisable (and asserted) on any host.
  local forced = kwik.env("KWIK_TEST_TOOLCHAIN_PLATFORM")
  if forced and forced ~= "" then
    return forced
  end
  return kwik.platform().os
end

M.platform = platform_name

-- venv_dir(platform) -> ~/.kwik/venv, the one place Python packages may land
function M.venv_dir(platform)
  local home
  if platform == "windows" then
    home = kwik.env("USERPROFILE") or kwik.env("HOMEDRIVE")
  end
  home = home or kwik.env("HOME") or "/tmp"
  return (home:gsub("[/\\]+$", "")) .. "/" .. M.VENV
end

-- venv_bin(venv, platform) -> the directory pip and python live in
function M.venv_bin(venv, platform)
  if platform == "windows" then
    return venv .. "/Scripts"
  end
  return venv .. "/bin"
end

-- python(platform) -> interpreter path, source ("venv" | "path") | nil
--
-- The one place the interpreter is chosen (D-R: the venv wins over PATH, `doctor`
-- reports the same choice, and the system interpreter is never touched). `lib.scripts`
-- delegates here; `kwik icon` used to run the literal string `python3`, which is how
-- the one command that needs Pillow could not see the venv `kwik setup` had just
-- installed (kwik5-CLI#35).
function M.python(platform)
  platform = platform or kwik.platform()
  local venv = M.venv_dir(platform)
  local venv_python = M.venv_bin(venv, platform)
    .. (platform == "windows" and "/python.exe" or "/python3")
  if kwik.fs.is_file(venv_python) then
    return venv_python, "venv"
  end
  local found = shell.which_path("python3")
  if found then
    return found, "path"
  end
  return nil
end

-- applies(entry, platform) -> bool: iconutil is macOS-only
function M.applies(entry, platform)
  if not entry.platforms then
    return true
  end
  return entry.platforms[platform] == true
end

-- cmd_of(path) -> the path, quoted only when it would otherwise split
local function cmd_of(path)
  path = tostring(path)
  if path:find("[%s'\"&|$<>]") then
    return shell.quote(path)
  end
  return path
end

local function runner(opts)
  opts = opts or {}
  return opts.run or shell.run, opts.which or shell.which_path
end

-- ---------------------------------------------------------------------------
-- the probes
-- ---------------------------------------------------------------------------

-- version_in(text, name) -> "7.0.2" from the first line naming the tool
--
-- ffmpeg and ffprobe print `<name> version 7.0.2`; python prints `Python 3.12.4`
-- (on stdout since 3.4, on stderr before that).
local function version_in(text, name)
  if not text then
    return nil
  end
  local s = tostring(text)
  return s:match(name .. " version%s+([%w%.%_%-]+)") or s:match(name .. "%s+(%d[%w%.%_%-]*)")
end

local function probe_ffmpeg(run, which)
  local path = which("ffmpeg")
  if not path then
    return { status = "missing", reason = "missing" }
  end
  local code, out = run("ffmpeg -version")
  local version = version_in(out, "ffmpeg")
  if code ~= 0 then
    return { status = "wrong", reason = "no-run", path = path, version = version }
  end
  -- RVC.3b: the encoder is what decides `ogv`, not the binary. Stock Homebrew
  -- ffmpeg prints no theora line at all.
  local ecode, eout = run("ffmpeg -encoders")
  if ecode ~= 0 then
    return { status = "wrong", reason = "no-run", path = path, version = version }
  end
  if not tostring(eout or ""):lower():find("theora", 1, true) then
    return { status = "wrong", reason = "no-theora", path = path, version = version }
  end
  return { status = "ok", path = path, version = version, theora = true }
end

local function probe_ffprobe(run, which)
  local path = which("ffprobe")
  if not path then
    return { status = "missing", reason = "missing" }
  end
  local code, out = run("ffprobe -version")
  if code ~= 0 then
    return { status = "wrong", reason = "no-run", path = path }
  end
  return { status = "ok", path = path, version = version_in(out, "ffprobe") }
end

-- probe_python -> the interpreter used, where it came from, and its packages.
-- The venv wins over PATH (REX.3c), and `source` says which one was used so
-- doctor can name it.
local function probe_python(run, which, venv, platform)
  local source, interp
  local venv_python = M.venv_bin(venv, platform) .. (platform == "windows" and "/python.exe" or "/python3")
  if kwik.fs.is_file(venv_python) then
    interp, source = venv_python, "venv"
  else
    local on_path = which("python3") or which("python")
    if on_path then
      interp, source = on_path, "path"
    end
  end
  if not interp then
    return { status = "missing", reason = "missing", venv = venv }
  end

  local code, out, err = run(cmd_of(interp) .. " --version")
  local version = version_in(out, "Python") or version_in(err, "Python")
  if code ~= 0 then
    return { status = "wrong", reason = "no-run", path = interp, source = source, venv = venv }
  end

  local missing = {}
  for _, pkg in ipairs(M.PY_IMPORTS) do
    local icode = run(cmd_of(interp) .. " -c \"import " .. pkg.module .. "\"")
    if icode ~= 0 then
      missing[#missing + 1] = pkg.package
    end
  end

  local result = {
    status = #missing == 0 and "ok" or "wrong",
    path = interp,
    source = source,
    version = version,
    venv = venv,
    missing_packages = missing,
  }
  -- `x and nil or y` would always yield y, so the reason is set, not defaulted
  if #missing > 0 then
    result.reason = "no-packages"
  end
  return result
end

local function probe_iconutil(which)
  local path = which("iconutil")
  if not path then
    return { status = "missing", reason = "missing" }
  end
  return { status = "ok", path = path }
end

-- probe(opts) -> { entries… }
--
-- opts.platform / opts.run / opts.which / opts.venv exist so the probes can be
-- driven deterministically from `go test` and the lunatest specs; the commands
-- pass nothing.
function M.probe(opts)
  opts = opts or {}
  local platform = platform_name(opts)
  local run, which = runner(opts)
  local venv = opts.venv or M.venv_dir(platform)

  local out = {}
  for _, entry in ipairs(M.TOOLS) do
    if M.applies(entry, platform) then
      local result
      if entry.id == "ffmpeg" then
        result = probe_ffmpeg(run, which)
      elseif entry.id == "ffprobe" then
        result = probe_ffprobe(run, which)
      elseif entry.id == "python3" then
        result = probe_python(run, which, venv, platform)
      elseif entry.id == "iconutil" then
        result = probe_iconutil(which)
      else
        result = { status = "missing", reason = "missing" }
      end
      result.id = entry.id
      result.label = entry.label
      result.need = entry.need
      result.gates = entry.gates
      result.skip = entry.skip
      result.missing = entry.missing
      result.platform = platform
      out[#out + 1] = result
    end
  end
  return out
end

-- ---------------------------------------------------------------------------
-- the install plans (what may be run, and what may only be printed)
-- ---------------------------------------------------------------------------

local LINUX_PACKAGE_MANAGERS = {
  { binary = "apt-get", command = "sudo apt install ffmpeg" },
  { binary = "dnf", command = "sudo dnf install ffmpeg" },
  { binary = "pacman", command = "sudo pacman -S ffmpeg" },
}

local function ffmpeg_install(platform, which)
  if platform == "darwin" then
    local command = "brew install ffmpeg-full"
    if which("brew") then
      return { kind = "exec", reason = "brew", command = command, steps = { command }, note = "(no sudo)" }
    end
    return { kind = "print", reason = "manual", command = command, steps = {} }
  end

  if platform == "windows" then
    -- Gyan's build is the one that ships libtheora, so it also covers `ogv`.
    local command = "winget install Gyan.FFmpeg"
    if which("winget") then
      return { kind = "exec", reason = "winget", command = command, steps = { command }, note = "(no admin prompt)" }
    end
    return { kind = "print", reason = "manual", command = command, steps = {} }
  end

  for _, manager in ipairs(LINUX_PACKAGE_MANAGERS) do
    if which(manager.binary) then
      return { kind = "print", reason = "root", command = manager.command, steps = {} }
    end
  end
  return {
    kind = "print",
    reason = "manual",
    command = "sudo apt install ffmpeg",
    note = "(Debian/Ubuntu syntax; adapt it to your package manager)",
    steps = {},
  }
end

local function python_install(platform, which, opts)
  local python = opts.python
  local venv = opts.venv or M.venv_dir(platform)
  local display = "~/" .. M.VENV
  local bin_display = M.venv_bin(display, platform)
  local pip_display = bin_display .. "/pip"
  local packages = {}
  for _, pkg in ipairs(M.PY_IMPORTS) do
    packages[#packages + 1] = pkg.package
  end
  local joined = table.concat(packages, " ")

  if not python then
    -- Without an interpreter there is no venv to make, so nothing here is
    -- executable: print the per-platform way to get one.
    if platform == "darwin" then
      return { kind = "print", reason = "manual", command = "xcode-select --install", steps = {},
        note = "(Apple's Command Line Tools, which provide python3)" }
    end
    if platform == "windows" then
      local command = "winget install Python.Python.3.12"
      if which("winget") then
        return { kind = "exec", reason = "winget", command = command, steps = { command },
          note = "(no admin prompt)" }
      end
      return { kind = "print", reason = "manual", command = command, steps = {} }
    end
    return { kind = "print", reason = "root", command = "sudo apt install python3 python3-venv", steps = {} }
  end

  -- The displayed command must be the one a human can paste, so it names `python3`
  -- (PATH) or the venv's own interpreter — never a machine-specific absolute path
  -- that only this host happens to have. `steps` below uses the resolved path.
  local shown = "python3"
  local venv_prefix = M.venv_bin(venv, platform)
  if python:sub(1, #venv_prefix) == venv_prefix then
    shown = bin_display .. (platform == "windows" and "/python.exe" or "/python3")
  end

  local bin = M.venv_bin(venv, platform)
  return {
    kind = "exec",
    reason = "venv",
    command = string.format("%s -m venv %s && %s install %s", shown, display, pip_display, joined),
    note = "(no sudo; the system interpreter is never touched)",
    steps = {
      cmd_of(python) .. " -m venv " .. cmd_of(venv),
      cmd_of(bin .. "/pip") .. " install --upgrade pip",
      cmd_of(bin .. "/pip") .. " install " .. joined,
    },
  }
end

-- install(id, platform, opts) -> the plan
--
--   kind = "exec"   setup may run the steps (no privileges needed)
--   kind = "print"  setup prints the block and does not run it (REX.3a)
--
-- `command` is the single line the menu and the printed block show, `steps` are
-- what an "install now" actually runs, and `note` is the parenthetical.
function M.install(id, platform, opts)
  opts = opts or {}
  platform = platform or platform_name(opts)
  local which = opts.which or shell.which_path

  if id == "ffmpeg" or id == "ffprobe" then
    -- ffprobe ships with ffmpeg, so the same install covers both.
    return ffmpeg_install(platform, which)
  end
  if id == "python3" then
    opts.venv = opts.venv or M.venv_dir(platform)
    return python_install(platform, which, opts)
  end
  if id == "iconutil" then
    -- Apple's CLI-tools installer is a GUI download; kwik never starts it.
    return { kind = "print", reason = "manual", command = "xcode-select --install", steps = {},
      note = "(opens Apple's Command Line Tools installer)" }
  end
  return { kind = "print", reason = "manual", command = nil, steps = {} }
end

-- ---------------------------------------------------------------------------
-- the text
-- ---------------------------------------------------------------------------

-- headline(entry) -> the one line that says what is wrong, in the tool's terms
function M.headline(entry)
  if entry.status == "ok" then
    return nil
  end
  if entry.reason == "no-theora" then
    return "ffmpeg is installed but has no theora encoder, so `ogv` output is unavailable"
  end
  if entry.reason == "no-packages" then
    return "python3 is installed but cannot import "
      .. table.concat(entry.missing_packages or {}, ", ")
  end
  if entry.reason == "no-run" then
    return entry.label .. " is on PATH but did not run"
  end
  return entry.label .. " is not installed — " .. entry.need
end

-- block(entry, plan) -> the exact text `--print-install` prints and the root
-- case stops at (REX.3a/REX.3c: the block is printed, tested, and never adapted)
function M.block(entry, plan)
  plan = plan or M.install(entry.id, entry.platform, { python = entry.path, venv = entry.venv })
  local lines = {}

  if entry.reason == "no-theora" then
    lines[#lines + 1] = "ffmpeg is installed but has no theora encoder, so `ogv` output is unavailable."
  elseif entry.reason == "no-packages" then
    lines[#lines + 1] = "python3 is installed but cannot import "
      .. table.concat(entry.missing_packages or {}, ", ") .. "."
  elseif plan.reason == "root" then
    -- the contract's wording, verbatim
    lines[#lines + 1] = entry.label .. " is not installed, and installing it here needs root."
  else
    lines[#lines + 1] = entry.label .. " is not installed — " .. entry.need .. "."
  end

  lines[#lines + 1] = "Run this, then `kwik doctor` will see it:"
  lines[#lines + 1] = ""
  lines[#lines + 1] = "    " .. tostring(plan.command)
  if plan.kind == "print" and plan.note then
    lines[#lines + 1] = ""
    lines[#lines + 1] = "    " .. plan.note
  end
  return table.concat(lines, "\n")
end

-- menu(entry, plan) -> the lines of the question, exactly as the site documents it
--
-- "install it now" is absent when the plan is print-only: there is no menu entry
-- that runs a root-needing command, and there never will be (REX.3a).
function M.menu(entry, plan)
  plan = plan or M.install(entry.id, entry.platform, { python = entry.path, venv = entry.venv })
  local lines = {}
  lines[#lines + 1] = "  " .. M.headline(entry) .. "."
  lines[#lines + 1] = ""

  local default = plan.kind == "exec" and 1 or 2
  local choice = 0
  if plan.kind == "exec" then
    choice = choice + 1
    lines[#lines + 1] = string.format("%s%d  install it now    %s   %s",
      choice == default and "  ▸ " or "    ", choice, tostring(plan.command), plan.note or "")
    -- trailing whitespace is not worth keeping
    lines[#lines] = lines[#lines]:gsub("%s+$", "")
  end
  choice = choice + 1
  lines[#lines + 1] = string.format("%s%d  print the command, I'll run it",
    choice == default and "  ▸ " or "    ", choice)
  choice = choice + 1
  lines[#lines + 1] = string.format("%s%d  %s",
    choice == default and "  ▸ " or "    ", choice, entry.skip)

  return table.concat(lines, "\n"), default
end

-- ---------------------------------------------------------------------------
-- results, for doctor's --json
-- ---------------------------------------------------------------------------

-- report(entries) -> the deterministic document doctor carries alongside `checks`
function M.report(entries)
  local out = {}
  for _, entry in ipairs(entries) do
    out[#out + 1] = {
      id = entry.id,
      status = entry.status,
      reason = entry.reason,
      path = entry.path,
      version = entry.version,
      source = entry.source,
      theora = entry.theora,
      missing_packages = entry.missing_packages,
      gates = entry.gates,
    }
  end
  return out
end

return M
