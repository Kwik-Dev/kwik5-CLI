--- flags_spec.lua
-- `page add` flag behaviour, exercised against the built animation book:
-- `--class` without `--layer`, a missing class sibling, and `--select`.
--
-- The shared build is animation_support.lua; see blink_spec.lua for the
-- layer/class command a page is created with.

local S = require("animation_support")
local M = {}

S.flags_tests(M)

return M
