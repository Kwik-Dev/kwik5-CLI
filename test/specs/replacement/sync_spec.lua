local S = require("ref_replacement_support")
local M = {}

M.props = { autoPlay = true, fadeDuration = 1000, speakerIcon = true, wordTouch = true }

local t1 = [[
kwik page add replacement sync --force --no-layer --project $PROJECT
kwik layer add bg --book replacement --pages sync --project $PROJECT --image --dummy-size 1920x1282 --x 960 --y 641
kwik layer add ABC --book replacement --pages sync --project $PROJECT --image --dummy-size 348x107 --x 960 --y 640.5 --color #000000 --class sync
]]

local t2 = [[
kwik layer set ABC --book replacement --pages sync --class sync --project $PROJECT $PROPS
]]

S.page_tests(M, "sync", t1, t2)

return M
