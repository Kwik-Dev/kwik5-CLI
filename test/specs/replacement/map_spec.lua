local S = require("ref_replacement_support")
local M = {}

M.props = { isScrollEnabled = true, isZoomEnabled = true, enabled = true }

local t1 = [[
kwik page add replacement map --force --no-layer --project $PROJECT
kwik layer add bg --book replacement --pages map --project $PROJECT --shape new_rectangle --size 480x320 --x 0 --y 0 --color #ffffff
kwik layer add rect_0 --book replacement --pages map --project $PROJECT --shape new_rectangle --size 300x200 --x 424 --y 272.5 --color #cccccc --class map
kwik layer add ellipse_0 --book replacement --pages map --project $PROJECT --shape new_ellipse --size 67x67 --x 800 --y 272 --color #cccccc
]]

local t2 = [[
kwik layer set rect_0 --book replacement --pages map --class map --project $PROJECT $PROPS
]]

S.page_tests(M, "map", t1, t2)

return M
