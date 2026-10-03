local S = require("ref_physics_support")
local M = {}

M.props = { bounce = 1, density = 1, friction = 1, gravityScale = 1, isSensor = true }

local t1 = [[
kwik page add physics friction --force --no-layer --project $PROJECT
kwik layer add bg --book physics --pages friction --project $PROJECT --shape new_rectangle --size 480x320 --x 0 --y 0 --color #ffffff
kwik layer add rect_0 --book physics --pages friction --project $PROJECT --shape new_rectangle --size 200x100 --x -100 --y 0 --color #68cccc --class body
kwik layer add rect_1 --book physics --pages friction --project $PROJECT --shape new_rectangle --size 50x50 --x -25 --y -50 --color #cccccc --class body
]]

local t2 = [[
kwik layer set rect_0 --book physics --pages friction --class body --project $PROJECT $PROPS
]]

S.page_tests(M, "friction", t1, t2)

return M
