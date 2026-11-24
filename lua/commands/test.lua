-- commands/test — run lunatest specs, headlessly.
--
-- The specs are ordinary Lua files that use lunatest — the same library the
-- Solar2D projects bundle (`Solar2D/lua_modules/lunatest.lua`) — and drive the
-- CLI from the inside: `require("cli").main(argv)` runs the real dispatch and
-- exit-code contract, and `kwik.fs` inspects the result.
--
-- Specs live in two places, scanned by default in this order: `test/specs/`
-- (the public recipes) and `test/internal/` (the internal tests). Positional
-- files or directories, or `--dir`, override the default.
--
-- lunatest was written for Solar2D, so two small things are shimmed:
--   * `getEnv(3)` (Corona) is answered with the global environment, which is
--     what makes top-level `test_*` functions in a spec discoverable;
--   * nothing else: gopher-lua's file objects already have `flush` and
--     `setvbuf`, so lunatest's progress dots work as they are.

local args = require("lib.args")
local log = require("lib.log")

local M = {}

local DEFAULT_DIRS = { "test/specs", "test/internal" }
local DEFAULT_LUNATEST = "test/lunatest.lua"
local DEFAULT_RECORD_FPS = 15
local DEFAULT_RECORD_HOLD = 2

local function find_lunatest(root, override)
  local candidates = {}
  local add = function(p)
    if p and p ~= "" then
      candidates[#candidates + 1] = p
    end
  end

  add(override)
  add(kwik.env("KWIK_LUNATEST"))
  add(root .. "/Solar2D/lua_modules/lunatest.lua")
  add(DEFAULT_LUNATEST)

  for _, c in ipairs(candidates) do
    if kwik.fs.is_file(c) then
      return c
    end
  end
  return nil, candidates
end

-- collect_specs walks a directory, picking up `*_spec.lua` at any depth, so a
-- group can live in its own subdirectory next to its support module.
local function collect_specs(dir, files)
  local entries = kwik.fs.list(dir)
  if not entries then
    return
  end
  for _, e in ipairs(entries) do
    local path = dir .. "/" .. e
    if kwik.fs.is_dir(path) then
      collect_specs(path, files)
    elseif e:match("_spec%.lua$") then
      files[#files + 1] = path
    end
  end
end

local function spec_files(positional, dirs)
  local files = {}
  for _, p in ipairs(positional) do
    if kwik.fs.is_dir(p) then
      collect_specs(p, files)
      table.sort(files)
    else
      files[#files + 1] = p
    end
  end
  if #files > 0 then
    return files
  end

  for _, dir in ipairs(dirs) do
    if kwik.fs.is_dir(dir) then
      collect_specs(dir, files)
    end
  end
  table.sort(files)
  return files
end

-- add_spec_dir puts a spec's directory on package.path, so a spec can
-- `require` the support module that sits next to it. The `test/specs` root is
-- added too, so the public recipes can share `support/reference_support.lua`.
local function add_spec_dir(path)
  local dir = path:match("^(.*)/[^/]*$")
  if not dir then
    return
  end
  local entries = { dir .. "/?.lua" }
  local specs_root = dir:match("^(.-)test/specs/")
  if specs_root then
    entries[#entries + 1] = specs_root .. "test/specs/?.lua"
  end
  for _, entry in ipairs(entries) do
    if not package.path:find(entry, 1, true) then
      package.path = entry .. ";" .. package.path
    end
  end
end

local saved_streams = nil

local function install_shims(quiet)
  -- lunatest wants a line-buffered stdout; gopher-lua's setvbuf only accepts
  -- "no"/"full". `io.stdout` is userdata, so replace the whole entry with a
  -- proxy — `io.write` and `print` use their own handles and are unaffected.
  local real = io.stdout
  saved_streams = { out = io.stdout, err = io.stderr }
  io.stdout = {
    write = function(_, ...)
      return io.write(...)
    end,
    flush = function()
      return real:flush()
    end,
    setvbuf = function()
      return true
    end,
    close = function()
      return real:close()
    end,
  }

  -- A spec drives the CLI many times, and some cases assert a non-zero exit on
  -- purpose; cli.lua writes those messages straight to io.stderr. Swallow them
  -- so the runner's output stays readable — the exit codes are the assertion.
  if quiet then
    io.stderr = {
      write = function()
        return 0
      end,
      flush = function()
        return true
      end,
    }
  end
end

-- restore_streams puts stdout/stderr and log output back, so a diagnostic that
-- must reach the user is not swallowed by the test shims.
local function restore_streams()
  if saved_streams then
    io.stdout = saved_streams.out
    io.stderr = saved_streams.err
    saved_streams = nil
  end
  log.set_quiet(false)
end

-- module_name(path) -> a require-able name for a spec file.
--
-- lunatest discovers tests through `lunatest.suite(modname)`, which `require`s
-- the module (this is how the Solar2D projects use it). A spec therefore returns
-- a table of `test_*` functions, and the runner registers it under this name.
local function module_name(spec)
  return "kwik_spec_" .. spec:gsub("[^%w]", "_")
end

local function count(t)
  local n = 0
  for _ in pairs(t or {}) do
    n = n + 1
  end
  return n
end

-- configure_recording(ctx) -> { fps, hold } | nil, raises on a bad value
--
-- `kwik test --record` turns the e2e Simulator run into a recording run
-- (SPEC.md §25.11). The values travel through the environment because
-- `test/e2e/e2e_support.lua` is a spec module loaded in this same VM and has no
-- access to `ctx`; it reads `KWIK_E2E_RECORD` / `_FPS` / `_HOLD`.
local function configure_recording(ctx)
  if not args.bool(ctx, "record") then
    return nil
  end

  local function positive(name, value, default)
    if value == nil then
      return default
    end
    local n = tonumber(value)
    if not n or n <= 0 then
      log.failure(1, "--" .. name .. " needs a positive number, got " .. tostring(value))
    end
    return n
  end

  local fps = positive("record-fps", args.value(ctx, "record-fps"), DEFAULT_RECORD_FPS)
  local hold = positive("record-hold", args.value(ctx, "record-hold"), DEFAULT_RECORD_HOLD)
  pcall(os.setenv, "KWIK_E2E_RECORD", "1")
  pcall(os.setenv, "KWIK_E2E_RECORD_FPS", tostring(fps))
  pcall(os.setenv, "KWIK_E2E_RECORD_HOLD", tostring(hold))
  return { fps = fps, hold = hold }
end

function M.run(ctx)
  local root = args.value(ctx, "project", ".")
  local recording = configure_recording(ctx)
  if recording then
    log.step("recording each e2e page: --record-fps %d --record-hold %s",
      recording.fps, tostring(recording.hold))
  end
  local dirs = args.list(ctx, "dir")
  if #dirs == 0 then
    dirs = DEFAULT_DIRS
  end
  local specs = spec_files(ctx.positional, dirs)
  if #specs == 0 then
    log.failure(1, "no spec files found",
      "usage: kwik test [<spec.lua>…] [--dir test/specs] [--dir test/internal] "
        .. "[--record [--record-fps <n>] [--record-hold <s>]]")
  end

  local lunatest_path, tried = find_lunatest(root, args.value(ctx, "lunatest"))
  if not lunatest_path then
    log.failure(
      1,
      "cannot find lunatest.lua",
      "tried: " .. table.concat(tried, ", ") .. "; pass --lunatest <path>"
    )
  end

  local quiet = not args.bool(ctx, "verbose")
  install_shims(quiet)

  -- A spec drives the CLI many times; its progress output would drown out the
  -- runner. Failures still surface (cli.lua writes them to stderr directly).
  log.set_quiet(quiet)

  local loader, load_err = loadfile(lunatest_path)
  if not loader then
    restore_streams()
    log.failure(10, "cannot load " .. lunatest_path .. ": " .. tostring(load_err))
  end
  loader()
  if type(lunatest) ~= "table" then
    restore_streams()
    log.failure(10, lunatest_path .. " did not define the global `lunatest`")
  end
  -- gopher-lua's `module()` omits the `__index = _G` metatable Lua 5.1 gives a
  -- module, so lunatest's global lookups (getEnv, unpack, ...) would miss. Put
  -- standard module semantics back.
  setmetatable(lunatest, { __index = _G })
  lunatest.reset_suites()

  local loaded = {}
  for _, spec in ipairs(specs) do
    add_spec_dir(spec)
    local chunk, err = loadfile(spec)
    if not chunk then
      restore_streams()
      log.failure(10, "cannot load " .. spec .. ": " .. tostring(err))
    end
    local ok, mod = pcall(chunk)
    if not ok then
      restore_streams()
      log.failure(10, "error loading " .. spec .. ": " .. tostring(mod))
    end
    if type(mod) ~= "table" then
      restore_streams()
      log.failure(10, spec .. " must return a table of test_* functions")
    end

    local name = module_name(spec)
    package.loaded[name] = mod
    lunatest.suite(name, {})
    loaded[#loaded + 1] = spec
  end

  -- A spec captures a command's output by swapping the global `print` (and
  -- io.write/io.read) and putting it back afterwards. That swap is the weakest
  -- point in the suite: gopher-lua mis-assigns a multi-target assignment that
  -- mixes a global with a table field, so `print, io.write = a, b` can leave one
  -- of them holding the wrong value — and from then on every spec that calls
  -- print() fails for no reason of its own (36 recipe specs once did). Repair
  -- the three globals after every test and name the spec that leaked, so the
  -- damage stops there and is attributed. Captured before any spec runs.
  local pristine = { print = print, write = io.write, read = io.read }
  local leaked = {}

  local function repair_globals(name)
    local bad = {}
    if type(print) ~= "function" then bad[#bad + 1] = "print (" .. type(print) .. ")" end
    if type(io.write) ~= "function" then bad[#bad + 1] = "io.write (" .. type(io.write) .. ")" end
    if type(io.read) ~= "function" then bad[#bad + 1] = "io.read (" .. type(io.read) .. ")" end
    if #bad == 0 then
      return
    end
    leaked[#leaked + 1] = tostring(name) .. " left " .. table.concat(bad, ", ")
    print = pristine.print
    io.write = pristine.write
    io.read = pristine.read
  end

  -- the hook result is copied into `outcome` field by field: reassigning a
  -- captured local from inside the callback does not stick under gopher-lua
  local outcome = { leaked = leaked }
  lunatest.run({
    post_test = function(name, res)
      repair_globals(name)
      if lunatest.default_hooks and lunatest.default_hooks.post_test then
        lunatest.default_hooks.post_test(name, res)
      end
    end,
    done = function(r)
      outcome.pass, outcome.fail, outcome.err, outcome.skip =
        r.pass, r.fail, r.err, r.skip
      -- lunatest's own totals and per-failure detail (default_hooks.done).
      if lunatest.default_hooks and lunatest.default_hooks.done then
        lunatest.default_hooks.done(r)
      end
    end,
  })

  if outcome.pass == nil and outcome.fail == nil then
    restore_streams()
    log.failure(10, "lunatest produced no results", "does the spec define any test_* functions?")
  end

  local passed = count(outcome.pass)
  local failed = count(outcome.fail)
  local errored = count(outcome.err)
  local skipped = count(outcome.skip)

  restore_streams()

  -- a support module can ask to be cleaned up (a temporary project it built)
  if _G.KWIK_TEST_CLEANUP then
    pcall(_G.KWIK_TEST_CLEANUP)
    _G.KWIK_TEST_CLEANUP = nil
  end

  local leaks = #outcome.leaked

  if args.bool(ctx, "json") then
    print(kwik.json_encode({
      specs = loaded,
      lunatest = lunatest_path,
      passed = passed,
      failed = failed,
      errors = errored,
      skipped = skipped,
      leaked_globals = outcome.leaked,
    }))
  else
    -- A spec that swaps `print`/io.write/io.read must put them back; say so when
    -- one does not, because the repair above would otherwise hide a real bug.
    for _, leak in ipairs(outcome.leaked) do
      log.warn("%s", leak)
      log.note("a capture helper must restore print, io.write and io.read one statement each")
    end
    log.step("%d passed, %d failed, %d error(s), %d skipped%s", passed, failed, errored, skipped,
      leaks > 0 and string.format(", %d spec(s) leaked a global", leaks) or "")
  end

  if failed > 0 or errored > 0 then
    return 1
  end
  return 0
end

return M
