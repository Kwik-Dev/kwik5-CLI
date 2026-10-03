local S = require("ref_book_support")
local M = {}

M.props = {}

local t1 = [[
kwik page add book landscape --force --no-layer --project $PROJECT
kwik layer add background --book book --pages landscape --project $PROJECT --image --dummy-size 2776x1440 --x 960 --y 640
kwik layer add bg --book book --pages landscape --project $PROJECT --image --dummy-size 1920x1280 --x 960 --y 640
kwik layer add copyright --book book --pages landscape --project $PROJECT --image --dummy-size 134x134 --x 67 --y 67
kwik layer add GroupA --book book --pages landscape --project $PROJECT --image --dummy-size 203x199 --x 1818.5 --y 1180.5
kwik layer add star --book book --pages landscape --project $PROJECT --image --dummy-size 184x175 --x 960 --y 640.5
kwik layer add hello --book book --pages landscape --project $PROJECT --image --dummy-size 922x164 --x 985 --y 97
]]

local t2

S.page_tests(M, "landscape", t1)

return M
