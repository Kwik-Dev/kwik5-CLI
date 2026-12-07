--- icon_spec.lua
-- `kwik icon` — the catalog, the plan/manifest, native `check` and `install`
-- (SPEC.md §29). Everything here is offline: `new` is exercised through
-- `--dry-run`, which builds the whole plan without Python and writes nothing,
-- and `check`/`install` run against a tree the spec writes itself.
--
-- The single end-to-end generation test is guarded on Pillow + psd-tools, so the
-- default `./kwik test` stays Python-free.

local S = require("icon_support")
local M = {}

S.suite(M)

-- ---------------------------------------------------------------------------
-- list: the catalog
-- ---------------------------------------------------------------------------

function M.test_list_runs_without_a_project()
  -- the human-readable listing goes through lib.log (not `print`), so this
  -- asserts the command, not its wording; the matrix itself is the JSON test.
  local _, code = S.capture({ "icon", "list" })
  lunatest.assert_equal(0, code)
end

function M.test_list_json_is_the_matrix()
  local out, code = S.capture({ "icon", "list", "--json" })
  lunatest.assert_equal(0, code)
  local doc = kwik.json_decode(out)

  lunatest.assert_equal(1024, doc.master.width)
  lunatest.assert_equal(1536, doc.splashMaster)
  lunatest.assert_equal(66, doc.safeZone)

  -- six targets, in catalog order; store is opt-in
  lunatest.assert_equal(6, #doc.targets)
  local names = {}
  for _, t in ipairs(doc.targets) do
    names[#names + 1] = t.name
  end
  lunatest.assert_equal("ios", names[1])
  lunatest.assert_equal("store", names[6])
  lunatest.assert_equal(5, #doc.defaults)

  -- iOS is 10 icons + Contents.json
  lunatest.assert_equal(11, doc.targets[1].outputs)
end

-- ---------------------------------------------------------------------------
-- new: usage and the plan
-- ---------------------------------------------------------------------------

function M.test_new_needs_a_source()
  local _, code = S.capture({ "icon", "new" })
  lunatest.assert_equal(1, code)
end

function M.test_new_rejects_a_missing_source()
  local _, code = S.capture({ "icon", "new", S.root .. "/nope.png" })
  lunatest.assert_equal(3, code)
end

function M.test_new_rejects_an_unknown_target()
  lunatest.assert_equal(1, (S.plan(S.source, { extra = { "--target", "watchos" } })))
end

function M.test_new_rejects_a_bad_fit()
  lunatest.assert_equal(1, (S.plan(S.source, { extra = { "--fit", "zoom" } })))
end

function M.test_new_rejects_contradicting_psd_flags()
  -- contradictory flags are caught after the plan, before anything is written
  local out, code = S.capture({ "icon", "new", S.source, "--out", S.root .. "/set",
    "--psd-only", "--no-psd" })
  lunatest.assert_equal(1, code, out)
end

function M.test_dry_run_plans_the_default_targets()
  local code, doc = S.plan()
  lunatest.assert_equal(0, code)

  -- 10 iOS + Contents.json, 10 Android + 2 xml, 3 launch, 1 splash,
  -- 8 desktop + 10 iconset + ico + 2 scripts (+ icns where iconutil can build it)
  local icns = require("lib.shell").which_path("iconutil") ~= nil and 1 or 0
  lunatest.assert_equal(48 + icns, #doc.outputs)
  lunatest.assert_equal(5, #doc.targets)

  -- iOS icons are flattened and opaque: the App Store rejects an alpha channel
  local ios = {}
  for _, o in ipairs(doc.outputs) do
    if o.path:match("^ios/Icon%-%d+%.png$") then
      ios[#ios + 1] = o
      lunatest.assert_equal(false, o.alpha)
      lunatest.assert_true(o.flatten ~= nil)
    end
  end
  lunatest.assert_equal(10, #ios)

  -- the adaptive foreground keeps the 66/108 safe zone
  local fg = 0
  for _, o in ipairs(doc.outputs) do
    if o.role == "foreground" then
      fg = fg + 1
      lunatest.assert_equal(66, o.safeZone)
    end
  end
  lunatest.assert_equal(5, fg)

  -- both masters are planned, and the PSD names are stable
  lunatest.assert_equal("icon.psd", doc.masters.icon)
  lunatest.assert_equal("splash.psd", doc.masters.splash)

  -- a dry run writes nothing at all
  lunatest.assert_false(kwik.fs.is_dir(S.root .. "/set"))
end

function M.test_store_is_opt_in()
  local _, doc = S.plan(S.source, { extra = { "--target", "store" } })
  lunatest.assert_equal(1, #doc.targets)
  lunatest.assert_equal(3, #doc.outputs)
  local feature
  for _, o in ipairs(doc.outputs) do
    if o.role == "feature" then
      feature = o
    end
  end
  lunatest.assert_true(feature ~= nil)
  lunatest.assert_equal(500, feature.height)
end

function M.test_targets_accept_a_comma_list_and_repeats()
  local _, doc = S.plan(S.source, { extra = { "--target", "ios,launch", "--target", "splash" } })
  lunatest.assert_equal(3, #doc.targets)
end

function M.test_options_are_frozen_in_the_manifest()
  local _, doc = S.plan(S.source, {
    extra = { "--padding", "4", "--mask", "squircle", "--radius", "30",
      "--background", "#112233", "--fit", "cover", "--no-ios-opaque" },
  })
  lunatest.assert_equal(4, doc.options.padding)
  lunatest.assert_equal("squircle", doc.options.mask)
  lunatest.assert_equal(30, doc.options.radius)
  lunatest.assert_equal("#112233", doc.options.background)
  lunatest.assert_equal("cover", doc.options.fit)
  lunatest.assert_equal(false, doc.options.iosOpaque)

  -- --no-ios-opaque leaves iOS with alpha (an explicit choice, not a default)
  for _, o in ipairs(doc.outputs) do
    if o.path:match("^ios/Icon%-1024") then
      lunatest.assert_equal(true, o.alpha)
    end
  end
end

function M.test_new_refuses_to_overwrite_without_force()
  local dir = S.root .. "/existing"
  kwik.fs.write(dir .. "/icons.json", kwik.json_encode({ version = 1, outputs = {} }))
  local _, code = S.capture({ "icon", "new", S.source, "--out", dir })
  lunatest.assert_equal(3, code)
end

-- ---------------------------------------------------------------------------
-- check: native, offline
-- ---------------------------------------------------------------------------

function M.test_check_needs_a_manifest()
  local _, code = S.capture({ "icon", "check", S.root .. "/nothing-here" })
  lunatest.assert_equal(3, code)
end

function M.test_check_accepts_a_matching_tree()
  local dir = S.root .. "/good"
  local _, doc = S.plan()
  S.tree(dir, doc)

  local code, report = S.check(dir)
  lunatest.assert_equal(0, code)
  lunatest.assert_true(report.ok)
  lunatest.assert_equal(#doc.outputs, report.checked)
  lunatest.assert_equal(0, report.counts.findings)
end

function M.test_check_reports_a_missing_file_and_a_bad_size()
  local dir = S.root .. "/broken"
  local _, doc = S.plan(S.source, { extra = { "--target", "ios" } })
  S.tree(dir, doc)

  kwik.fs.rm_rf(dir .. "/ios/Icon-40.png")
  -- a wrong size where a size was planned
  S.png(dir .. "/ios/Icon-58.png", 16, 16, "#ffffff")

  local code, report = S.check(dir)
  lunatest.assert_equal(3, code)
  local codes = {}
  for _, f in ipairs(report.findings) do
    codes[f.code] = (codes[f.code] or 0) + 1
  end
  lunatest.assert_equal(1, codes.missing)
  lunatest.assert_equal(1, codes.size)
end

function M.test_check_flags_an_alpha_channel_on_an_ios_icon()
  local dir = S.root .. "/alpha"
  local _, doc = S.plan(S.source, { extra = { "--target", "ios" } })
  S.tree(dir, doc)

  -- rewrite Icon-1024 as RGBA: exactly the App Store rejection
  S.transparent(dir .. "/ios/Icon-1024.png", 1024, 1024)

  local code, report = S.check(dir)
  lunatest.assert_equal(3, code)
  lunatest.assert_equal(1, report.counts.findings)
  lunatest.assert_equal("alpha", report.findings[1].code)
  lunatest.assert_equal("ios/Icon-1024.png", report.findings[1].path)
end

function M.test_check_reports_a_missing_master()
  local dir = S.root .. "/no-master"
  local _, doc = S.plan(S.source, { extra = { "--target", "launch" } })
  S.tree(dir, doc)
  kwik.fs.rm_rf(dir .. "/splash.psd")

  local code, report = S.check(dir)
  lunatest.assert_equal(3, code)
  lunatest.assert_equal("master", report.findings[1].code)
end

-- ---------------------------------------------------------------------------
-- render
-- ---------------------------------------------------------------------------

function M.test_render_needs_a_manifest()
  local _, code = S.capture({ "icon", "render", S.root .. "/nothing-here" })
  lunatest.assert_equal(3, code)
end

function M.test_render_dry_run_reports_the_plan()
  local dir = S.root .. "/renderable"
  local _, doc = S.plan(S.source, { extra = { "--target", "ios" } })
  S.tree(dir, doc)

  local out, code = S.capture({ "icon", "render", dir, "--dry-run", "--json" })
  lunatest.assert_equal(0, code)
  lunatest.assert_equal(11, #kwik.json_decode(out).outputs)
end

-- ---------------------------------------------------------------------------
-- install
-- ---------------------------------------------------------------------------

function M.test_install_needs_a_project()
  local dir = S.root .. "/projectless"
  local _, doc = S.plan(S.source, { extra = { "--target", "ios" } })
  S.tree(dir, doc)

  local _, code = S.capture({ "icon", "install", dir, "--project", S.root .. "/not-a-project" })
  lunatest.assert_equal(9, code)
end

function M.test_install_copies_into_solar2d_and_patches_the_colour()
  local dir = S.root .. "/inst"
  local _, doc = S.plan(S.source, { extra = { "--target", "ios,android", "--background", "#112233" } })
  S.tree(dir, doc)

  -- an existing values.xml with another colour and an unrelated resource
  kwik.fs.write(S.project .. "/Solar2D/AndroidResources/res/values/values.xml",
    '<?xml version="1.0" encoding="utf-8"?>\n<resources>\n'
    .. '    <color name="ic_launcher_background">#15073e</color>\n'
    .. '    <color name="brand">#ff0000</color>\n</resources>\n')

  local out, code = S.capture({ "icon", "install", dir, "--project", S.project, "--json" })
  lunatest.assert_equal(3, code) -- the existing values.xml has another colour
  lunatest.assert_equal(1, kwik.json_decode(out).conflicts)

  -- `--force` patches the colour and writes the rest
  local _, code2 = S.capture({ "icon", "install", dir, "--project", S.project, "--force" })
  lunatest.assert_equal(0, code2)

  local catalog = S.project .. "/Solar2D/Images.xcassets/AppIcon.appiconset"
  lunatest.assert_true(kwik.fs.is_file(catalog .. "/Icon-40.png"))
  lunatest.assert_true(kwik.fs.is_file(catalog .. "/Icon-1024.png"))
  lunatest.assert_true(kwik.fs.is_file(catalog .. "/Contents.json"))

  local values = kwik.fs.read(S.project .. "/Solar2D/AndroidResources/res/values/values.xml")
  lunatest.assert_true(values:find("#112233", 1, true) ~= nil)
  lunatest.assert_true(values:find('name="brand"', 1, true) ~= nil) -- preserved

  -- a second run changes nothing
  local out3, code3 = S.capture({ "icon", "install", dir, "--project", S.project, "--json" })
  lunatest.assert_equal(0, code3)
  lunatest.assert_equal(0, kwik.json_decode(out3).conflicts)
end

-- ---------------------------------------------------------------------------
-- the real thing (guarded)
-- ---------------------------------------------------------------------------

function M.test_new_generates_the_whole_set()
  if not S.python_ready() then
    return "the interpreter kwik icon resolves has no Pillow/psd-tools (run `kwik setup`)"
  end

  -- `desktop` is always safe to ask for now: the plan drops `Icon-osx.icns` where `iconutil` cannot
  -- build it, so the renderer and the verify agree on every platform (kwik5-CLI#36).
  local targets = "ios,android,desktop"
  local expect_desktop = true
  local expect_icns = require("lib.shell").which_path("iconutil") ~= nil

  local dir = S.root .. "/real"
  local out, code = S.capture({ "icon", "new", S.source, "--out", dir,
    "--target", targets, "--background", "#3366cc" })
  lunatest.assert_equal(0, code)

  lunatest.assert_true(kwik.fs.is_file(dir .. "/icons.json"))
  local info = kwik.image.info(dir .. "/ios/Icon-1024.png", { colours = false })
  lunatest.assert_equal(1024, info.width)
  lunatest.assert_equal(false, info.alpha)
  if expect_desktop then
    local small = kwik.image.info(dir .. "/desktop/desktop_icon-assets/icon_16x16.png", { colours = false })
    lunatest.assert_equal(16, small.width)
  end
  -- the `.icns` exists exactly where `iconutil` does — that is the whole of #36
  lunatest.assert_equal(expect_icns, kwik.fs.is_file(dir .. "/desktop/Icon-osx.icns"))

  -- the native check agrees with what was written
  local code2 = S.check(dir)
  lunatest.assert_equal(0, code2)

  -- and `render` re-cuts from the masters
  local _, code3 = S.capture({ "icon", "render", dir })
  lunatest.assert_equal(0, code3)
end

-- ---------------------------------------------------------------------------
-- the plan matches what the host can build (kwik5-CLI#36)
-- ---------------------------------------------------------------------------

-- `Icon-osx.icns` needs `iconutil` (macOS-only). The renderer has always skipped it elsewhere, but the
-- plan listed it unconditionally, so the post-render verify failed the whole run with exit 10 on
-- Linux/WSL — after writing everything else. The plan now carries the answer.
function M.test_plan_plans_the_icns_only_when_it_can_be_built()
  local icons = require("lib.icons")

  local with = icons.plan(icons.normalize_options({ icns = true }), { "desktop" })
  local without = icons.plan(icons.normalize_options({ icns = false }), { "desktop" })
  local unasked = icons.plan(icons.normalize_options({}), { "desktop" })

  local function has_icns(plan)
    for _, o in ipairs(plan.outputs) do
      if o.path == "desktop/Icon-osx.icns" then return true end
    end
    return false
  end

  lunatest.assert_equal(true, has_icns(with))
  lunatest.assert_equal(false, has_icns(without))
  -- an option nobody set keeps the old macOS default: the file is planned
  lunatest.assert_equal(true, has_icns(unasked))
  -- and the rest of the desktop target is untouched either way
  lunatest.assert_equal(#with.outputs, #without.outputs + 1)
end

-- ---------------------------------------------------------------------------
-- the interpreter the renderer runs (D-R, kwik5-CLI#35)
-- ---------------------------------------------------------------------------

-- `kwik icon` used to run the literal `python3`, so it ignored the venv `kwik setup` fills and
-- `kwik doctor` prefers: the packages were installed and the command still refused, pointing at
-- `pip3` (the system interpreter) as the remedy. These pin the resolution instead of the code.
function M.test_python_interpreter_is_the_one_the_rest_of_the_cli_uses()
  local toolchain = require("lib.toolchain")
  local scripts = require("lib.scripts")

  local python, source = toolchain.python()
  local scripted, scripted_source = scripts.python()

  -- one resolver, so `kwik icon` and `kwik psd` cannot disagree about where Python is
  lunatest.assert_equal(python, scripted)
  lunatest.assert_equal(source, scripted_source)

  if not python then
    return "no python3 on this machine: the venv-and-PATH branch is unexercised"
  end
  lunatest.assert_true(source == "venv" or source == "path")

  -- D-R: the venv wins over PATH, and it is exactly where `kwik setup` installs
  local platform = kwik.platform()
  local venv_python = toolchain.venv_bin(toolchain.venv_dir(platform.os), platform.os)
    .. (platform.os == "windows" and "/python.exe" or "/python3")
  if kwik.fs.is_file(venv_python) then
    lunatest.assert_equal(venv_python, python)
    lunatest.assert_equal("venv", source)
  else
    lunatest.assert_equal("path", source)
  end
end

return M
