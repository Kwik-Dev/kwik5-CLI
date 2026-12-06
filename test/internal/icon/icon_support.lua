--- icon_support.lua
-- INTERNAL: fixtures for the `kwik icon` specs (SPEC.md §29).
--
-- Everything here is offline and Python-free except `python_ready()`: a source
-- image is a solid PNG written by `kwik.image.write`, a manifest is what
-- `kwik icon new --dry-run --json` prints, and a generated tree is those files
-- written by the same primitive. The one real generation test is guarded on
-- Pillow/psd-tools, so the default `./kwik test` needs no interpreter.

local cli = require("cli")

local M = {}

M.root = nil
M.project = nil
M.source = nil

local function write(path, text)
  kwik.fs.write(path, text)
end

-- png(path, w, h, color) — a solid PNG at an exact size.
function M.png(path, w, h, color)
  kwik.image.write(path, { width = w, height = h, color = color or "#3366cc" })
end

-- transparent(path, w, h) — an RGBA png that carries an alpha channel.
function M.transparent(path, w, h)
  kwik.image.write(path, { width = w, height = h, color = { r = 1, g = 1, b = 1, a = 0.5 } })
end

function M.prepare()
  local tmp = kwik.env("TMPDIR") or "/tmp"
  M.root = tmp .. "/kwik-lunatest-icon"
  M.project = M.root .. "/project"
  M.source = M.root .. "/art.png"
  kwik.fs.rm_rf(M.root)

  -- a minimal kwik project (the manifest is all `project.require_project` reads)
  write(M.project .. "/.kwik/project.json",
    kwik.json_encode({ manifestVersion = 1, project = "icons" }))

  M.png(M.source, 1024, 1024, "#3366cc")
  _G.KWIK_TEST_CLEANUP = M.cleanup
end

function M.cleanup()
  if kwik.env("KWIK_E2E_KEEP") ~= "1" and M.root then
    kwik.fs.rm_rf(M.root)
  end
  M.root, M.project, M.source = nil, nil, nil
end

function M.suite(suite)
  suite.suite_setup = M.prepare
end

-- capture(argv) -> stdout, exit code; a `log.failure` raise is normalised to
-- its code so a spec can assert the taxonomy without catching tables.
function M.capture(argv)
  local out, real_print = {}, print
  print = function(line) out[#out + 1] = tostring(line) end
  local ok, code = pcall(cli.main, argv)
  print = real_print
  if not ok then
    if type(code) == "table" and code.kwikError then
      return table.concat(out, "\n"), code.code
    end
    error(code, 0)
  end
  return table.concat(out, "\n"), code
end

-- plan(source, opts) -> exit code, decoded manifest
--
-- Always a `--dry-run`, so it never needs Python and never writes the tree.
function M.plan(source, opts)
  opts = opts or {}
  local argv = {
    "icon", "new", source or M.source,
    "--out", opts.out or (M.root .. "/set"),
    "--dry-run", "--json",
  }
  for _, a in ipairs(opts.extra or {}) do
    argv[#argv + 1] = a
  end
  local out, code = M.capture(argv)
  local doc
  pcall(function() doc = kwik.json_decode(out) end)
  return code, doc, out
end

-- tree(dir, doc) — write the manifest and every PNG the doc plans.
--
-- Files whose role is not an image are skipped, so a spec controls exactly what
-- `check` sees.
function M.tree(dir, doc)
  kwik.fs.write(dir .. "/icons.json", kwik.json_encode(doc))
  for _, o in ipairs(doc.outputs) do
    if o.role == "icon" or o.role == "foreground" or o.role == "splash"
      or o.role == "background" or o.role == "feature" then
      if o.alpha == false then
        M.png(dir .. "/" .. o.path, o.width, o.height, o.flatten or "#ffffff")
      else
        M.transparent(dir .. "/" .. o.path, o.width, o.height)
      end
    else
      write(dir .. "/" .. o.path, o.content or "x")
    end
  end
  for _, name in pairs(doc.masters or {}) do
    write(dir .. "/" .. name, "PSD")
  end
  return doc
end

-- check(dir) -> exit code, decoded report
function M.check(dir)
  local out, code = M.capture({ "icon", "check", dir, "--json" })
  return code, kwik.json_decode(out)
end

-- python_ready() -> true when the interpreter `kwik icon` will actually run can import the
-- image toolchain.
--
-- It resolves through lib.toolchain like the command does, never the literal `python3`: on a
-- machine where `kwik setup` put the packages in ~/.kwik/venv and the PATH interpreter has
-- none, probing `python3` reported "not available" and silently skipped the one spec that
-- generates icons — which is how kwik5-CLI#35 stayed invisible (same lesson as kwik5-CLI#21).
function M.python_ready()
  local python = require("lib.toolchain").python()
  if not python then
    return false
  end
  local r = kwik.exec(string.format("%s -c \"import PIL, psd_tools, numpy\"",
    require("lib.shell").quote(python)))
  return r ~= nil and r.code == 0
end

return M
