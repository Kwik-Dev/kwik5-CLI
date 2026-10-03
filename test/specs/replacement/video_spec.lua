local S = require("ref_replacement_support")
local M = {}

M.props = {}

local t1 = [[
kwik page add replacement video --force --no-layer --project $PROJECT
kwik layer add bg --book replacement --pages video --project $PROJECT --shape new_rectangle --size 480x320 --x 0 --y 0 --color #ffffff
kwik layer add rect_0 --book replacement --pages video --project $PROJECT --shape new_rectangle --size 362x259 --x 960 --y 640 --color #cccccc --class video
kwik layer add ellipse_0 --book replacement --pages video --project $PROJECT --shape new_ellipse --size 60x60 --x 240 --y 240 --color #cccccc --class video
]]

local t2

S.page_tests(M, "video", t1)

return M
