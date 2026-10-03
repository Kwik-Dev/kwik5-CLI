local S = require("ref_shape_support")
local M = {}

M.props = {}

local t1 = [[
kwik page add shape rect --force --no-layer --project $PROJECT
kwik layer add bg --book shape --pages rect --project $PROJECT --shape new_rectangle --size 480x320 --x 0 --y 0 --color #ffffff
kwik layer add rect_0 --book shape --pages rect --project $PROJECT --shape new_rectangle --size 49x49 --x 527.5 --y 298.5 --color #cccccc
]]

local t2

S.page_tests(M, "rect", t1)

return M
