--- help_support.lua
-- INTERNAL: the fixture behind the `kwik help` syntax specs (SPEC.md §24).
--
-- A syntax topic reads the plugin tree the project already has, so the fixture
-- is a throwaway project that holds a copy of it — the command catalog and the
-- class defaults are all `help` looks at. It also builds the negative case, a
-- project whose plugin tree is missing, which is exit 3.
--
-- The reference checkout is the same dependency the animation and layer suites
-- have; without one, every suite skips.
--
--     M.REF = kwik.env("KWIK_SAMPLE_BOOKS") or $HOME/GitHub/kwik5-sample-books
--
-- `kwik test` puts this directory on `package.path`, so `require` finds it.

local cli = require("cli")

local HOME = kwik.env("HOME") or ""
local M = {}

-- an empty KWIK_SAMPLE_BOOKS means "unset", not "the project at /"
local env_ref = kwik.env("KWIK_SAMPLE_BOOKS")
if env_ref == "" then
  env_ref = nil
end
M.REF = env_ref or (HOME .. "/GitHub/kwik5-sample-books")
M.TEMPLATE = M.REF .. "/Solar2D/lua_modules/kwiksher/resources/template"

M.reason = nil
M.ready = false
M.root = nil
M.NOPLUGIN = nil

-- ---------------------------------------------------------------------------
-- running a topic
-- ---------------------------------------------------------------------------

function M.run(argv)
  return cli.main(argv)
end

-- capture(argv) -> exit code, stdout: run a raw command with `print` collected,
-- so a spec can assert on the page a topic prints.
function M.capture(argv)
  local out, real_print = {}, print
  print = function(line) out[#out + 1] = line end
  local code = cli.main(argv)
  print = real_print
  return code, table.concat(out, "\n")
end

-- topic_at(root, argv) -> exit code, stdout: `kwik help <argv…> --project <root>`
function M.topic_at(root, argv)
  local full = { "help" }
  for _, a in ipairs(argv) do
    full[#full + 1] = a
  end
  full[#full + 1] = "--project"
  full[#full + 1] = root
  return M.capture(full)
end

-- topic(argv) -> the same, against the fixture project
function M.topic(argv)
  return M.topic_at(M.root, argv)
end

-- payload(argv) -> exit code, the decoded `--json` topic
function M.payload(argv)
  local args = {}
  for _, a in ipairs(argv) do
    args[#args + 1] = a
  end
  args[#args + 1] = "--json"
  local code, out = M.topic(args)
  return code, kwik.json_decode(out)
end

-- by_name(payload) -> the `{classes = { … }}` payload keyed by class name
function M.by_name(payload)
  local out = {}
  for _, entry in ipairs((payload or {}).classes or {}) do
    out[entry.name] = entry
  end
  return out
end

-- verbs(entry) -> the class entry's `{ verb = params }`
function M.verbs(entry)
  local out = {}
  for _, verb in ipairs((entry or {}).verbs or {}) do
    out[verb.name] = verb.params
  end
  return out
end

-- ---------------------------------------------------------------------------
-- the project
-- ---------------------------------------------------------------------------

local function build()
  local root = M.root
  kwik.fs.write(root .. "/.kwik/project.json", '{"manifestVersion":1,"project":"help"}\n')
  kwik.fs.copy_tree(M.TEMPLATE .. "/components/pageX",
    root .. "/Solar2D/lua_modules/kwiksher/resources/template/components/pageX")
  -- the catalog the CLI validates with; a released plugin may ship it as
  -- bytecode, which the reader cannot load, so take the reference's source
  kwik.fs.copy_tree(M.TEMPLATE .. "/commands/model.lua",
    root .. "/Solar2D/lua_modules/kwiksher/resources/template/commands/model.lua")

  kwik.fs.write(M.NOPLUGIN .. "/.kwik/project.json",
    '{"manifestVersion":1,"project":"no-plugin"}\n')
end

function M.prepare()
  if M.ready or M.reason then
    return
  end
  if not kwik.fs.is_dir(M.TEMPLATE) then
    M.reason = "reference not found: " .. M.TEMPLATE .. " (set KWIK_SAMPLE_BOOKS)"
    return
  end

  local tmp = kwik.env("TMPDIR") or "/tmp"
  M.root = tmp .. "/kwik-lunatest-help"
  M.NOPLUGIN = tmp .. "/kwik-lunatest-help-no-plugin"
  kwik.fs.rm_rf(M.root)
  kwik.fs.rm_rf(M.NOPLUGIN)

  local ok, err = pcall(build)
  if not ok then
    kwik.fs.rm_rf(M.root)
    kwik.fs.rm_rf(M.NOPLUGIN)
    M.root, M.NOPLUGIN = nil, nil
    error("could not build the help test project: " .. tostring(err), 0)
  end

  M.ready = true
  _G.KWIK_TEST_CLEANUP = M.cleanup
end

function M.cleanup()
  if kwik.env("KWIK_E2E_KEEP") ~= "1" then
    if M.root then
      kwik.fs.rm_rf(M.root)
    end
    if M.NOPLUGIN then
      kwik.fs.rm_rf(M.NOPLUGIN)
    end
  end
  M.root, M.NOPLUGIN = nil, nil
end

function M.need()
  if not M.ready then
    lunatest.skip(M.reason or "the help test project is not available")
  end
end

-- suite_setup for every help suite
function M.suite(suite)
  if kwik.fs.is_dir(M.TEMPLATE) then
    suite.suite_setup = M.prepare
  else
    suite.test_reference_project_is_available = function()
      lunatest.skip("reference not found: " .. M.TEMPLATE .. " (set KWIK_SAMPLE_BOOKS)")
    end
  end
end

return M
