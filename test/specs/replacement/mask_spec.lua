local S = require("ref_replacement_support")
local M = {}

M.props = {}

local t1 = [[
kwik page add replacement mask --force --no-layer --project $PROJECT
kwik layer add balloon --book replacement --pages mask --project $PROJECT --image --dummy-size 1280x1920 --x 960 --y 640 --class mask
kwik layer add circlemask --book replacement --pages mask --project $PROJECT --image --dummy-size 640x640 --x 960 --y 640
]]

local t2

S.page_tests(M, "mask", t1)

return M
