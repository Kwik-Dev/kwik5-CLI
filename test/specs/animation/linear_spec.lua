--- linear_spec.lua
-- One page of the animation book, built **from scratch** by the CLI.
--
-- test_reproducing_command prints these commands and checks their parameters
-- against the reference scene:
--
-- kwik page add animation linear --force --no-layer --project <project> --command eventPlay
-- kwik layer add bg --book animation --pages linear --project <project> --shape new_rectangle
-- kwik layer add rect_0 --book animation --pages linear --project <project> --shape new_rectangle --class linear
-- kwik layer add ellipse_0 --book animation --pages linear --project <project> --shape new_ellipse --class linear
--
-- The page skeleton comes first (with its commands), then each layer is
-- generated from the plugin's own template for its kind, and each class from
-- the plugin's `defaults/<class>.lua` (SPEC.md §19.8.1: from scratch is the
-- default; importing an exported layer file is opt-in, see import_spec.lua).
--
-- The shared machinery is in animation_support.lua.

local S = require("animation_support")
local M = {}

S.page_tests(M, "linear")

return M
