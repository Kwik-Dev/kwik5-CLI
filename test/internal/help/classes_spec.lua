--- classes_spec.lua
-- `kwik help classes` and `help class <name>` — the class syntax (SPEC.md §24.3,
-- §24.4). What `class` prints is the table `layer add --class` renders, read
-- through `lib.classes`.

local S = require("help_support")
local M = {}

S.suite(M)

function M.test_classes_lists_every_class_with_its_group()
  S.need()
  local code, out = S.topic({ "classes" })
  lunatest.assert_equal(0, code)
  lunatest.assert_true(out:find("animation\n  %a") ~= nil, "classes should be listed under their group")
  lunatest.assert_true(out:find("\n  linear\n") ~= nil, "linear should be listed")
  lunatest.assert_true(out:find("\ninteraction\n  %a") ~= nil)
end

function M.test_classes_json_is_name_and_group()
  S.need()
  local code, payload = S.payload({ "classes" })
  lunatest.assert_equal(0, code)

  local by_name = S.by_name(payload)
  lunatest.assert_equal("animation", by_name.linear.group)
  lunatest.assert_equal("interaction", by_name.button.group)
  lunatest.assert_equal("replacement", by_name.particles.group)

  -- the whole catalogue, not just the classes this book happens to use
  local classes = require("lib.classes")
  lunatest.assert_equal(#classes.known(S.root), #payload.classes)
end

function M.test_class_prints_the_table_layer_add_writes()
  S.need()
  local code, out = S.topic({ "class", "linear" })
  lunatest.assert_equal(0, code)
  lunatest.assert_true(out:find("linear (animation)", 1, true) ~= nil)
  lunatest.assert_true(out:find('class = "Linear"', 1, true) ~= nil)
  lunatest.assert_true(out:find("duration = 2000", 1, true) ~= nil)
  lunatest.assert_true(out:find("kwik layer add <layer> --class linear", 1, true) ~= nil)
end

function M.test_class_json_carries_the_defaults_table()
  S.need()
  local code, payload = S.payload({ "class", "linear" })
  lunatest.assert_equal(0, code)
  lunatest.assert_equal(1, #payload.classes)

  local entry = payload.classes[1]
  lunatest.assert_equal("linear", entry.name)
  lunatest.assert_equal("animation", entry.group)
  lunatest.assert_equal("Linear", entry.defaults.class)
  lunatest.assert_equal(2000, entry.defaults.properties.duration)
  lunatest.assert_equal("inCircular", entry.defaults.properties.easing)
  lunatest.assert_equal(1, entry.defaults.from.alpha)
  -- the exporter's positional colour became the named form the templates read
  lunatest.assert_equal(0.2, entry.defaults.breadcrumbs.color.a)
end

-- the effect group's parameters come from the sibling `filters.json`, flattened
-- into the `from`/`to` the filter template reads (SPEC.md §24.4)
function M.test_class_flattens_the_effect_group_parameters()
  S.need()
  local code, payload = S.payload({ "class", "filter" })
  lunatest.assert_equal(0, code)
  local defaults = payload.classes[1].defaults
  lunatest.assert_equal("bloom", defaults.filter.effect)
  lunatest.assert_equal(240, defaults.from.blur_vertical_sigma)
  lunatest.assert_equal(defaults.from.blur_vertical_sigma, defaults.to.blur_vertical_sigma)
end

function M.test_an_unknown_class_is_exit_3()
  S.need()
  lunatest.assert_equal(3, (S.topic({ "class", "nope" })))
  lunatest.assert_equal(1, (S.topic({ "class" })))
end

-- a class whose defaults ship without a class template cannot be rendered, which
-- is exactly what `layer add --class` reports
function M.test_a_class_without_a_template_is_exit_3()
  S.need()
  local classes = require("lib.classes")
  for _, name in ipairs(classes.known(S.root)) do
    if not classes.locate(S.root, name) then
      lunatest.assert_equal(3, (S.topic({ "class", name })))
      return
    end
  end
  lunatest.skip("every class the reference ships has a template")
end

return M
