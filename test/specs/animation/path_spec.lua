--- path_spec.lua
-- The reference page `path`, reproduced by the CLI with the raw commands below.
--
-- Copy the blocks into a shell with PROJECT set to a kwik project to reproduce
-- the page by hand: the first creates it, the second modifies the class with
-- `kwik layer set --class`. The suite runs exactly these commands, asserts that
-- `kwik layer list` on the built project is identical to `kwik layer` on the
-- reference checkout (test_layer_list_matches_the_reference), prints each
-- class's `M.properties`, and checks the modification landed.
--
-- The second block names the properties as `$PROPS`, expanded from `M.props`.
-- The reference's `path` page has two layers and no `bg`.

local S = require("animation_support")
local M = {}

M.props = {
  duration = 800,
  loop = 3,
}

local t1 = [[
kwik page add animation path --force --no-layer --project $PROJECT
kwik layer add SnowFlake --book animation --pages path --project $PROJECT --shape new_rectangle --size ss --x 485 --y 327
kwik layer add star --book animation --pages path --project $PROJECT --shape new_rectangle --class path --size ss --x 500 --y 594.5
]]

local t2 = [[
kwik layer set star --book animation --pages path --class path --project $PROJECT $PROPS
]]

S.page_tests(M, "path", t1, t2)

return M
