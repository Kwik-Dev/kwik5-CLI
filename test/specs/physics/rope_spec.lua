local S = require("ref_physics_support")
local M = {}

M.props = { bounce = 1, density = 1, friction = 1, gravityScale = 1, isSensor = true }

local t1 = [[
kwik page add physics rope --force --no-layer --project $PROJECT
kwik layer add bg --book physics --pages rope --project $PROJECT --shape new_rectangle --size 480x320 --x 0 --y 0 --color #ffffff
kwik layer add rect_0 --book physics --pages rope --project $PROJECT --shape new_rectangle --size 50x50 --x -100 --y -21 --color #68cccc --class body
kwik layer add rect_1 --book physics --pages rope --project $PROJECT --shape new_rectangle --size 50x50 --x 50 --y -46 --color #cccccc --class body
]]

local t2 = [[
kwik layer set rect_0 --book physics --pages rope --class body --project $PROJECT $PROPS
]]

S.page_tests(M, "rope", t1, t2)

return M
