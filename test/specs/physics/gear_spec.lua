local S = require("ref_physics_support")
local M = {}

M.props = { bounce = 1, density = 1, friction = 1, gravityScale = 1, isSensor = true }

local t1 = [[
kwik page add physics gear --force --no-layer --project $PROJECT
kwik layer add bg --book physics --pages gear --project $PROJECT --shape new_rectangle --size 480x320 --x 0 --y 0 --color #ffffff
kwik layer add rect_0 --book physics --pages gear --project $PROJECT --shape new_rectangle --size 240x20 --x -80 --y -10 --color #68cccc --class body
kwik layer add rect_1 --book physics --pages gear --project $PROJECT --shape new_rectangle --size 20x120 --x 165 --y -60 --color #cccccc --class body
kwik layer add gearL --book physics --pages gear --project $PROJECT --shape new_ellipse --size 40x40 --color #cc00cc --class body
kwik layer add gearR --book physics --pages gear --project $PROJECT --shape new_ellipse --size 80x80 --color #cccccc --class body
]]

local t2 = [[
kwik layer set rect_0 --book physics --pages gear --class body --project $PROJECT $PROPS
]]

S.page_tests(M, "gear", t1, t2)

return M
