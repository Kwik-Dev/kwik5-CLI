local S = require("ref_replacement_support")
local M = {}

M.props = { sheetContentWidth = 376, sheetContentHeight = 188, numFrames = 8, width = 188, height = 188 }

local t1 = [[
kwik page add replacement sprite --force --no-layer --project $PROJECT
kwik layer add bg --book replacement --pages sprite --project $PROJECT --shape new_rectangle --size 480x320 --x 0 --y 0 --color #ffffff
kwik layer add rect_0 --book replacement --pages sprite --project $PROJECT --shape new_rectangle --size 62x59 --x 580 --y 272.5 --color #cccccc --class sprite
kwik layer add ellipse_0 --book replacement --pages sprite --project $PROJECT --shape new_ellipse --size 67x67 --x 380 --y 272 --color #cccccc --class sprite
]]

local t2 = [[
kwik layer set rect_0 --book replacement --pages sprite --class sprite --project $PROJECT $PROPS
]]

S.page_tests(M, "sprite", t1, t2)

return M
