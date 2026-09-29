--- filter_spec.lua
-- The reference page `filter`, reproduced by the CLI with the raw commands below.
--
-- Copy the blocks into a shell with PROJECT set to a kwik project to reproduce
-- the page by hand: the first creates it, the second modifies the class with
-- `kwik layer set --class`. The suite runs exactly these commands, asserts that
-- `kwik layer list` on the built project is identical to `kwik layer` on the
-- reference checkout (test_layer_list_matches_the_reference), prints each
-- class's `M.properties`, and checks the modification landed.
--
-- The second block sets a property on each of the page's two classes: `$PROPS`
-- (expanded from `M.props`) for `rect_0`, and an inline key for `ellipse_0`.

local S = require("animation_support")
local M = {}

M.props = {
  duration = 400,
}

local t1 = [[
kwik page add animation filter --force --no-layer --project $PROJECT
kwik layer add bg --book animation --pages filter --project $PROJECT --shape new_rectangle
kwik layer add rect_0 --book animation --pages filter --project $PROJECT --shape new_rectangle --class filter
kwik layer add ellipse_0 --book animation --pages filter --project $PROJECT --shape new_ellipse --class filter
]]

local t2 = [[
kwik layer set rect_0 --book animation --pages filter --class filter --project $PROJECT $PROPS
kwik layer set ellipse_0 --book animation --pages filter --class filter --project $PROJECT autoPlay=false
]]

S.page_tests(M, "filter", t1, t2)

return M
