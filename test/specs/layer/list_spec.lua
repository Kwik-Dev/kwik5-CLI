--- list_spec.lua
-- `kwik layer` — the read half of layer CRUD.

local S = require("layer_support")
local M = {}

S.suite(M)

function M.test_lists_the_layers_of_a_page_in_scene_order()
  S.reset()
  lunatest.assert_equal(0, S.add("star"))
  lunatest.assert_equal(0, S.add("moon"))

  lunatest.assert_equal("bg,star,moon", S.scene_names())
  local cmd = require("lib.scene")
  local names = {}
  for _, e in ipairs(cmd.parse(S.read(S.scene_path())) or {}) do
    names[#names + 1] = e.name
  end
  lunatest.assert_equal("bg,star,moon", table.concat(names, ","))
end

function M.test_json_reports_layers_and_classes()
  S.reset()
  lunatest.assert_equal(0, S.add("star"))
  -- a class on the scene, as the editor or `page add --class` leaves it
  local scene = require("lib.scene")
  S.write(S.scene_path(), scene.set_classes(S.read(S.scene_path()), "star", { "button" }))

  local out = {}
  local real_print = print
  print = function(s) out[#out + 1] = s end
  local code = S.list()
  print = real_print

  lunatest.assert_equal(0, code)
  local payload = kwik.json_decode(table.concat(out, "\n"))
  lunatest.assert_equal("anim", payload.book)
  local layers = payload.pages[1].layers
  lunatest.assert_equal("bg", layers[1].name)
  lunatest.assert_equal("star", layers[2].name)
  lunatest.assert_equal("button", layers[2].classes[1])
end

function M.test_refuses_a_scene_with_no_layers_list()
  S.reset()
  S.write(S.scene_path(), "local sceneName = ...\nreturn {}\n")
  lunatest.assert_equal(3, S.run({ "layer", "--book", S.BOOK, "--project", S.root }))
end

function M.test_ambiguous_book_without_a_flag_is_exit_3()
  S.reset()
  -- a second book, and no env.book, makes the book ambiguous
  S.write(S.root .. "/Solar2D/App/other/index.lua", 'local scenes = {\n}\nreturn scenes\n')
  S.write(S.root .. "/Solar2D/main.lua", 'local env = require("env")\nenv.book = ""\nenv.page = ""\n')
  lunatest.assert_equal(3, S.run({ "layer", "--project", S.root }))
end

return M
