local S = require("ref_lingualSample_support")
local M = {}

M.props = {}

local t1 = [[
kwik page add lingualSample page2 --force --no-layer --project $PROJECT
kwik layer add kwkcover --book lingualSample --pages page2 --project $PROJECT --image --dummy-size 1920x2691 --x 960 --y -65.5
kwik layer add witch --book lingualSample --pages page2 --project $PROJECT --shape new_rectangle
kwik layer add pt --book lingualSample --pages page2 --project $PROJECT --image --dummy-size 180x258 --x 1278 --y 759 --parent witch
kwik layer add ja --book lingualSample --pages page2 --project $PROJECT --image --dummy-size 180x262 --x 982 --y 758 --parent witch
kwik layer add sp --book lingualSample --pages page2 --project $PROJECT --image --dummy-size 180x262 --x 1132 --y 758 --parent witch
kwik layer add en --book lingualSample --pages page2 --project $PROJECT --image --dummy-size 180x258 --x 1367 --y 524 --parent witch --class linear
kwik layer add fly --book lingualSample --pages page2 --project $PROJECT --shape new_rectangle
kwik layer add en --book lingualSample --pages page2 --project $PROJECT --image --dummy-size 177x68 --x 604.5 --y 717 --parent fly --class button
kwik layer add sp --book lingualSample --pages page2 --project $PROJECT --image --dummy-size 237x67 --x 634.5 --y 787.5 --parent fly
kwik layer add pt --book lingualSample --pages page2 --project $PROJECT --image --dummy-size 239x67 --x 633.5 --y 856.5 --parent fly
kwik layer add ja --book lingualSample --pages page2 --project $PROJECT --image --dummy-size 239x67 --x 633.5 --y 921.5 --parent fly
kwik layer add flyOver --book lingualSample --pages page2 --project $PROJECT --shape new_rectangle
kwik layer add en --book lingualSample --pages page2 --project $PROJECT --image --dummy-size 177x68 --x 604.5 --y 717 --parent flyOver
kwik layer add sp --book lingualSample --pages page2 --project $PROJECT --image --dummy-size 237x67 --x 634.5 --y 787.5 --parent flyOver
kwik layer add pt --book lingualSample --pages page2 --project $PROJECT --image --dummy-size 239x67 --x 634.5 --y 855.5 --parent flyOver
kwik layer add ja --book lingualSample --pages page2 --project $PROJECT --image --dummy-size 239x67 --x 634.5 --y 921.5 --parent flyOver
kwik layer add father --book lingualSample --pages page2 --project $PROJECT --shape new_rectangle
kwik layer add en --book lingualSample --pages page2 --project $PROJECT --image --dummy-size 551x76 --x 770.5 --y 492 --color #ffffff --parent father --class sync
kwik layer add sp --book lingualSample --pages page2 --project $PROJECT --image --dummy-size 629x73 --x 810.5 --y 417.5 --color #ffffff --parent father
kwik layer add pt --book lingualSample --pages page2 --project $PROJECT --image --dummy-size 506x58 --x 748 --y 333 --color #ffffff --parent father
kwik layer add ja --book lingualSample --pages page2 --project $PROJECT --image --dummy-size 767x75 --x 871.5 --y 253.5 --color #ffffff --parent father
]]

local t2

S.page_tests(M, "page2", t1)

return M
