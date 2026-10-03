local S = require("ref_physics_support")
local M = {}

M.props = { bounce = 1, density = 10, friction = 1, gravityScale = 1, isSensor = false }

local t1 = [[
kwik page add physics pulley --force --no-layer --project $PROJECT
kwik layer add bg --book physics --pages pulley --project $PROJECT --shape new_rectangle --size 480x320 --x 0 --y 0 --color #ffffff
kwik layer add rect_0 --book physics --pages pulley --project $PROJECT --shape new_rectangle --size 70x70 --x -100 --y -21 --color #68cccc --class body
kwik layer add rect_1 --book physics --pages pulley --project $PROJECT --shape new_rectangle --size 50x50 --x 100 --y -46 --color #cccccc --class body
]]

local t2 = [[
kwik layer set rect_0 --book physics --pages pulley --class body --project $PROJECT $PROPS
]]

S.page_tests(M, "pulley", t1, t2)

return M
