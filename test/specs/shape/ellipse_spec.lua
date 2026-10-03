local S = require("ref_shape_support")
local M = {}

M.props = {}

local t1 = [[
kwik page add shape ellipse --force --no-layer --project $PROJECT
kwik layer add bg --book shape --pages ellipse --project $PROJECT --shape new_rectangle --size 480x320 --x 0 --y 0 --color #ffffff
kwik layer add ellipse_0 --book shape --pages ellipse --project $PROJECT --shape new_ellipse --size 60x60 --x 1006 --y 225 --color #00ffff
kwik layer add ellipse_1 --book shape --pages ellipse --project $PROJECT --shape new_ellipse --size 60x60 --x 410 --y 337 --color #00ffff
]]

local t2

S.page_tests(M, "ellipse", t1)

return M
