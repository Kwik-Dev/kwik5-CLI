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
# The page's commands come first: `layer add --class button --action` binds a
# class's M.actions to a command, and the CLI refuses a binding that does not
# name a page command (SPEC.md §19.9).
kwik command add actEn --book interaction --pages button --project $PROJECT --from $KWIK_SAMPLE_BOOKS/Solar2D/App/interaction/commands/button/actEn.lua
kwik command add actJp --book interaction --pages button --project $PROJECT --from $KWIK_SAMPLE_BOOKS/Solar2D/App/interaction/commands/button/actJp.lua
kwik command add actWitch --book interaction --pages button --project $PROJECT --from $KWIK_SAMPLE_BOOKS/Solar2D/App/interaction/commands/button/actWitch.lua
kwik layer add kwkcover --book interaction --pages button --project $PROJECT --image $GEOM --dummy-color '#202020ff'
kwik layer add kwkwitch --book interaction --pages button --project $PROJECT --image $GEOM --dummy-color '#ffffffff' --class button --action onTap=actWitch
kwik layer add kwkmask --book interaction --pages button --project $PROJECT --image $GEOM --dummy-color '#00c000ff'
# `readMe` is a nested group: a parent whose `en`/`ja`/`pt`/`sp` children carry
# their own geometry and classes (SPEC.md §26). The parent is a plain stand-in;
# `en`/`ja` bind the language commands, `pt`/`sp` have no class.
kwik layer add readMe --book interaction --pages button --project $PROJECT --image $GEOM --dummy-color '#ff8000ff'
kwik layer add en --parent readMe --book interaction --pages button --project $PROJECT --image $GEOM --dummy-color '#ff8000ff' --class button --action onTap=actEn
kwik layer add ja --parent readMe --book interaction --pages button --project $PROJECT --image $GEOM --dummy-color '#ff8000ff' --class button --action onTap=actJp
kwik layer add pt --parent readMe --book interaction --pages button --project $PROJECT --image $GEOM --dummy-color '#ff8000ff'
kwik layer add sp --parent readMe --book interaction --pages button --project $PROJECT --image $GEOM --dummy-color '#ff8000ff'
kwik layer add Candice --book interaction --pages button --project $PROJECT --image $GEOM --dummy-color '#3050a080'
kwik layer add langTxt --book interaction --pages button --project $PROJECT --image $GEOM --dummy-color '#ffff00ff'
kwik layer add over --book interaction --pages button --project $PROJECT --image $GEOM --dummy-color '#ff00ffff'
]]

local t2 = [[
kwik command set actEn --book interaction --pages button --project $PROJECT --actions '$PROPS'
]]

S.page_tests(M, "button", t1, t2)

return M
