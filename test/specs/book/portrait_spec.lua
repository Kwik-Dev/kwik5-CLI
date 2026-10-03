local S = require("ref_book_support")
local M = {}

M.props = { sheetContentWidth = 94, sheetContentHeight = 47, numFrames = 2, width = 47, height = 47 }

local t1 = [[
kwik page add book portrait --force --no-layer --project $PROJECT
kwik layer add bg --book book --pages portrait --project $PROJECT --image --dummy-size 1440x2776 --x 960 --y 640
kwik layer add copyright --book book --pages portrait --project $PROJECT --image --dummy-size 134x134 --x 387 --y -253
kwik layer add GroupA --book book --pages portrait --project $PROJECT --shape new_rectangle
kwik layer add SubA --book book --pages portrait --project $PROJECT --shape new_rectangle --parent GroupA --class linear
kwik layer add Ellipse --book book --pages portrait --project $PROJECT --image --dummy-size 200x203 --x 1500 --y 1498.5 --parent GroupA --class button
kwik layer add star --book book --pages portrait --project $PROJECT --image --dummy-size 175x184 --x 960.5 --y 640
kwik layer add tree --book book --pages portrait --project $PROJECT --image --dummy-size 183x224 --x 960.5 --y 192
kwik layer add hello --book book --pages portrait --project $PROJECT --image --dummy-size 921x164 --x 966.5 --y -223 --class sprite
]]

local t2 = [[
kwik layer set hello --book book --pages portrait --class sprite --project $PROJECT $PROPS
]]

S.page_tests(M, "portrait", t1, t2)

return M
