local S = require("ref_lingualSample_support")
local M = {}

M.props = {}

local t1 = [[
kwik page add lingualSample page4 --force --no-layer --project $PROJECT
kwik layer add kwkcover --book lingualSample --pages page4 --project $PROJECT --image --dummy-size 1920x2691 --x 960 --y -65.5
kwik layer add roof --book lingualSample --pages page4 --project $PROJECT --image --dummy-size 1164x847 --x 1156 --y 1380.5
kwik layer add namekwik --book lingualSample --pages page4 --project $PROJECT --shape new_rectangle
kwik layer add en --book lingualSample --pages page4 --project $PROJECT --image --dummy-size 661x89 --x 1143.5 --y 623.5 --parent namekwik
kwik layer add ja --book lingualSample --pages page4 --project $PROJECT --shape new_rectangle --parent namekwik
kwik layer add iamcat --book lingualSample --pages page4 --project $PROJECT --shape new_rectangle
kwik layer add en --book lingualSample --pages page4 --project $PROJECT --image --dummy-size 382x65 --x 520 --y 400.5 --parent iamcat
kwik layer add ja --book lingualSample --pages page4 --project $PROJECT --shape new_rectangle --parent iamcat
kwik layer add cat --book lingualSample --pages page4 --project $PROJECT --image --dummy-size 336x185 --x 1104 --y 877.5
]]

local t2

S.page_tests(M, "page4", t1)

return M
