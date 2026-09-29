--- button_spec.lua
-- The reference page `button`, reproduced from scratch. `t1` creates the page,
-- its layers (each from the plugin's `shape/` template) and classes (from the
-- plugin's defaults), then adds its action commands. `t2` edits one command's
-- action list, with `$PROPS` expanded from `M.props`; the suite restores it.

local S = require("interaction_support")
local M = {}

M.props = {
  { command = "animation.play", params = { target = "kwkwitch" } },
}

local t1 = [[
kwik page add interaction button --force --no-layer --project $PROJECT
kwik layer add kwkcover --book interaction --pages button --project $PROJECT --shape new_rectangle --size ll
kwik layer add kwkwitch --book interaction --pages button --project $PROJECT --shape new_rectangle --class button --size ss
kwik layer add kwkmask --book interaction --pages button --project $PROJECT --shape new_rectangle --size ss
kwik layer add readMe --book interaction --pages button --project $PROJECT --shape new_rectangle --class button --size ss
kwik layer add Candice --book interaction --pages button --project $PROJECT --shape new_rectangle --size m
kwik layer add langTxt --book interaction --pages button --project $PROJECT --shape new_rectangle --size ss
kwik layer add over --book interaction --pages button --project $PROJECT --shape new_rectangle --size ss
kwik command add actEn --book interaction --pages button --project $PROJECT --from $KWIK_SAMPLE_BOOKS/Solar2D/App/interaction/commands/button/actEn.lua
kwik command add actJp --book interaction --pages button --project $PROJECT --from $KWIK_SAMPLE_BOOKS/Solar2D/App/interaction/commands/button/actJp.lua
kwik command add actWitch --book interaction --pages button --project $PROJECT --from $KWIK_SAMPLE_BOOKS/Solar2D/App/interaction/commands/button/actWitch.lua
]]

local t2 = [[
kwik command set actEn --book interaction --pages button --project $PROJECT --actions '$PROPS'
]]

S.page_tests(M, "button", t1, t2)

return M
