--- psd_support.lua
-- INTERNAL: the fixture for the `kwik psd` specs (SPEC.md §27.4).
--
-- Every config is written inline into a throwaway tree, so the suite needs no
-- sample books and — except for one guarded end-to-end test — no Python.
-- `kwik psd check` is fully native: the reader, the schema, the canvas rule
-- (from build.settings or --size) and the bounds report are all exercised here.
--
-- The `new` coverage is `--dry-run` and the usage paths (which write nothing and
-- never reach an interpreter), plus a single test that runs the bundled script
-- for real when `python3` and its PSD packages are installed.

local cli = require("cli")

local M = {}

M.root = nil
-- `landscape` has no build.settings, so the canvas is the default 1920x1280.
M.landscape = nil
-- `portrait` ships a build.settings that selects portrait (1280x1920).
M.portrait = nil

local IN_BOUNDS = [[
- name: background
  x: 0
  y: 0
  width: 1920
  height: 1280
  color: "#1a1a33"

- name: star
  x: 800
  y: 500
  width: 100
  height: 100
  color: "#ffff00"
  text: "star"
  font_size: 16
  text_color: "#000000"
]]

-- `wide` overruns both the landscape canvas edges, and carries the keys the
-- reference YAML includes but the bundled script does not read.
local OUT_OF_BOUNDS = [[
- name: background
  x: 0
  y: 0
  width: 1920
  height: 1280
  z_index: 0
  visible: true
  opacity: 100

- name: wide
  x: 1800
  y: 1200
  width: 400
  height: 300
]]

-- The script also accepts the sequence under a `layers:` key.
local WRAPPED = [[
layers:
  - name: tile
    x: 0
    y: 0
    width: 64
    height: 64
]]

local PORTRAIT_BG = [[
- name: portrait_bg
  x: 0
  y: 0
  width: 1280
  height: 1920
]]

-- A nested mapping: the reader refuses rather than half-parses.
local MALFORMED = [[
- name: a
  x: 0
  meta:
    nested: 1
  width: 10
  height: 10
]]

-- No `width`: a required geometry key.
local BAD_SCHEMA = [[
- name: a
  x: 0
  y: 0
  height: 10
]]

-- `x`/`y` are the layer's **centre** in PSD pixels (the placement convention in
-- book_config.py), and the 752-line writer validates the safe area: a 64x64 layer
-- centred on (0, 0) is half outside the canvas and the script refuses it with
-- exit 1. The fixture therefore sits at the canvas centre — `check` (the native
-- reader) still reads these as top-left, which is the divergence issue #15 §3
-- tracks, so nothing here may depend on the two agreeing.
local TINY = [[
- name: tiny
  x: 960
  y: 640
  width: 64
  height: 64
  color: "#3366cc"
]]

-- The template's own build.settings shape: `orientation = {` on one line, the
-- real line after the commented-out alternative (layer.orientation ignores the
-- commented one).
local BUILD_SETTINGS = [[
settings =
{
    orientation = {
    -- default = "landscapeRight",
    default = "portrait",
      supported = { "portrait", "portraitUpsideDown" },
    },
}
]]

local function write(path, text)
  kwik.fs.write(path, text)
end

function M.prepare()
  local tmp = kwik.env("TMPDIR") or "/tmp"
  M.root = tmp .. "/kwik-lunatest-psd"
  M.landscape = M.root .. "/landscape"
  M.portrait = M.root .. "/portrait"
  kwik.fs.rm_rf(M.root)

  write(M.landscape .. "/in_bounds.yaml", IN_BOUNDS)
  write(M.landscape .. "/out_of_bounds.yaml", OUT_OF_BOUNDS)
  write(M.landscape .. "/wrapped.yaml", WRAPPED)
  write(M.landscape .. "/malformed.yaml", MALFORMED)
  write(M.landscape .. "/bad_schema.yaml", BAD_SCHEMA)
  write(M.landscape .. "/tiny.yaml", TINY)

  write(M.portrait .. "/Solar2D/build.settings", BUILD_SETTINGS)
  write(M.portrait .. "/scene.yaml", PORTRAIT_BG)

  _G.KWIK_TEST_CLEANUP = M.cleanup
end

function M.cleanup()
  if kwik.env("KWIK_E2E_KEEP") ~= "1" and M.root then
    kwik.fs.rm_rf(M.root)
  end
  M.root = nil
end

function M.suite(suite)
  suite.suite_setup = M.prepare
end

-- capture(argv) -> joined stdout, exit code. The JSON document goes through
-- `print`, which is a global lookup, so it can be swapped for a test.
function M.capture(argv)
  local out, real_print = {}, print
  print = function(line) out[#out + 1] = tostring(line) end
  local ok, code = pcall(cli.main, argv)
  print = real_print
  if not ok then
    error(code, 0)
  end
  return table.concat(out, "\n"), code
end

-- check(name, opts) -> exit code, decoded --json document
--
-- `opts.extra` are appended flags, `opts.project` overrides the project root
-- (default: the landscape fixture, which has no build.settings).
function M.check(name, opts)
  opts = opts or {}
  local argv = {
    "psd", "check", (opts.dir or M.landscape) .. "/" .. name,
    "--json", "--project", opts.project or opts.dir or M.landscape,
  }
  for _, a in ipairs(opts.extra or {}) do
    argv[#argv + 1] = a
  end
  local out, code = M.capture(argv)
  return code, kwik.json_decode(out)
end

-- python_ready() -> true when `python3` can import the PSD toolchain.
function M.python_ready()
  local r = kwik.exec('python3 -c "import psd_tools, PIL, yaml, numpy"')
  return r ~= nil and r.code == 0
end

return M
