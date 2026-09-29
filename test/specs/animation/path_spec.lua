--- path_spec.lua
-- One page of the animation book, built **from scratch** by the CLI.
--
-- test_reproducing_command prints these commands and checks their parameters
-- against the reference scene:
--
-- kwik page add animation path --force --no-layer --project <project>
-- kwik layer add SnowFlake --book animation --pages path --project <project> --shape new_rectangle
-- kwik layer add star --book animation --pages path --project <project> --shape new_rectangle --class path
--
-- The page skeleton comes first (with its commands), then each layer is
-- generated from the plugin's own template for its kind, and each class from
-- the plugin's `defaults/<class>.lua` (SPEC.md §19.8.1: from scratch is the
-- default; importing an exported layer file is opt-in, see import_spec.lua).
--
-- The shared machinery is in animation_support.lua.

local S = require("animation_support")
local M = {}

S.page_tests(M, "path")

return M
