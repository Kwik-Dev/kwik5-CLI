local S = require("ref_keyboard_support")
local M = {}

M.props = { offsetX = 0, offsetY = 4, fontSize = 24 }

local t1 = [[
kwik page add keyboard page1 --force --no-layer --project $PROJECT
kwik layer add Background --book keyboard --pages page1 --project $PROJECT --image --dummy-size 1920x1282 --x 960 --y 641
kwik layer add textodica --book keyboard --pages page1 --project $PROJECT --image --dummy-size 236x30 --x 1080 --y 921 --class dynamictext
kwik layer add Tip --book keyboard --pages page1 --project $PROJECT --image --dummy-size 87x57 --x 873.5 --y 928.5
kwik layer add Win --book keyboard --pages page1 --project $PROJECT --image --dummy-size 256x39 --x 944 --y 324.5
kwik layer add Computador --book keyboard --pages page1 --project $PROJECT --image --dummy-size 404x404 --x 954 --y 589
kwik layer add Clear --book keyboard --pages page1 --project $PROJECT --image --dummy-size 143x92 --x 1022.5 --y 716 --class button
kwik layer add OkDown --book keyboard --pages page1 --project $PROJECT --image --dummy-size 107x96 --x 864.5 --y 716
kwik layer add ok --book keyboard --pages page1 --project $PROJECT --image --dummy-size 107x96 --x 864.5 --y 716 --class button
kwik layer add N01 --book keyboard --pages page1 --project $PROJECT --image --dummy-size 72x74 --x 851 --y 602 --class button
kwik layer add N02 --book keyboard --pages page1 --project $PROJECT --image --dummy-size 72x74 --x 954 --y 602 --class button
kwik layer add N03 --book keyboard --pages page1 --project $PROJECT --image --dummy-size 72x74 --x 1057 --y 602 --class button
kwik layer add Texto --book keyboard --pages page1 --project $PROJECT --image --dummy-size 253x44 --x 943.5 --y 476 --class dynamictext
]]

local t2 = [[
kwik layer set textodica --book keyboard --pages page1 --class dynamictext --project $PROJECT $PROPS
]]

S.page_tests(M, "page1", t1, t2)

return M
