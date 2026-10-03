local S = require("ref_asset_support")
local M = {}

M.props = {}

local t1 = [[
kwik page add asset particles --force --no-layer --project $PROJECT
kwik layer add bg --book asset --pages particles --project $PROJECT --shape new_rectangle --size 480x320 --x 0 --y 0 --color #ffffff
kwik layer add rect_0 --book asset --pages particles --project $PROJECT --shape new_rectangle --size 62x59 --x 424 --y 272.5 --color #cccccc
kwik layer add ellipse_0 --book asset --pages particles --project $PROJECT --shape new_ellipse --size 67x67 --x 800 --y 272 --color #cccccc
]]

local t2

S.page_tests(M, "particles", t1)

return M
