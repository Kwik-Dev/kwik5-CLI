local S = require("ref_replacement_support")
local M = {}

M.props = { fontSize = 30, paddingX = 0, paddingY = -2 }

local t1 = [[
kwik page add replacement inputText --force --no-layer --project $PROJECT
kwik layer add bg --book replacement --pages inputText --project $PROJECT --shape new_rectangle --size 480x320 --x 0 --y 0 --color #ffffff
kwik layer add rect_0 --book replacement --pages inputText --project $PROJECT --shape new_rectangle --size 62x59 --x 424 --y 272.5 --color #cccccc --class inputtext
kwik layer add ellipse_0 --book replacement --pages inputText --project $PROJECT --shape new_ellipse --size 67x67 --x 800 --y 272 --color #cccccc --class dynamictext
]]

local t2 = [[
kwik layer set rect_0 --book replacement --pages inputText --class inputtext --project $PROJECT $PROPS
]]

S.page_tests(M, "inputText", t1, t2)

return M
