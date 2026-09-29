--- set_spec.lua
-- `kwik layer set` — the update half of layer CRUD (SPEC.md §20).

local S = require("layer_support")
local M = {}

S.suite(M)

local function props(name)
  return S.layers_dir() .. "/" .. name .. "_properties.lua"
end

function M.test_creates_the_properties_override_when_missing()
  S.reset()
  lunatest.assert_equal(0, S.add("star"))
  lunatest.assert_equal(0, S.run({
    "layer", "set", "star", "--book", S.BOOK, "--pages", S.PAGE,
    "--project", S.root, "width=200", "alpha=0.5",
  }))

  local src = S.read(props("star"))
  lunatest.assert_match("M.properties = {", src)
  lunatest.assert_match("width = 200", src)
  lunatest.assert_match("alpha = 0.5", src)
end

function M.test_updates_in_place_without_duplicating_the_key()
  S.reset()
  S.run({ "layer", "set", "star", "--book", S.BOOK, "--pages", S.PAGE, "--project", S.root, "width=200" })
  S.run({ "layer", "set", "star", "--book", S.BOOK, "--pages", S.PAGE, "--project", S.root, "width=333" })

  lunatest.assert_match("width = 333", S.read(props("star")))
  lunatest.assert_equal(1, S.count(props("star"), "width"))
end

function M.test_inserts_a_key_that_is_not_there()
  S.reset()
  S.run({ "layer", "set", "star", "--book", S.BOOK, "--pages", S.PAGE, "--project", S.root, "alpha=1" })
  S.run({ "layer", "set", "star", "--book", S.BOOK, "--pages", S.PAGE, "--project", S.root, "rotation=45" })

  local src = S.read(props("star"))
  lunatest.assert_match("rotation = 45", src)
  lunatest.assert_equal(1, S.count(props("star"), "rotation"))
end

function M.test_value_types_are_parsed()
  S.reset()
  S.run({
    "layer", "set", "star", "--book", S.BOOK, "--pages", S.PAGE, "--project", S.root,
    "width=200", "alpha=0.5", "autoPlay=true", "name=star", 'tag="3"',
  })
  local src = S.read(props("star"))
  lunatest.assert_match("width = 200,", src)
  lunatest.assert_match("alpha = 0.5,", src)
  lunatest.assert_match("autoPlay = true,", src)
  lunatest.assert_match('name = "star",', src)
  lunatest.assert_match('tag = "3",', src)
end

function M.test_unset_writes_nil()
  S.reset()
  S.run({ "layer", "set", "star", "--book", S.BOOK, "--pages", S.PAGE, "--project", S.root, "alpha=1" })
  S.run({ "layer", "set", "star", "--book", S.BOOK, "--pages", S.PAGE, "--project", S.root, "--unset", "alpha" })
  lunatest.assert_match("alpha = nil", S.read(props("star")))
end

function M.test_class_file_and_nested_layer_options()
  S.reset()
  lunatest.assert_equal(0, S.add("star"))
  local class_file = S.layers_dir() .. "/star_button.lua"
  S.write(class_file,
    'local parent,root = newModule(...)\nlocal M = { class = "button" }\n'
    .. "M.layerOptions = { referencePoint = \"Center\" }\n"
    .. "M.properties = {\n  duration = 500,\n}\nreturn M\n")

  local code = S.run({
    "layer", "set", "star", "--class", "button", "--book", S.BOOK, "--pages", S.PAGE,
    "--project", S.root, "duration=900", "layerOptions.deltaX=40",
  })
  lunatest.assert_equal(0, code)

  local src = S.read(class_file)
  lunatest.assert_match("duration = 900", src)
  lunatest.assert_match("deltaX = 40", src)
  lunatest.assert_equal(1, S.count(class_file, "duration"))
end

function M.test_class_file_with_nested_properties_table()
  S.reset()
  lunatest.assert_equal(0, S.add("star"))
  -- the plugin's filter class template nests `properties` in the module table
  local class_file = S.layers_dir() .. "/star_filter.lua"
  S.write(class_file,
    "local M = {\n  properties = {\n    duration = 1000,\n"
    .. "    autoPlay = true,\n  },\n  layer = \"star\"\n}\nreturn M\n")

  lunatest.assert_equal(0, S.run({
    "layer", "set", "star", "--class", "filter", "--book", S.BOOK, "--pages", S.PAGE,
    "--project", S.root, "duration=400", "autoPlay=false",
  }))

  local src = S.read(class_file)
  lunatest.assert_match("duration = 400", src)
  lunatest.assert_match("autoPlay = false", src)
  lunatest.assert_equal(1, S.count(class_file, "duration"))
