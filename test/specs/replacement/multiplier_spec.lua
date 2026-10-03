local S = require("ref_replacement_support")
local M = {}

M.props = { alphaMax = 1, alphaMin = 0.1, autoPlay = true, enabledWind = true, enablePhysics = true, enableSeonsor = true, gravityY = -1, fixedDistance = false, interval = 0.1, fixedScaleMax = 0.8, fixedScaleMin = 0.1, numOfCopies = 50, playForever = true, rotationMax = 360, rotationMin = 0, weightMax = 30, weightMin = 1, windSpeed = 10, xEnd = 960, xSaleMax = 0.5, xScaleMin = 0.1, xStart = 0, yEnd = 590, ySaleMax = 0.5, yScaleMin = 0.1, yStart = 0 }

local t1 = [[
kwik page add replacement multiplier --force --no-layer --project $PROJECT
kwik layer add bg --book replacement --pages multiplier --project $PROJECT --shape new_rectangle --size 480x320 --x 0 --y 0 --color #ffffff
kwik layer add rect_0 --book replacement --pages multiplier --project $PROJECT --shape new_rectangle --size 62x59 --x 424 --y 272.5 --color #cccccc --class multiplier
kwik layer add ellipse_0 --book replacement --pages multiplier --project $PROJECT --shape new_ellipse --size 67x67 --x 800 --y 272 --color #cccccc
]]

local t2 = [[
kwik layer set rect_0 --book replacement --pages multiplier --class multiplier --project $PROJECT $PROPS
]]

S.page_tests(M, "multiplier", t1, t2)

return M
