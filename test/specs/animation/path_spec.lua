--- path_spec.lua
-- One page of the reproduced animation book: `path`.
--
-- Reproduced with (test_reproducing_command prints this command and checks its
-- parameters against the reference scene):
--
-- kwik page add animation path --force --project <project> \
--   --layer $KWIK_SAMPLE_BOOKS/Solar2D/App/animation/components/path/layers/SnowFlake.lua \
--   --layer $KWIK_SAMPLE_BOOKS/Solar2D/App/animation/components/path/layers/star.lua --class path
--
-- The shared machinery — reading the reference, building the book once, and the
-- assertions — is in animation_support.lua.

local S = require("animation_support")
local M = {}

S.page_tests(M, "path")

return M