end

function M.test_props_file_json_object()
  S.reset()
  lunatest.assert_equal(0, S.add("star"))
  local class_file = S.layers_dir() .. "/star_button.lua"
  S.write(class_file,
    'local parent,root = newModule(...)\nlocal M = { class = "button" }\n'
    .. "M.layerOptions = { referencePoint = \"Center\" }\n"
    .. "M.properties = {\n  duration = 500,\n}\nreturn M\n")

  local json_file = S.root .. "/props.json"
  S.write(json_file,
    '{"duration": 900, "autoPlay": false, "name": "star",'
    .. ' "layerOptions": {"deltaX": 40, "deltaY": 7}}')

  lunatest.assert_equal(0, S.run({
    "layer", "set", "star", "--class", "button", "--book", S.BOOK, "--pages", S.PAGE,
    "--project", S.root, "--props-file", json_file,
  }))

  local src = S.read(class_file)
  lunatest.assert_match("duration = 900", src)
  lunatest.assert_match("autoPlay = false", src)
  lunatest.assert_match('name = "star"', src)
  lunatest.assert_match("deltaX = 40", src)
  lunatest.assert_match("deltaY = 7", src)
end

function M.test_props_file_key_value_lines_and_positional_override()
  S.reset()
  lunatest.assert_equal(0, S.add("star"))
  local props_file = S.root .. "/props.txt"
  S.write(props_file, "# a comment\n\nwidth=200\nalpha=0.5\nautoPlay=true\nname=star\n")

  lunatest.assert_equal(0, S.run({
    "layer", "set", "star", "--book", S.BOOK, "--pages", S.PAGE,
    "--project", S.root, "--props", props_file, "width=999",
  }))

  local src = S.read(props("star"))
  lunatest.assert_match("width = 999", src)
  lunatest.assert_match("alpha = 0.5", src)
  lunatest.assert_match("autoPlay = true", src)
  lunatest.assert_match('name = "star"', src)
  lunatest.assert_equal(1, S.count(props("star"), "width"))
end

function M.test_missing_props_file_is_exit_3()
  S.reset()
  lunatest.assert_equal(3, S.run({
    "layer", "set", "star", "--book", S.BOOK, "--pages", S.PAGE,
    "--project", S.root, "--props-file", S.root .. "/nope.json",
  }))
end

function M.test_replaces_a_key_that_follows_a_comment()
  S.reset()
  lunatest.assert_equal(0, S.add("star"))
  -- the plugin's defaults put comment lines before many keys
  local class_file = S.layers_dir() .. "/star_button.lua"
  S.write(class_file,
    'local parent,root = newModule(...)\nlocal M = { class = "button" }\n'
    .. "M.properties = {\n  duration = 500,\n  -- keep me\n  easing = \"inCircular\",\n}\nreturn M\n")

  lunatest.assert_equal(0, S.run({
    "layer", "set", "star", "--class", "button", "--book", S.BOOK, "--pages", S.PAGE,
    "--project", S.root, "easing=outBack",
  }))

  local src = S.read(class_file)
  lunatest.assert_match('easing = "outBack"', src)
  lunatest.assert_match("%-%- keep me", src)
  lunatest.assert_equal(1, S.count(class_file, "easing"))
end

function M.test_refuses_a_file_without_the_properties_table()
  S.reset()
  local class_file = S.layers_dir() .. "/star_button.lua"
  S.write(class_file, "local M = {}\nM.somethingElse = {}\nreturn M\n")
  lunatest.assert_equal(3, S.run({
    "layer", "set", "star", "--class", "button", "--book", S.BOOK, "--pages", S.PAGE,
    "--project", S.root, "duration=900",
  }))
end

function M.test_pages_are_required()
  S.reset()
  lunatest.assert_equal(1, S.run({
    "layer", "set", "star", "--book", S.BOOK, "--project", S.root, "width=1",
  }))
end

function M.test_nothing_to_set_is_a_usage_error()
  S.reset()
  lunatest.assert_equal(1, S.run({
    "layer", "set", "star", "--book", S.BOOK, "--pages", S.PAGE, "--project", S.root,
  }))
end

function M.test_dry_run_writes_nothing()
  S.reset()
  lunatest.assert_equal(0, S.run({
    "layer", "set", "star", "--book", S.BOOK, "--pages", S.PAGE, "--project", S.root,
    "width=200", "--dry-run",
  }))
  lunatest.assert_false(S.exists(props("star")))
end

return M
