--- diff_spec.lua
-- `kwik layer get`/`diff --summary` and the per-side class discovery
-- (SPEC.md §19.9, ROADMAP 4.2).
--
-- The reference project is a second, hand-written project beside the shared
-- one: `layer diff --against <ref>` must read **each side's own scene**, so a
-- class only the reference declares is still compared.

local S = require("crud_support")
local M = {}

S.suite(M)

local CLASS_250 = [[local parent,root, M = newModule(...)
local M = {
  properties = {
    target = "rect_0",
    duration = 250,
    loop = 5,
  },
  actions = {
    onComplete = "",
  },
}
return M
]]

local CLASS_500 = [[local parent,root, M = newModule(...)
local M = {
  properties = {
    target = "rect_0",
    duration = 500,
    loop = 5,
    easing = "inQuad",
  },
  actions = {
    onComplete = "",
  },
}
return M
]]

-- the same values as CLASS_250, formatted differently: the bytes differ, the
-- parsed properties do not
local CLASS_250_REFORMATTED = (CLASS_250:gsub("duration = 250,", "duration    = 250,"))

local PLAIN = "local M = {}\nreturn M\n"

local function scene(entries)
  return table.concat({
    "local sceneName = ...",
    "--",
    "local scene = require('controller.scene').new(sceneName, {",
    "    components = {",
    "      layers = " .. entries .. ",",
    "      audios = { }, groups = { }, timers = { }, variables = { }, page = { }",
    "    },",
    "    commands = { },",
    "    onInit = function(scene) print(\"onInit\") end",
    "})",
    "--",
    "return scene",
    "",
  }, "\n")
end

local BLINK_SCENE = scene('{ { rect_0 = { class= { "blink" } } } }')
local PLAIN_SCENE = scene("{ { rect_0={} } }")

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

-- put_main(with_class) — the shared project's scene and rect_0 files
local function put_main(with_class)
  S.write(S.scene_path(), with_class and BLINK_SCENE or PLAIN_SCENE)
  S.write(S.layers_dir() .. "/rect_0.lua", PLAIN)
  if with_class then
    S.write(S.layers_dir() .. "/rect_0_blink.lua", CLASS_250)
  end
end

-- make_ref(scene_src, files) -> a second project's path
local function make_ref(scene_src, files)
  local ref = S.root .. "-ref"
  kwik.fs.rm_rf(ref)
  S.write(ref .. "/Solar2D/App/" .. S.BOOK .. "/" .. S.PAGE .. ".lua", scene_src)
  local dir = ref .. "/Solar2D/App/" .. S.BOOK .. "/components/" .. S.PAGE .. "/layers"
  for name, content in pairs(files or {}) do
    S.write(dir .. "/" .. name, content)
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

local function pairs_map(list)
  local out = {}
  for _, p in ipairs(list or {}) do
    out[p.key] = p.source
  end
  return out
end

local function diff_args(ref, extra)
  local argv = { "layer", "diff", "rect_0", "--against", ref, "--json",
    "--book", S.BOOK, "--pages", S.PAGE, "--project", S.root }
  for _, a in ipairs(extra or {}) do
    argv[#argv + 1] = a
  end
  return argv
end

-- ---------------------------------------------------------------------------
-- other-side class discovery
-- ---------------------------------------------------------------------------

function M.test_diff_sees_a_reference_only_class()
  S.reset()
  put_main(false)
  local ref = make_ref(BLINK_SCENE, {
    ["rect_0.lua"] = PLAIN,
    ["rect_0_blink.lua"] = CLASS_250,
  })

  local code, obj = capture(diff_args(ref))
  lunatest.assert_equal(0, code)
  lunatest.assert_equal("only against", by_kind(obj)["class:blink"].status)
  lunatest.assert_true(obj.differing >= 1, "the class file counts as a difference")
end

function M.test_diff_sees_a_here_only_class()
  S.reset()
  put_main(true)
  local ref = make_ref(PLAIN_SCENE, { ["rect_0.lua"] = PLAIN })

  local code, obj = capture(diff_args(ref))
  lunatest.assert_equal(0, code)
  lunatest.assert_equal("only here", by_kind(obj)["class:blink"].status)
end

-- ---------------------------------------------------------------------------
-- get --summary
-- ---------------------------------------------------------------------------

function M.test_get_summary_prints_the_class_properties_and_actions()
  S.reset()
  put_main(true)
  local code, obj = capture({ "layer", "get", "rect_0", "--summary", "--json",
    "--book", S.BOOK, "--pages", S.PAGE, "--project", S.root })
  lunatest.assert_equal(0, code)

  local summary
  for _, s in ipairs(obj.pages[1].summaries or {}) do
    if s.kind == "class:blink" then
      summary = s.summary
    end
  end
  lunatest.assert_not_nil(summary, "the class summary is reported")
  local props = pairs_map(summary.properties)
  lunatest.assert_equal("250", props.duration)
  lunatest.assert_equal("5", props.loop)
  lunatest.assert_equal("rect_0", props.target)
  lunatest.assert_equal("", pairs_map(summary.actions).onComplete)
end

-- ---------------------------------------------------------------------------
-- diff --summary
-- ---------------------------------------------------------------------------

function M.test_summary_diff_reports_changed_and_added_properties()
  S.reset()
  put_main(true)
  local ref = make_ref(BLINK_SCENE, {
    ["rect_0.lua"] = PLAIN,
    ["rect_0_blink.lua"] = CLASS_500,
  })

  local code, obj = capture(diff_args(ref, { "--summary" }))
  lunatest.assert_equal(0, code)

  local changes = by_kind(obj)["class:blink"].changes
  local seen = {}
  for _, c in ipairs(changes) do
    seen[c.group .. "." .. c.key] = c
  end
  local duration = seen["properties.duration"]
  lunatest.assert_not_nil(duration)
  lunatest.assert_equal("changed", duration.status)
  lunatest.assert_equal("250", duration.here)
  lunatest.assert_equal("500", duration.against)
  lunatest.assert_equal("only against", seen["properties.easing"].status)
end

function M.test_summary_diff_ignores_a_reformat_with_the_same_values()
  S.reset()
  put_main(true)
  local ref = make_ref(BLINK_SCENE, {
    ["rect_0.lua"] = PLAIN,
    ["rect_0_blink.lua"] = CLASS_250_REFORMATTED,
  })

  local code, obj = capture(diff_args(ref, { "--summary" }))
  lunatest.assert_equal(0, code)
  lunatest.assert_equal("identical", by_kind(obj)["class:blink"].status)
  lunatest.assert_equal(0, obj.differing)

  -- without --summary the same pair is a byte difference
  local _, bytes = capture(diff_args(ref))
  lunatest.assert_equal("different", by_kind(bytes)["class:blink"].status)
end

function M.test_summary_diff_counts_a_one_sided_file()
  S.reset()
  put_main(false)
  local ref = make_ref(BLINK_SCENE, {
    ["rect_0.lua"] = PLAIN,
    ["rect_0_blink.lua"] = CLASS_250,
  })

  local code, obj = capture(diff_args(ref, { "--summary" }))
  lunatest.assert_equal(0, code)
  local entry = by_kind(obj)["class:blink"]
  lunatest.assert_equal("only against", entry.status)
  lunatest.assert_equal("only against", entry.changes[1].status)
end

return M
