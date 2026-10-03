local S = require("ref_lingualSample_support")
local M = {}

M.props = {}

local t1 = [[
kwik page add lingualSample page1 --force --no-layer --project $PROJECT
kwik layer add kwkcover --book lingualSample --pages page1 --project $PROJECT --image --dummy-size 1920x2691 --x 960 --y -65.5
kwik layer add kwkwitch --book lingualSample --pages page1 --project $PROJECT --image --dummy-size 211x304 --x 1344.5 --y 589
kwik layer add readMe --book lingualSample --pages page1 --project $PROJECT --shape new_rectangle
kwik layer add en --book lingualSample --pages page1 --project $PROJECT --image --dummy-size 410x132 --x 505 --y 564 --parent readMe
kwik layer add ja --book lingualSample --pages page1 --project $PROJECT --image --dummy-size 410x136 --x 949 --y 749 --parent readMe
kwik layer add pt --book lingualSample --pages page1 --project $PROJECT --image --dummy-size 404x159 --x 508 --y 732.5 --parent readMe
kwik layer add sp --book lingualSample --pages page1 --project $PROJECT --image --dummy-size 409x132 --x 933.5 --y 564 --parent readMe
kwik layer add Candice --book lingualSample --pages page1 --project $PROJECT --image --dummy-size 942x217 --x 771 --y 353.5
kwik layer add langTxt --book lingualSample --pages page1 --project $PROJECT --image --dummy-size 65x48 --x 691.5 --y 897
]]

local t2

S.page_tests(M, "page1", t1)

return M
