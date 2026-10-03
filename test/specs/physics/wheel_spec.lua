local S = require("ref_physics_support")
local M = {}

M.props = { isFixedRotation = true, isSensor = false }

local t1 = [[
kwik page add physics wheel --force --no-layer --project $PROJECT
kwik layer add bg --book physics --pages wheel --project $PROJECT --shape new_rectangle --size 480x320 --x 0 --y 0 --color #ffffff
kwik layer add rect_0 --book physics --pages wheel --project $PROJECT --shape new_rectangle --size 150x50 --x -75 --y -20 --color #68cccc --class body
kwik layer add ellipse_0 --book physics --pages wheel --project $PROJECT --shape new_ellipse --size 60x60 --x 1120 --y 960 --color #00ffff --class body
kwik layer add ellipse_1 --book physics --pages wheel --project $PROJECT --shape new_ellipse --size 60x60 --x 800 --y 960 --color #00ffff --class body
]]

local t2 = [[
kwik layer set rect_0 --book physics --pages wheel --class body --project $PROJECT $PROPS
]]

S.page_tests(M, "wheel", t1, t2)

return M
