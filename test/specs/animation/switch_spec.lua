--- switch_spec.lua
-- The reference page `switch`, reproduced by the CLI with the raw commands below.
--
-- Copy the blocks into a shell with PROJECT set to a kwik project to reproduce
-- the page by hand: the first creates it, the second modifies the class with
-- `kwik layer set --class`. The suite runs exactly these commands, asserts that
-- `kwik layer list` on the built project is identical to `kwik layer` on the
-- reference checkout (test_layer_list_matches_the_reference), prints each
-- class's `M.properties`, and checks the modification landed.
--
-- The second block names the properties as `$PROPS`, expanded from `M.props`.

local S = require("animation_support")
local M = {}

M.props = {
  duration = 250,
  loop = 1,
  -- the switch animates `rect_0` onto another layer; without it the runtime
  -- indexes `sceneGroup[nil]`. The reference page switches to `ellipse_0`.
  to = "ellipse_0",
}

local t1 = [[
kwik page add animation switch --force --no-layer --project $PROJECT
kwik layer add bg --book animation --pages switch --project $PROJECT --shape new_rectangle --size s --x 960 --y 640 --color #ffffff
kwik layer add rect_0 --book animation --pages switch --project $PROJECT --shape new_rectangle --class switch --size ss --x 424 --y 272.5 --color red
kwik layer add ellipse_0 --book animation --pages switch --project $PROJECT --shape new_ellipse --size ss --x 800 --y 272 --color blue
]]

local t2 = [[
kwik layer set rect_0 --book animation --pages switch --class switch --project $PROJECT $PROPS
]]

S.page_tests(M, "switch", t1, t2)

return M
