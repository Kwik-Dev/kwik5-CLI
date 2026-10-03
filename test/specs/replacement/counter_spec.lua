local S = require("ref_replacement_support")
local M = {}

M.props = { countValue = 10, fontSize = 30, paddingX = 2, paddingY = 0, autoPlay = true }

local t1 = [[
kwik page add replacement counter --force --no-layer --project $PROJECT
kwik layer add bg --book replacement --pages counter --project $PROJECT --shape new_rectangle --size 480x320 --x 0 --y 0 --color #ffffff
kwik layer add rect_0 --book replacement --pages counter --project $PROJECT --shape new_rectangle --size 62x59 --x 424 --y 272.5 --color #cccccc --class counter
kwik layer add ellipse_0 --book replacement --pages counter --project $PROJECT --shape new_ellipse --size 67x67 --x 800 --y 272 --color #cccccc
]]

local t2 = [[
kwik layer set rect_0 --book replacement --pages counter --class counter --project $PROJECT $PROPS
]]

S.page_tests(M, "counter", t1, t2)

return M
