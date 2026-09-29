--- rotation_spec.lua
-- One page of the reproduced animation book: `rotation`.
--
-- Reproduced with (test_reproducing_command prints this command and checks its
-- parameters against the reference scene):
--
-- kwik page add animation rotation --force --project <project> \
--   --layer $KWIK_SAMPLE_BOOKS/Solar2D/App/animation/components/rotation/layers/bg.lua \
--   --layer $KWIK_SAMPLE_BOOKS/Solar2D/App/animation/components/rotation/layers/rect_0.lua --class rotation \
--   --layer $KWIK_SAMPLE_BOOKS/Solar2D/App/animation/components/rotation/layers/ellipse_0.lua
--
-- The shared machinery — reading the reference, building the book once, and the
-- assertions — is in animation_support.lua.

local S = require("animation_support")
local M = {}

S.page_tests(M, "rotation")

return M
