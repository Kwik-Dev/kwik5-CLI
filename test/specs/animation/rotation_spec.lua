--- rotation_spec.lua
-- One page of the reproduced animation book: `rotation`.
--
-- Reproduced with (test_reproducing_command prints these commands and checks
-- their parameters against the reference scene):
--
-- kwik page add animation rotation --force --no-layer --project <project>
-- kwik layer add bg \
--   --book animation --pages rotation --project <project> --layer $KWIK_SAMPLE_BOOKS/Solar2D/App/animation/components/rotation/layers/bg.lua
-- kwik layer add rect_0 \
--   --book animation --pages rotation --project <project> --layer $KWIK_SAMPLE_BOOKS/Solar2D/App/animation/components/rotation/layers/rect_0.lua@rotation
-- kwik layer add ellipse_0 \
--   --book animation --pages rotation --project <project> --layer $KWIK_SAMPLE_BOOKS/Solar2D/App/animation/components/rotation/layers/ellipse_0.lua
--
-- The page is created first — empty, with its commands — and each layer is then
-- added by copying the reference's own exported layer file and its class
-- siblings (`kwik layer add --layer …@class`, SPEC.md §19.6).
--
-- The shared machinery — reading the reference, building the book once, and the
-- assertions — is in animation_support.lua.

local S = require("animation_support")
local M = {}

S.page_tests(M, "rotation")

return M
