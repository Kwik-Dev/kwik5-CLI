local S = require("ref_replacement_support")
local M = {}

M.props = { autoPlay = true }

local t1 = [[
kwik page add replacement snowman --force --no-layer --project $PROJECT
kwik layer add bg --book replacement --pages snowman --project $PROJECT --image --dummy-size 1920x1282 --x 960 --y 641
kwik layer add tree --book replacement --pages snowman --project $PROJECT --image --dummy-size 281x281 --x 588.5 --y 712.5
kwik layer add tree2 --book replacement --pages snowman --project $PROJECT --image --dummy-size 281x281 --x 834.5 --y 678.5
kwik layer add tree1 --book replacement --pages snowman --project $PROJECT --image --dummy-size 282x281 --x 694 --y 754.5 --class particles
kwik layer add tree3 --book replacement --pages snowman --project $PROJECT --image --dummy-size 281x281 --x 993.5 --y 729.5
kwik layer add tree4 --book replacement --pages snowman --project $PROJECT --image --dummy-size 281x281 --x 835.5 --y 781.5
kwik layer add mytext --book replacement --pages snowman --project $PROJECT --image --dummy-size 636x82 --x 834 --y 395 --color #000000 --class sync
kwik layer add ground --book replacement --pages snowman --project $PROJECT --image --dummy-size 1920x460 --x 960 --y 1050
kwik layer add snowFlake --book replacement --pages snowman --project $PROJECT --image --dummy-size 51x48 --x 1450.5 --y 25 --class multiplier
kwik layer add snowman --book replacement --pages snowman --project $PROJECT --image --dummy-size 404x526 --x 1636 --y 985
kwik layer add hat --book replacement --pages snowman --project $PROJECT --image --dummy-size 251x205 --x 1644.5 --y 697.5
]]

local t2 = [[
kwik layer set tree1 --book replacement --pages snowman --class particles --project $PROJECT $PROPS
]]

S.page_tests(M, "snowman", t1, t2)

return M
