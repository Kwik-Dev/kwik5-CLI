--- action_spec.lua
-- SPEC.md §19.9: a generated class's `M.actions` must name a real page command.
-- `layer add` refuses a non-empty binding that does not resolve (exit 3) and
-- warns on an empty one; `layer get` reports the same bindings read-only.

local S = require("crud_support")
local M = {}

S.suite(M)

local scaffold = require("lib.scaffold")
local scene = require("lib.scene")

-- the plugin's `interaction` classes — `button`'s defaults carry `onTap = ""`,
-- so `--class button` is the fixture for the check
local CLASS_SRC = S.REF
  .. "/Solar2D/lua_modules/kwiksher/resources/template/components/pageX/interaction"

local function pagex()
  return S.root
    .. "/Solar2D/lua_modules/kwiksher/resources/template/components/pageX"
end

-- The shared build copies only `shape/`; the class templates are added here so
-- `--class button` can be generated. The reference checkout is the dependency.
local function need_classes()
  S.need()
  if not kwik.fs.is_dir(CLASS_SRC) then
    lunatest.skip("interaction class templates not found: " .. CLASS_SRC)
  end
  kwik.fs.copy_tree(CLASS_SRC, pagex() .. "/interaction")
end

local function class_file(name)
  return S.layers_dir() .. "/" .. name .. "_button.lua"
end

-- bind(name, ...) -> exit code: `layer add --class button`
local function bind(name, ...)
  local argv = { "layer", "add", name, "--book", S.BOOK, "--pages", S.PAGE,
    "--project", S.root, "--class", "button" }
  for _, a in ipairs({ ... }) do
    argv[#argv + 1] = a
  end
  return S.run(argv)
end

-- add_command(name, opts) — list a command in the scene and write its module
-- and model. `module = false` / `model = false` leaves that file out, for the
-- unresolved cases.
local function add_command(name, opts)
  opts = opts or {}
  local module = scaffold.command_module_path(S.root, S.BOOK, S.PAGE, name)
  local model = scaffold.command_model_path(S.root, S.BOOK, S.PAGE, name)
  -- a previous test's files are not removed by S.reset, so clear this command's
  kwik.fs.rm_rf(module)
  kwik.fs.rm_rf(model)
  S.write(S.scene_path(), scene.insert_command(S.read(S.scene_path()), name))
  if opts.module ~= false then
    S.write(module, "return {}\n")
  end
  if opts.model ~= false then
    S.write(model, "{}\n")
  end
end

-- json_run(argv) -> code, payload
local function json_run(argv)
  local out = {}
  local real_print = print
  print = function(line)
    out[#out + 1] = line
  end
  local code = S.run(argv)
  print = real_print
  return code, kwik.json_decode(table.concat(out, "\n"))
end

local function get(name)
  return json_run({ "layer", "get", name, "--book", S.BOOK, "--pages", S.PAGE,
    "--project", S.root, "--json" })
end

function M.test_a_resolved_action_is_accepted()
  need_classes()
  S.reset()
  add_command("actWitch")

  lunatest.assert_equal(0, bind("star", "--action", "onTap=actWitch"))
  lunatest.assert_match('onTap = "actWitch"', S.read(class_file("star")))
end

function M.test_an_unknown_command_is_refused()
  need_classes()
  S.reset()

  lunatest.assert_equal(3, bind("star", "--action", "onTap=nope"))
  lunatest.assert_false(S.exists(S.layers_dir() .. "/star.lua"), "a refused add wrote files")
  lunatest.assert_false(S.exists(class_file("star")))
end

-- The command is listed and its module is there, but no model: still refused.
function M.test_a_command_without_a_model_is_refused()
  need_classes()
  S.reset()
  add_command("actWitch", { model = false })

  lunatest.assert_equal(3, bind("star", "--action", "onTap=actWitch"))
  lunatest.assert_false(S.exists(S.layers_dir() .. "/star.lua"))
end

function M.test_a_command_without_a_module_is_refused()
  need_classes()
  S.reset()
  add_command("actWitch", { module = false })

  lunatest.assert_equal(3, bind("star", "--action", "onTap=actWitch"))
  lunatest.assert_false(S.exists(S.layers_dir() .. "/star.lua"))
end

function M.test_a_dry_run_reports_the_same_failure()
  need_classes()
  S.reset()

  lunatest.assert_equal(3, bind("star", "--action", "onTap=nope", "--dry-run"))
  lunatest.assert_false(S.exists(S.layers_dir() .. "/star.lua"))
end

function M.test_an_unbound_action_on_a_page_with_commands_warns_only()
  need_classes()
  S.reset()
  add_command("actWitch")

  local code, payload = json_run({ "layer", "add", "star", "--book", S.BOOK,
    "--pages", S.PAGE, "--project", S.root, "--class", "button", "--json" })
  lunatest.assert_equal(0, code)
  lunatest.assert_equal("button.onTap is unbound; page has: actWitch",
    payload.pages[1].warnings[1])
  -- still generated, with the empty binding the plugin's defaults leave
  lunatest.assert_match('onTap = ""', S.read(class_file("star")))
end

function M.test_an_unbound_action_on_a_command_less_page_stays_quiet()
  need_classes()
  S.reset()

  local code, payload = json_run({ "layer", "add", "star", "--book", S.BOOK,
    "--pages", S.PAGE, "--project", S.root, "--class", "button", "--json" })
  lunatest.assert_equal(0, code)
  lunatest.assert_equal(0, #(payload.pages[1].warnings or {}))
end

function M.test_layer_get_reports_ok_and_unbound()
  need_classes()
  S.reset()
  add_command("actWitch")
  lunatest.assert_equal(0, bind("ok", "--action", "onTap=actWitch"))
  lunatest.assert_equal(0, bind("empty"))

  local code, payload = get("ok")
  lunatest.assert_equal(0, code)
  lunatest.assert_equal("ok", payload.pages[1].actions[1].status)
  lunatest.assert_equal("actWitch", payload.pages[1].actions[1].value)

  code, payload = get("empty")
  lunatest.assert_equal(0, code)
  lunatest.assert_equal("unbound", payload.pages[1].actions[1].status)
end

-- `layer get` is a report: a finding is a status, never a non-zero exit.
function M.test_layer_get_reports_unknown_missing_module_and_model()
  need_classes()
  S.reset()
  add_command("actWitch")
  lunatest.assert_equal(0, bind("probe", "--action", "onTap=actWitch"))

  -- the binding no longer names a page command
  S.write(class_file("probe"), (S.read(class_file("probe")):gsub("actWitch", "nope")))
  local code, payload = get("probe")
  lunatest.assert_equal(0, code)
  lunatest.assert_equal("unknown command", payload.pages[1].actions[1].status)

  -- the command resolves, but its module is gone
  S.write(class_file("probe"), (S.read(class_file("probe")):gsub("nope", "actWitch")))
  kwik.fs.rm_rf(scaffold.command_module_path(S.root, S.BOOK, S.PAGE, "actWitch"))
  code, payload = get("probe")
  lunatest.assert_equal(0, code)
  lunatest.assert_equal("no module", payload.pages[1].actions[1].status)

  -- ... and then its model
  S.write(scaffold.command_module_path(S.root, S.BOOK, S.PAGE, "actWitch"), "return {}\n")
  kwik.fs.rm_rf(scaffold.command_model_path(S.root, S.BOOK, S.PAGE, "actWitch"))
  code, payload = get("probe")
  lunatest.assert_equal(0, code)
  lunatest.assert_equal("no model", payload.pages[1].actions[1].status)
end

return M
