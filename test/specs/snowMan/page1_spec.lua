local S = require("ref_snowMan_support")
local M = {}

M.props = { autoPlay = true, backgroundRectAlpha = 0.4, delay = 0, fadeDuration = 1000, langClassDelegate = false, speakerIcon = true, wordTouch = false }

local t1 = [[
kwik page add snowMan page1 --force --no-layer --project $PROJECT
kwik layer add Layer_1 --book snowMan --pages page1 --project $PROJECT --image --dummy-size 2776x1440 --x 960 --y 640
kwik layer add tree --book snowMan --pages page1 --project $PROJECT --image --dummy-size 527x468 --x 263.5 --y 761
kwik layer add tree2 --book snowMan --pages page1 --project $PROJECT --image --dummy-size 527x468 --x 724.5 --y 704
kwik layer add tree1 --book snowMan --pages page1 --project $PROJECT --image --dummy-size 529x468 --x 461.5 --y 831
kwik layer add tree3 --book snowMan --pages page1 --project $PROJECT --image --dummy-size 527x468 --x 1022.5 --y 789
kwik layer add tree4 --book snowMan --pages page1 --project $PROJECT --image --dummy-size 527x468 --x 726.5 --y 876
kwik layer add mytext --book snowMan --pages page1 --project $PROJECT --image --dummy-size 1192x137 --x 724 --y 231.5 --color #000000 --class sync
kwik layer add ground --book snowMan --pages page1 --project $PROJECT --image --dummy-size 2776x510 --x 960 --y 1105
kwik layer add snowFlake --book snowMan --pages page1 --project $PROJECT --image --dummy-size 51x44 --x 1450.5 --y 106
kwik layer add snowman --book snowMan --pages page1 --project $PROJECT --image --dummy-size 404x492 --x 1636 --y 1004 --class tremble
kwik layer add hat --book snowMan --pages page1 --project $PROJECT --image --dummy-size 251x192 --x 1644.5 --y 736 --class path
]]

local t2 = [[
kwik layer set mytext --book snowMan --pages page1 --class sync --project $PROJECT $PROPS
]]

S.page_tests(M, "page1", t1, t2)

return M
