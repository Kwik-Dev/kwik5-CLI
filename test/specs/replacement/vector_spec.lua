local S = require("ref_replacement_support")
local M = {}

M.props = { isBackgroud = false }

local t1 = [[
kwik page add replacement vector --force --no-layer --project $PROJECT
kwik layer add bg --book replacement --pages vector --project $PROJECT --shape new_rectangle --size 480x320 --x 0 --y 0 --color #ffffff
kwik layer add rect_0 --book replacement --pages vector --project $PROJECT --shape new_rectangle --size 62x59 --x 424 --y 272.5 --color #cccccc --class vector
kwik layer add ellipse_0 --book replacement --pages vector --project $PROJECT --shape new_ellipse --size 67x67 --x 800 --y 272 --color #cccccc
]]

local t2 = [[
kwik layer set rect_0 --book replacement --pages vector --class vector --project $PROJECT $PROPS
]]

S.page_tests(M, "vector", t1, t2)

return M
