--- shake_spec.lua
-- The reference page `shake`, reproduced from scratch. `t1` creates the page,
-- its layers (each from the plugin's `shape/` template) and classes (from the
-- plugin's defaults), then adds its action command. `t2` edits the command's
-- action list, with `$PROPS` expanded from `M.props`; the suite restores it.
--
-- `shakeAction` carries a real action list, so this page also exercises the
-- rendered `--actions-file` path. (`shake`'s scene names `shakeAction` twice;
-- the CLI's list is a set.)

local S = require("interaction_support")
local M = {}

M.props = {
  { command = "animation.play", params = { target = "rect_0" } },
}

local t1 = [[
kwik page add interaction shake --force --no-layer --project $PROJECT
kwik layer add bg --book interaction --pages shake --project $PROJECT --shape new_rectangle --size s --x 960 --y 640 --color #ffffff
kwik layer add rect_0 --book interaction --pages shake --project $PROJECT --shape new_rectangle --class tremble --size ss --x 424 --y 272.5 --color red
kwik layer add ellipse_0 --book interaction --pages shake --project $PROJECT --shape new_ellipse --class shake --size ss --x 800 --y 272 --color blue
kwik command add shakeAction --book interaction --pages shake --project $PROJECT --from $KWIK_SAMPLE_BOOKS/Solar2D/App/interaction/commands/shake/shakeAction.lua
]]

local t2 = [[
kwik command set shakeAction --book interaction --pages shake --project $PROJECT --actions '$PROPS'
]]

S.page_tests(M, "shake", t1, t2)

return M
