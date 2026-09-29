--- properties_spec.lua
-- The `layer` book's `properties` page: a public CRUD recipe.
--
-- `t1` creates the page's layers from scratch (`bg`, `rect_0`, `ellipse_0`);
-- `t2` updates `rect_0`'s properties with `kwik layer set`, writing the durable
-- `rect_0_properties.lua` override (`$PROPS` expands from `M.props`); `t3` adds
-- a scratch layer and removes it again. The suite checks the layer structure
-- against the reference book.

local S = require("layer_support")
local M = {}

M.props = {
  x = 200,
  y = 300,
  width = 240,
  height = 160,
}

local t1 = [[
kwik page add layer properties --force --no-layer --project $PROJECT
kwik layer add bg --book layer --pages properties --project $PROJECT --shape new_rectangle --size s --x 960 --y 640 --color #ffffff
kwik layer add rect_0 --book layer --pages properties --project $PROJECT --shape new_rectangle --size ss --x 424 --y 272.5 --color red
kwik layer add ellipse_0 --book layer --pages properties --project $PROJECT --shape new_ellipse --size ss --x 800 --y 272 --color blue
]]

local t2 = [[
kwik layer set rect_0 --book layer --pages properties --project $PROJECT $PROPS
]]

local t3 = [[
kwik layer add scratch --book layer --pages properties --project $PROJECT --shape new_rectangle
kwik layer remove scratch --book layer --pages properties --project $PROJECT
]]

S.page_tests(M, "properties", t1, t2, t3)

return M
