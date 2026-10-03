local S = require("ref_lingualSample_support")
local M = {}

M.props = {}

local t1 = [[
kwik page add lingualSample page3 --force --no-layer --project $PROJECT
kwik layer add kwkcover --book lingualSample --pages page3 --project $PROJECT --image --dummy-size 1920x2691 --x 960 --y -65.5
kwik layer add roof --book lingualSample --pages page3 --project $PROJECT --image --dummy-size 1164x847 --x 1156 --y 1380.5
kwik layer add cat --book lingualSample --pages page3 --project $PROJECT --image --dummy-size 336x185 --x 1104 --y 877.5
kwik layer add kwikTxt --book lingualSample --pages page3 --project $PROJECT --image --dummy-size 750x101 --x 1105 --y 587.5
kwik layer add catTxt --book lingualSample --pages page3 --project $PROJECT --image --dummy-size 432x74 --x 508 --y 309
]]

local t2

S.page_tests(M, "page3", t1)

return M
