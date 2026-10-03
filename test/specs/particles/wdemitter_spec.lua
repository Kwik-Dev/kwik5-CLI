local S = require("ref_particles_support")
local M = {}

M.props = { autoPlay = true }

local t1 = [[
kwik page add particles wdemitter --force --no-layer --project $PROJECT
kwik layer add rect_0 --book particles --pages wdemitter --project $PROJECT --shape new_rectangle --size 62x59 --x 424 --y 272.5 --color #cccccc --class particles
]]

local t2 = [[
kwik layer set rect_0 --book particles --pages wdemitter --class particles --project $PROJECT $PROPS
]]

S.page_tests(M, "wdemitter", t1, t2)

return M
