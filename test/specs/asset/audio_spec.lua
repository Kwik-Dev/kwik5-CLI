local S = require("ref_asset_support")
local M = {}

M.props = { btaps = 1 }

local t1 = [[
kwik page add asset audio --force --no-layer --project $PROJECT
kwik layer add bg --book asset --pages audio --project $PROJECT --shape new_rectangle --size 480x320 --x 0 --y 0 --color #ffffff
kwik layer add rect_0 --book asset --pages audio --project $PROJECT --shape new_rectangle --size 62x59 --x 424 --y 272.5 --color #cccccc --class button
kwik layer add ellipse_0 --book asset --pages audio --project $PROJECT --shape new_ellipse --size 67x67 --x 800 --y 272 --color #cccccc
]]

local t2 = [[
kwik layer set rect_0 --book asset --pages audio --class button --project $PROJECT $PROPS
]]

S.page_tests(M, "audio", t1, t2)

return M
