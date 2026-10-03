local S = require("ref_snowMan_support")
local M = {}

M.props = { autoPlay = true, delay = 1000, duration = 2000, loop = 1, reverse = false, resetAtEnd = false, xSwipe = false, ySwipe = false, useLang = false }

local t1 = [[
kwik page add snowMan page2 --force --no-layer --project $PROJECT
kwik layer add Layer_1 --book snowMan --pages page2 --project $PROJECT --image --dummy-size 2776x1850 --x 960 --y 660
kwik layer add ground --book snowMan --pages page2 --project $PROJECT --image --dummy-size 2776x622 --x 960 --y 1085
kwik layer add snowman --book snowMan --pages page2 --project $PROJECT --image --dummy-size 370x492 --x 974 --y 434
kwik layer add hat --book snowMan --pages page2 --project $PROJECT --image --dummy-size 231x192 --x 981.5 --y 166 --class linear
]]

local t2 = [[
kwik layer set hat --book snowMan --pages page2 --class linear --project $PROJECT $PROPS
]]

S.page_tests(M, "page2", t1, t2)

return M
