local S = require("ref_replacement_support")
local M = {}

M.props = { fontSize = 30, paddingY = -2 }

local t1 = [[
kwik page add replacement text --force --no-layer --project $PROJECT
kwik layer add bg --book replacement --pages text --project $PROJECT --image --dummy-size 1951x1280 --x 968.5 --y 640
kwik layer add article --book replacement --pages text --project $PROJECT --image --dummy-size 1266x1072 --x 1004 --y 619 --color #ffffff --class text
]]

local t2 = [[
kwik layer set article --book replacement --pages text --class text --project $PROJECT $PROPS
]]

S.page_tests(M, "text", t1, t2)

return M
