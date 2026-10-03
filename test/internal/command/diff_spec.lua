--- diff_spec.lua
-- `kwik command diff <name> --against <project>` (SPEC.md §19.10, ROADMAP 4.2).
--
-- It unified-diffs the command module and its `ActionCommand.model` between two
-- projects, mirroring `layer diff`: exit 0 either way, the summary says how many
-- files differ.

local S = require("command_support")
local M = {}

S.suite(M)

local MODULE = "local M = {}\nreturn M\n"
local MODEL = '{"command":"animation.play","target":"rect_0"}\n'

local function capture(argv)
  local out = {}
  local real = print
  print = function(s)
    out[#out + 1] = s
  end
  local code = S.run(argv)
  print = real
  return code, kwik.json_decode(table.concat(out, "\n"))
end

local function put(module, model)
  S.write(S.app() .. "/commands/" .. S.PAGE .. "/" .. S.COMMAND .. ".lua", module)
  if model then
    S.write(S.app() .. "/models/" .. S.PAGE .. "/commands/" .. S.COMMAND .. ".json", model)
  end
end

-- make_ref(files) -> a second project with the given book-relative files
local function make_ref(files)
  local ref = S.root .. "-ref"
  kwik.fs.rm_rf(ref)
  for rel, content in pairs(files or {}) do
    S.write(ref .. "/Solar2D/App/" .. S.BOOK .. "/" .. rel, content)
  end
  return ref
end

local function by_kind(obj)
  local out = {}
  for _, f in ipairs(obj.pages[1].files) do
    out[f.kind] = f
  end
  return out
end

local function args(ref)
  return { "command", "diff", S.COMMAND, "--against", ref, "--json",
    "--book", S.BOOK, "--project", S.root }
end

function M.test_diff_against_itself_is_identical()
  S.reset()
  put(MODULE, MODEL)
  local code, obj = capture(args(S.root))
  lunatest.assert_equal(0, code)
  lunatest.assert_equal(0, obj.differing)
  lunatest.assert_equal("identical", by_kind(obj).module.status)
  lunatest.assert_equal("identical", by_kind(obj).model.status)
end

function M.test_diff_reports_a_changed_model()
  S.reset()
  put(MODULE, MODEL)
  local ref = make_ref({
    ["commands/" .. S.PAGE .. "/" .. S.COMMAND .. ".lua"] = MODULE,
    ["models/" .. S.PAGE .. "/commands/" .. S.COMMAND .. ".json"] =
      '{"command":"animation.play","target":"bg"}\n',
  })

  local code, obj = capture(args(ref))
  lunatest.assert_equal(0, code)
  local k = by_kind(obj)
  lunatest.assert_equal("identical", k.module.status)
  lunatest.assert_equal("different", k.model.status)
  lunatest.assert_true(obj.differing >= 1)
  lunatest.assert_not_nil(k.model.diff:find("+", 1, true))
  lunatest.assert_not_nil(k.model.diff:find("target", 1, true))
end

function M.test_diff_reports_a_one_sided_file()
  S.reset()
  put(MODULE, MODEL)
  local ref = make_ref({ ["commands/" .. S.PAGE .. "/" .. S.COMMAND .. ".lua"] = MODULE })

  local code, obj = capture(args(ref))
  lunatest.assert_equal(0, code)
  local k = by_kind(obj)
  lunatest.assert_equal("identical", k.module.status)
  lunatest.assert_equal("only here", k.model.status)
end

function M.test_diff_reports_a_missing_command()
  S.reset()
  local ref = make_ref({})
  local code, obj = capture(args(ref))
  lunatest.assert_equal(0, code)
  lunatest.assert_equal("missing", by_kind(obj).module.status)
  lunatest.assert_equal(0, obj.differing)
end

function M.test_diff_needs_against()
  S.reset()
  lunatest.assert_equal(1, S.run({ "command", "diff", S.COMMAND,
    "--book", S.BOOK, "--project", S.root }))
end

return M
