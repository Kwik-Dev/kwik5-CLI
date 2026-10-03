local S = require("ref_replacement_support")
local M = {}

M.props = { paddingX = 0, paddingY = 4, fontSize = 24 }

local t1 = [[
kwik page add replacement dynamicText --force --no-layer --project $PROJECT
kwik layer add bg --book replacement --pages dynamicText --project $PROJECT --shape new_rectangle --size 480x320 --x 0 --y 0 --color #ffffff
kwik layer add rect_0 --book replacement --pages dynamicText --project $PROJECT --shape new_rectangle --size 62x59 --x 424 --y 272.5 --color #cccccc --class dynamictext
kwik layer add ellipse_0 --book replacement --pages dynamicText --project $PROJECT --shape new_ellipse --size 67x67 --x 800 --y 272 --color #cccccc
]]

local t2 = [[
kwik layer set rect_0 --book replacement --pages dynamicText --class dynamictext --project $PROJECT $PROPS
]]

S.page_tests(M, "dynamicText", t1, t2)

return M
