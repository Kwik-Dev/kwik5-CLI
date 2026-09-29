--- swipe_spec.lua
-- The reference page `swipe`, reproduced from scratch. `t1` creates the page,
-- its layers (each from the plugin's `shape/` template) and classes (from the
-- plugin's defaults), then adds its action command. `t2` edits the command's
-- action list, with `$PROPS` expanded from `M.props`; the suite restores it.

local S = require("interaction_support")
local M = {}

M.props = {
  { command = "animation.play", params = { target = "rect_0" } },
}

local t1 = [[
kwik page add interaction swipe --force --no-layer --project $PROJECT
kwik layer add bg --book interaction --pages swipe --project $PROJECT --shape new_rectangle --size s --x 960 --y 640 --color #ffffff
kwik layer add rect_0 --book interaction --pages swipe --project $PROJECT --shape new_rectangle --class swipe --size ss --x 424 --y 272.5 --color red
kwik layer add ellipse_0 --book interaction --pages swipe --project $PROJECT --shape new_ellipse --size ss --x 800 --y 272 --color blue
kwik command add swipeAction --book interaction --pages swipe --project $PROJECT --from $KWIK_SAMPLE_BOOKS/Solar2D/App/interaction/commands/swipe/swipeAction.lua
]]

local t2 = [[
kwik command set swipeAction --book interaction --pages swipe --project $PROJECT --actions '$PROPS'
]]

S.page_tests(M, "swipe", t1, t2)

return M
