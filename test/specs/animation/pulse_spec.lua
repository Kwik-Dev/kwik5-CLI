--- pulse_spec.lua
-- One page of the reproduced animation book: `pulse`.
--
-- Reproduced with (test_reproducing_command prints this command and checks its
-- parameters against the reference scene):
--
-- kwik page add animation pulse --force --project <project> \
--   --layer $KWIK_SAMPLE_BOOKS/Solar2D/App/animation/components/pulse/layers/bg.lua \
--   --layer $KWIK_SAMPLE_BOOKS/Solar2D/App/animation/components/pulse/layers/rect_0.lua \
--   --layer $KWIK_SAMPLE_BOOKS/Solar2D/App/animation/components/pulse/layers/ellipse_0.lua --class pulse
--
-- The shared machinery — reading the reference, building the book once, and the
-- assertions — is in animation_support.lua.

local S = require("animation_support")
local M = {}

S.page_tests(M, "pulse")

return M
