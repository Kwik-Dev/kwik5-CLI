local S = require("ref_shape_support")
local M = {}

M.props = {}

local t1 = [[
kwik page add shape text --force --no-layer --project $PROJECT
kwik layer add bg --book shape --pages text --project $PROJECT --shape new_rectangle --size 480x320 --x 0 --y 0 --color #ffffff
kwik layer add text_0 --book shape --pages text --project $PROJECT --shape new_text --size 88x52 --x 480.5 --y 299.5 --color #000000
]]

local t2

S.page_tests(M, "text", t1)

return M
