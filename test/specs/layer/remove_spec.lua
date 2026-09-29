--- remove_spec.lua
-- `kwik layer remove` — the delete half of layer CRUD (SPEC.md §20.3).

local S = require("layer_support")
local M = {}

S.suite(M)

local function layer_file(name)
  return S.layers_dir() .. "/" .. name .. ".lua"
end

local function props(name)
  return S.layers_dir() .. "/" .. name .. "_properties.lua"
end

function M.test_removes_the_layer_file_and_the_scene_entry()
  S.reset()
  lunatest.assert_equal(0, S.add("star"))
  lunatest.assert_equal(0, S.run({
    "layer", "remove", "star", "--book", S.BOOK, "--pages", S.PAGE, "--project", S.root,
  }))

  lunatest.assert_false(S.exists(layer_file("star")))
  lunatest.assert_equal("bg", S.scene_names())
  -- and the scene still compiles
  lunatest.assert_true(loadfile(S.scene_path()) ~= nil, "scene no longer compiles")
end

function M.test_removes_the_properties_override_and_class_files()
  S.reset()
  S.add("star")
  S.run({ "layer", "set", "star", "--book", S.BOOK, "--pages", S.PAGE, "--project", S.root, "width=1" })
  S.write(S.layers_dir() .. "/star_button.lua", "local M = {}\nreturn M\n")

  lunatest.assert_equal(0, S.run({
    "layer", "remove", "star", "--book", S.BOOK, "--pages", S.PAGE, "--project", S.root,
  }))
  lunatest.assert_false(S.exists(props("star")))
  lunatest.assert_false(S.exists(S.layers_dir() .. "/star_button.lua"))
end

function M.test_class_removal_keeps_the_layer()
  S.reset()
  S.add("star")
  local scene = require("lib.scene")
  S.write(S.scene_path(), scene.set_classes(S.read(S.scene_path()), "star", { "button", "linear" }))
  S.write(S.layers_dir() .. "/star_button.lua", "local M = { class = \"button\" }\nreturn M\n")
  S.write(S.layers_dir() .. "/star_linear.lua", "local M = { class = \"linear\" }\nreturn M\n")

  lunatest.assert_equal(0, S.run({
    "layer", "remove", "star", "--class", "button", "--book", S.BOOK,
    "--pages", S.PAGE, "--project", S.root,
  }))

  lunatest.assert_true(S.exists(layer_file("star")), "the layer itself must stay")
  lunatest.assert_false(S.exists(S.layers_dir() .. "/star_button.lua"))

  local entries = scene.parse(S.read(S.scene_path()))
  local star
  for _, e in ipairs(entries) do
    if e.name == "star" then
      star = e
    end
  end
  lunatest.assert_equal("linear", table.concat(star.classes, ","))
end

function M.test_image_is_kept_by_default_and_deleted_with_images()
  S.reset()
  S.add("logo", "--image")
  lunatest.assert_equal(0, S.run({
    "layer", "remove", "logo", "--book", S.BOOK, "--pages", S.PAGE, "--project", S.root,
  }))
  lunatest.assert_true(S.exists(S.images_dir() .. "/logo.png"), "the image was kept")

  S.add("logo", "--image")
  lunatest.assert_equal(0, S.run({
    "layer", "remove", "logo", "--images", "--book", S.BOOK, "--pages", S.PAGE, "--project", S.root,
  }))
  lunatest.assert_false(S.exists(S.images_dir() .. "/logo.png"))
  lunatest.assert_false(S.exists(S.images_dir() .. "/logo@2x.png"))
end

function M.test_all_or_nothing_when_a_scene_is_unreadable()
  S.reset()
  S.add("star")
  -- a second page whose scene the CLI cannot read: nothing may be deleted
  S.write(S.app() .. "/page2.lua", "local sceneName = ...\nreturn {}\n")
  S.write(S.app() .. "/index.lua", 'local scenes = {\n  "page1",\n  "page2",\n}\nreturn scenes\n')

  lunatest.assert_equal(3, S.run({
    "layer", "remove", "star", "--book", S.BOOK, "--pages", "page1,page2", "--project", S.root,
  }))
  lunatest.assert_true(S.exists(layer_file("star")), "page1's layer was deleted anyway")
  lunatest.assert_equal("bg,star", S.scene_names())
end

function M.test_unknown_layer_is_exit_3()
  S.reset()
  lunatest.assert_equal(3, S.run({
    "layer", "remove", "nope", "--book", S.BOOK, "--pages", S.PAGE, "--project", S.root,
  }))
end

function M.test_dry_run_deletes_nothing()
  S.reset()
  S.add("star")
  lunatest.assert_equal(0, S.run({
    "layer", "remove", "star", "--book", S.BOOK, "--pages", S.PAGE, "--project", S.root, "--dry-run",
  }))
  lunatest.assert_true(S.exists(layer_file("star")))
  lunatest.assert_equal("bg,star", S.scene_names())
end

return M
