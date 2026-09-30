--- copy_action_spec.lua
-- SPEC.md §19.9: `book new` / `page add` copy a class sibling rather than
-- generating it, so the class's own `M.actions` must resolve against the page's
-- `--command` list. The severity differs from `layer add` on purpose: those verbs
-- only record command *names*, and `kwik command add` materializes the module and
-- model afterwards, so there an unknown command is exit 3 and a command that is
-- listed but not written yet is a warning. A refusal writes nothing.

local S = require("crud_support")
local M = {}

S.suite(M)

local log = require("lib.log")
local scaffold = require("lib.scaffold")

local PAGE2 = "page2"
local BOOK2 = "probe"

-- The class sibling the copy path picks up, in the shape a rendered class file
-- has (`classes.parse_actions` reads `actions = { … }`).
local CLASS = [[local parent,root, M = newModule(...)

local M = {
  name = "star_button",
  actions = {
    onTap = %s,
  },
}

return M
]]

local function fresh()
  S.reset()
  -- `reset` restores the scene but not the page directories a previous case left
  for _, dir in ipairs({ "components", "commands", "models", "assets/images" }) do
    kwik.fs.rm_rf(S.app() .. "/" .. dir .. "/" .. PAGE2)
  end
  kwik.fs.rm_rf(S.scene_path(PAGE2))
  kwik.fs.rm_rf(S.root .. "/fixtures")
  kwik.fs.rm_rf(S.root .. "/Solar2D/App/" .. BOOK2)
end

-- fixture(action) -> the --src path: a layer file with a `button` class sibling
-- whose `onTap` is `action`, as Lua source (`"actWitch"` | `"nope"` | `""`).
local function fixture(action)
  local dir = S.root .. "/fixtures"
  S.write(dir .. "/star.lua", "-- copied layer\n\nlocal M = {}\n\nreturn M\n")
  S.write(dir .. "/star_button.lua", CLASS:format(action))
  return "fixtures/star.lua"
end

-- page_add(src, page, flags…) -> exit code
local function page_add(src, page, ...)
  local argv = { "page", "add", "--book", S.BOOK, "--pages", page,
    "--project", S.root, "--src", src, "--class", "button" }
  for _, a in ipairs({ ... }) do
    argv[#argv + 1] = a
  end
  return S.run(argv)
end

-- book_new(src, book) -> exit code
local function book_new(src, book)
  return S.run({ "book", "new", book, "--pages", "page1", "--project", S.root,
    "--src", src, "--class", "button" })
end

-- run_capture(fn) -> code, { warning, … }
--
-- The runner silences lib.log and log.warn writes to a stream lib.log captured at
-- load time, so the warnings are captured by swapping the one function: what the
-- user sees is asserted, not only the exit code.
local function run_capture(fn)
  local captured = {}
  local real = log.warn
  log.warn = function(fmt, ...)
    captured[#captured + 1] =
      select("#", ...) > 0 and string.format(fmt, ...) or tostring(fmt)
  end
  local ok, code = pcall(fn)
  log.warn = real
  if not ok then
    error(code, 0)
  end
  return code, captured
end

-- ---------------------------------------------------------------------------

function M.test_a_copied_class_with_an_unknown_action_is_refused()
  fresh()
  local src = fixture('"nope"')

  lunatest.assert_equal(3, page_add(src, PAGE2))
  -- refused before anything landed: no scene, no page directory, no class file
  lunatest.assert_false(S.exists(S.scene_path(PAGE2)), "a refused create wrote the scene")
  lunatest.assert_false(S.exists(S.app() .. "/components/" .. PAGE2), "a refused create made the dirs")
end

function M.test_a_dry_run_reports_the_same_refusal()
  fresh()
  local src = fixture('"nope"')

  lunatest.assert_equal(3, page_add(src, PAGE2, "--dry-run"))
  lunatest.assert_false(S.exists(S.scene_path(PAGE2)))
end

function M.test_book_new_refuses_a_copied_class_with_an_unknown_action()
  fresh()
  local src = fixture('"nope"')

  lunatest.assert_equal(3, book_new(src, BOOK2))
  lunatest.assert_false(S.exists(S.root .. "/Solar2D/App/" .. BOOK2),
    "a refused book new wrote the book")
end

-- The command is listed in the page's scene, but `kwik command add` has not
-- written its module yet: that is the documented next step, not a failure.
function M.test_a_listed_command_without_its_files_yet_warns_only()
  fresh()
  local src = fixture('"actWitch"')

  local code, warnings = run_capture(function()
    return page_add(src, PAGE2, "--command", "actWitch")
  end)
  lunatest.assert_equal(0, code)
  lunatest.assert_equal(1, #warnings)
  lunatest.assert_equal("class button binds onTap = \"actWitch\" on page page2:"
    .. " command actWitch has no module;"
    .. " run: kwik command add actWitch --book anim --pages page2", warnings[1])
  -- the page and the copied class are there, so the fix is one `command add`
  lunatest.assert_true(S.exists(S.scene_path(PAGE2)))
  lunatest.assert_match('onTap = "actWitch"', S.read(S.layers_dir(PAGE2) .. "/star_button.lua"))
  lunatest.assert_match("commands = { \"actWitch\" }", S.read(S.scene_path(PAGE2)))
end

function M.test_a_listed_command_with_its_module_and_model_is_accepted()
  fresh()
  local src = fixture('"actWitch"')
  S.write(scaffold.command_module_path(S.root, S.BOOK, PAGE2, "actWitch"), "return {}\n")
  S.write(scaffold.command_model_path(S.root, S.BOOK, PAGE2, "actWitch"), "{}\n")

  local code, warnings = run_capture(function()
    return page_add(src, PAGE2, "--command", "actWitch")
  end)
  lunatest.assert_equal(0, code)
  lunatest.assert_equal(0, #warnings)
end

function M.test_an_empty_binding_on_a_page_with_commands_warns()
  fresh()
  local src = fixture('""')

  local code, warnings = run_capture(function()
    return page_add(src, PAGE2, "--command", "actWitch")
  end)
  lunatest.assert_equal(0, code)
  lunatest.assert_equal(1, #warnings)
  lunatest.assert_equal("button.onTap is unbound; page has: actWitch", warnings[1])
end

function M.test_an_empty_binding_on_a_command_less_page_stays_quiet()
  fresh()
  local src = fixture('""')

  local code, warnings = run_capture(function()
    return page_add(src, PAGE2)
  end)
  lunatest.assert_equal(0, code)
  lunatest.assert_equal(0, #warnings)
end

return M
