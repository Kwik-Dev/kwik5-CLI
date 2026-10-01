--- nested_spec.lua
-- Nested layers (SPEC.md §26): the scene model and the `kwik layer` commands.
-- The reference is the `interaction/button` page's `readMe/{en,ja,pt,sp}`.

local S = require("crud_support")
local scene = require("lib.scene")
local M = {}

S.suite(M)

-- The reference page's scene shape (SPEC.md §26.8): a parent whose value is a
-- child list, each child written in the flat syntax.
local NESTED = [[local sceneName = ...
--
local model = {
  components = {
    layers = {
      {
        kwkcover = {
        }
      },
      {
        readMe = {     {
          en = {
            class={ "button", }  }
        },
        {
          ja = {
            class={ "button", }  }
        },
        {
          pt = {
          }
        },
        {
          sp = {
          }
        },

        }
      },
    },
    audios = { },
  },
}
local scene = require('controller.scene').new(sceneName, model)
return scene
]]

local function compiles(src)
  return loadstring(src) ~= nil
end

local function children_of(entries, name)
  for _, e in ipairs(entries) do
    if e.name == name then
      return e.children
    end
  end
  return nil
end

-- ---------------------------------------------------------------------------
-- the scene model
-- ---------------------------------------------------------------------------

function M.test_parses_a_parent_and_its_children()
  local entries = scene.parse(NESTED)
  lunatest.assert_equal(2, #entries)
  lunatest.assert_equal("kwkcover", entries[1].name)
  lunatest.assert_nil(entries[1].children)

  local readme = entries[2]
  lunatest.assert_equal("readMe", readme.name)
  lunatest.assert_equal(0, #readme.classes, "a parent has no class of its own")
  local kids = readme.children
  lunatest.assert_equal(4, #kids)
  lunatest.assert_equal("en,ja,pt,sp", table.concat({
    kids[1].name, kids[2].name, kids[3].name, kids[4].name,
  }, ","))
  lunatest.assert_equal("button", kids[1].classes[1])
  lunatest.assert_equal(0, #kids[3].classes, "pt has no class")
end

function M.test_find_addresses_a_child_by_path()
  local child = scene.find(NESTED, "readMe/en")
  lunatest.assert_not_nil(child)
  lunatest.assert_equal("en", child.name)
  lunatest.assert_equal("readMe/en", child.path)
  lunatest.assert_equal("readMe", child.parent)
  lunatest.assert_equal("button", child.classes[1])

  local parent = scene.find(NESTED, "readMe")
  lunatest.assert_not_nil(parent)
  lunatest.assert_equal(4, #parent.children)

  lunatest.assert_nil(scene.find(NESTED, "readMe/nope"))
  lunatest.assert_nil(scene.find(NESTED, "en"), "a bare child name is not an address")
end

function M.test_insert_child_creates_the_list()
  local base = "local sceneName = ...\nlocal scene = { components = { layers = { { bg={} } } } }\n"
  local out = scene.insert_child(base, "bg", "en", { "button" })
  lunatest.assert_not_nil(out)
  local entries = scene.parse(out)
  lunatest.assert_equal(1, #entries)
  lunatest.assert_equal("en", entries[1].children[1].name)
  lunatest.assert_equal("button", entries[1].children[1].classes[1])
  lunatest.assert_true(compiles(out), "a created parent does not compile")
end

function M.test_insert_child_appends_to_the_list()
  local base = "local sceneName = ...\nlocal scene = { components = { layers = { { bg={} } } } }\n"
  local one = scene.insert_child(base, "bg", "en", { "button" })
  local two = scene.insert_child(one, "bg", "ja", {})
  local children = children_of(scene.parse(two), "bg")
  lunatest.assert_equal("en,ja", table.concat({ children[1].name, children[2].name }, ","))
  lunatest.assert_equal("button", children[1].classes[1])
  lunatest.assert_true(compiles(two), "an appended child does not compile")
end

function M.test_insert_child_into_the_reference_parent()
  local out = scene.insert_child(NESTED, "readMe", "sp2", { "button" })
  lunatest.assert_not_nil(out)
  local kids = children_of(scene.parse(out), "readMe")
  lunatest.assert_equal(5, #kids)
  lunatest.assert_equal("sp2", kids[5].name)
  lunatest.assert_true(compiles(out), "the reference parent does not compile after an insert")
end

function M.test_insert_child_rejects_a_duplicate_and_a_classed_parent()
  local _, dup = scene.insert_child(NESTED, "readMe", "en", {})
  lunatest.assert_match("already in the scene", dup)

  local flat = "local sceneName = ...\nlocal scene = { components = { layers = { { bg={ class={ \"blink\" } } } } } }\n"
  local out, reason = scene.insert_child(flat, "bg", "en", {})
  lunatest.assert_nil(out)
  lunatest.assert_match("has a class", reason)
end

function M.test_remove_drops_one_child()
  local out = scene.remove(NESTED, "readMe/en")
  local kids = children_of(scene.parse(out), "readMe")
  lunatest.assert_equal(3, #kids)
  lunatest.assert_equal("ja", kids[1].name)
  lunatest.assert_true(compiles(out), "removing a child broke the scene")
end

function M.test_remove_drops_the_whole_parent()
  local out = scene.remove(NESTED, "readMe")
  lunatest.assert_equal(1, #scene.parse(out))
  lunatest.assert_equal("kwkcover", scene.parse(out)[1].name)
  lunatest.assert_true(compiles(out))
end

function M.test_set_classes_on_a_child()
  local out = scene.set_classes(NESTED, "readMe/en", { "blink" })
  local child = scene.find(out, "readMe/en")
  lunatest.assert_equal("blink", child.classes[1])
  lunatest.assert_true(compiles(out))
end

-- ---------------------------------------------------------------------------
-- the `kwik layer` commands
-- ---------------------------------------------------------------------------

local PAGE_X = S.REF
  .. "/Solar2D/lua_modules/kwiksher/resources/template/components/pageX"

local function pagex()
  return S.root .. "/Solar2D/lua_modules/kwiksher/resources/template/components/pageX"
end

-- the shared build copies only `shape/`; the nested index stub and the
-- `button` class templates are added here (the reference checkout is the dep)
local function need_layer_template()
  S.need()
  if kwik.fs.is_dir(PAGE_X .. "/layer") then
    kwik.fs.copy_tree(PAGE_X .. "/layer", pagex() .. "/layer")
  end
end

local function need_classes()
  S.need()
  if not kwik.fs.is_dir(PAGE_X .. "/interaction") then
    lunatest.skip("interaction class templates not found: " .. PAGE_X)
  end
  kwik.fs.copy_tree(PAGE_X .. "/interaction", pagex() .. "/interaction")
end

-- capture(argv) -> code, decoded JSON (the command prints it)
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

local function remove(name)
  return S.run({ "layer", "remove", name, "--book", S.BOOK, "--pages", S.PAGE,
    "--project", S.root })
end

function M.test_cli_add_under_a_parent()
  S.reset()
  need_layer_template()
  lunatest.assert_equal(0, S.add("en", "--parent", "bg"))

  lunatest.assert_true(S.exists(S.layers_dir() .. "/bg/en.lua"), "bg/en.lua")
  lunatest.assert_true(S.exists(S.layers_dir() .. "/bg/index.lua"), "the parent's index stub")
  lunatest.assert_match('name%s*=%s*"bg/en"', S.read(S.layers_dir() .. "/bg/en.lua"))

  local src = S.read(S.scene_path())
  local entries = scene.parse(src)
  lunatest.assert_equal(1, #entries)
  lunatest.assert_equal("bg", entries[1].name)
  lunatest.assert_equal("en", entries[1].children[1].name)
  lunatest.assert_true(loadstring(src) ~= nil, "the scene does not compile")
end

function M.test_cli_add_appends_a_second_child()
  S.reset()
  S.add("en", "--parent", "bg")
  S.add("ja", "--parent", "bg")
  local kids = scene.find(S.read(S.scene_path()), "bg").children
  lunatest.assert_equal("en,ja", table.concat({ kids[1].name, kids[2].name }, ","))
  lunatest.assert_true(loadstring(S.read(S.scene_path())) ~= nil)
end

function M.test_cli_add_a_class_carries_the_full_path_target()
  S.reset()
  need_classes()
  lunatest.assert_equal(0, S.add("en", "--parent", "bg", "--class", "button"))
  local class = S.read(S.layers_dir() .. "/bg/en_button.lua")
  lunatest.assert_match('name%s*=%s*"bg/en_button"', class)
  lunatest.assert_match('target%s*=%s*"bg/en"', class)
end

function M.test_cli_add_rejects_a_missing_parent_and_a_duplicate()
  S.reset()
  lunatest.assert_equal(3, S.add("en", "--parent", "nope"))
  lunatest.assert_equal(0, S.add("en", "--parent", "bg"))
  lunatest.assert_equal(3, S.add("en", "--parent", "bg"))
  lunatest.assert_equal(0, S.add("en", "--parent", "bg", "--force"))
end

function M.test_cli_list_shows_the_nested_path()
  S.reset()
  S.add("en", "--parent", "bg")
  local code, obj = capture({ "layer", "--book", S.BOOK, "--project", S.root, "--json" })
  lunatest.assert_equal(0, code)
  local names = {}
  for _, l in ipairs(obj.pages[1].layers) do
    names[#names + 1] = l.name
  end
  lunatest.assert_equal("bg,bg/en", table.concat(names, ","))
end

function M.test_cli_set_and_get_a_child()
  S.reset()
  S.add("en", "--parent", "bg")
  lunatest.assert_equal(0, S.run({ "layer", "set", "bg/en", "width=200",
    "--book", S.BOOK, "--pages", S.PAGE, "--project", S.root }))
  lunatest.assert_true(S.exists(S.layers_dir() .. "/bg/en_properties.lua"),
    "the child's properties file")
  lunatest.assert_equal(0, S.run({ "layer", "get", "bg/en",
    "--book", S.BOOK, "--pages", S.PAGE, "--project", S.root }))
end

function M.test_cli_diff_sees_a_child()
  S.reset()
  S.add("en", "--parent", "bg")
  local code, obj = capture({ "layer", "diff", "bg/en", "--against", S.root, "--json",
    "--book", S.BOOK, "--pages", S.PAGE, "--project", S.root })
  lunatest.assert_equal(0, code)
  local by_kind = {}
  for _, f in ipairs(obj.pages[1].files) do
    by_kind[f.kind] = f.status
  end
  lunatest.assert_equal("identical", by_kind.code)
end

function M.test_cli_remove_a_child_then_the_parent()
  S.reset()
  S.add("en", "--parent", "bg")
  S.add("ja", "--parent", "bg")

  lunatest.assert_equal(0, remove("bg/en"))
  lunatest.assert_true(not S.exists(S.layers_dir() .. "/bg/en.lua"), "the child's code is gone")
  lunatest.assert_true(S.exists(S.layers_dir() .. "/bg/ja.lua"), "the sibling stays")
  lunatest.assert_equal("ja", scene.find(S.read(S.scene_path()), "bg/ja").name)

  lunatest.assert_equal(0, remove("bg"))
  lunatest.assert_true(not S.exists(S.layers_dir() .. "/bg"), "the parent's directory is gone")
  lunatest.assert_equal(0, #scene.parse(S.read(S.scene_path())))
end

return M
