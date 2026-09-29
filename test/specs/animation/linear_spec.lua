--- linear_spec.lua
-- The reference page `linear`, reproduced by the CLI with the raw commands below.
--
-- Copy the blocks into a shell with PROJECT set to a kwik project to reproduce
-- the page by hand: the first creates it, the second modifies the class with
-- `kwik layer set --class`. The suite runs exactly these commands, asserts that
-- `kwik layer list` on the built project is identical to `kwik layer` on the
-- reference checkout (test_layer_list_matches_the_reference), prints each
-- class's `M.properties`, and checks the modification landed.
--
-- `linear` is the one page whose scene declares a command, `eventPlay`, and it
-- also shows a nested `layerOptions` in `M.props`. `$PROPS` is expanded from
-- `M.props` before the command runs (nested keys flatten with dots), so the
-- block the suite prints carries the concrete arguments.

local S = require("animation_support")
local M = {}

-- the properties this spec sets, as data (see animation_support.lua `$PROPS`)
M.props = {
  duration = 1500,
  loop = 2,
  layerOptions = { deltaX = 40 },
}

local t1 = [[
kwik page add animation linear --force --no-layer --project $PROJECT --command eventPlay
kwik layer add bg --book animation --pages linear --project $PROJECT --shape new_rectangle --size s --x 960 --y 640 --color #ffffff
kwik layer add rect_0 --book animation --pages linear --project $PROJECT --shape new_rectangle --class linear --size ss --x 424 --y 272.5 --color red
kwik layer add ellipse_0 --book animation --pages linear --project $PROJECT --shape new_ellipse --class linear --size ss --x 800 --y 272 --color blue
]]

local t2 = [[
kwik layer set rect_0 --book animation --pages linear --class linear --project $PROJECT $PROPS
kwik layer set ellipse_0 --book animation --pages linear --class linear --project $PROJECT easing=inOutQuad
]]

S.page_tests(M, "linear", t1, t2)

return M
