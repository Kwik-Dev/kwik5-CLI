--- scene_spec.lua
-- lib.scene directly: the layer list inside a `<page>.lua`, in both shapes.

local S = require("layer_support")
local scene = require("lib.scene")
local M = {}

-- lib.scene needs no project; it is pure text
local INLINE = [[local sceneName = ...
--
local scene = require('controller.scene').new(sceneName, {
    components = {
      layers = { { bg={} }, { rect_0 = { class= { "blink" } } } },
      audios = { }
    },
    commands = { }
})
return scene
]]

local EDITOR = [[local sceneName = ...
--
local model = {
  components = {
    layers = {
      {
        bg = {
        }
      },
      {
        rect_0 = {
          class={ "blink", "linear", }  }
      },
    },
    audios = {
    }
  },
}
local scene = require('controller.scene').new(sceneName, model)
return scene
]]

-- the reference books comment out an alternative class list *inside* the entry
-- (`-- class={ … }  }`), so its braces must not close the entry early
local COMMENTED = [[local sceneName = ...
--
local model = {
  components = {
    layers = {
      {
        bg = {
        }
      },
      {
        rect_0 = {
          class={ "linear" }  }
          -- class={ "linear","linear4center","button", }  }

      },
      {
        ellipse_0 = {
          class={ "linear" }  }
          -- class={ "linear","linear4copy","linear4test", }  }
      },
    },
    audios = {
    }
  },
}
local scene = require('controller.scene').new(sceneName, model)
return scene
]]

function M.test_parses_the_cli_shape()
  local entries = scene.parse(INLINE)
  lunatest.assert_equal(2, #entries)
  lunatest.assert_equal("bg", entries[1].name)
  lunatest.assert_equal("rect_0", entries[2].name)
  lunatest.assert_equal("blink", entries[2].classes[1])
end

function M.test_parses_the_editor_shape_including_comments()
  local entries = scene.parse(EDITOR)
  lunatest.assert_equal(2, #entries)
  lunatest.assert_equal("bg", entries[1].name)
  lunatest.assert_equal("blink,linear", table.concat(entries[2].classes, ","))
end

function M.test_commented_class_lists_do_not_unbalance_the_scan()
  local entries = scene.parse(COMMENTED)
  lunatest.assert_equal(3, #entries)
  lunatest.assert_equal("bg,rect_0,ellipse_0", table.concat({
    entries[1].name, entries[2].name, entries[3].name,
  }, ","))
  lunatest.assert_equal("linear", entries[2].classes[1])
  lunatest.assert_equal("linear", entries[3].classes[1])
end

function M.test_refuses_a_scene_with_no_layers_list()
  local entries, reason = scene.parse("local sceneName = ...\nreturn {}\n")
  lunatest.assert_nil(entries)
  lunatest.assert_match("no .layers", reason)
end

function M.test_inserts_into_the_cli_shape()
  local out = scene.insert(INLINE, "star", { "button" })
  local entries = scene.parse(out)
  lunatest.assert_equal("bg,rect_0,star", table.concat({
    entries[1].name, entries[2].name, entries[3].name,
  }, ","))
  lunatest.assert_equal("button", entries[3].classes[1])
  lunatest.assert_true(loadstring(out) ~= nil, "inserted scene does not compile")
end

function M.test_inserts_into_the_editor_shape()
  local out = scene.insert(EDITOR, "star", {})
  local entries = scene.parse(out)
  lunatest.assert_equal(3, #entries)
  lunatest.assert_equal("star", entries[3].name)
  lunatest.assert_true(loadstring(out) ~= nil, "inserted scene does not compile")
end

function M.test_inserts_into_an_empty_list()
  local empty = "local sceneName = ...\nlocal scene = { components = { layers = { } } }\n"
  local out = scene.insert(empty, "star", { "button" })
  local entries = scene.parse(out)
  lunatest.assert_equal(1, #entries)
  lunatest.assert_equal("star", entries[1].name)
  lunatest.assert_true(loadstring(out) ~= nil, "inserted scene does not compile")
end

function M.test_removes_first_middle_and_last()
  local out = scene.remove(INLINE, "bg")
  lunatest.assert_equal("rect_0", scene.parse(out)[1].name)
  lunatest.assert_true(loadstring(out) ~= nil)

  out = scene.remove(INLINE, "rect_0")
  lunatest.assert_equal("bg", scene.parse(out)[1].name)
  lunatest.assert_true(loadstring(out) ~= nil)

  out = scene.remove(EDITOR, "rect_0")
  lunatest.assert_equal(1, #scene.parse(out))
  lunatest.assert_true(loadstring(out) ~= nil)
end

function M.test_set_classes_attaches_and_detaches()
  local out = scene.set_classes(INLINE, "bg", { "button" })
  lunatest.assert_equal("button", scene.parse(out)[1].classes[1])
  lunatest.assert_true(loadstring(out) ~= nil)

  local detached = scene.set_classes(out, "bg", {})
  lunatest.assert_equal(0, #scene.parse(detached)[1].classes)
  lunatest.assert_true(loadstring(detached) ~= nil)
end

function M.test_set_classes_on_an_unknown_layer_is_reported()
  local out, reason = scene.set_classes(INLINE, "nope", { "button" })
  lunatest.assert_nil(out)
  lunatest.assert_match("no layer nope", reason)
end

return M
