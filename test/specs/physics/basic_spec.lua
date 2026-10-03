local S = require("ref_physics_support")
local M = {}

M.props = { bounce = 1, density = 1, friction = 1, gravityScale = 1, isFixedRotation = false, isSensor = false, radius = 0 }

local t1 = [[
kwik page add physics basic --force --no-layer --project $PROJECT
kwik layer add bg --book physics --pages basic --project $PROJECT --shape new_rectangle --size 480x320 --x 0 --y 0 --color #ffffff
kwik layer add rect_0 --book physics --pages basic --project $PROJECT --shape new_rectangle --size 62x59 --x 424 --y 272.5 --color #cccccc --class body,force
kwik layer add ellipse_0 --book physics --pages basic --project $PROJECT --shape new_ellipse --size 67x67 --x 800 --y 272 --color #cccccc --class body,collision
]]

local t2 = [[
kwik layer set rect_0 --book physics --pages basic --class body --project $PROJECT $PROPS
]]

S.page_tests(M, "basic", t1, t2)

return M
