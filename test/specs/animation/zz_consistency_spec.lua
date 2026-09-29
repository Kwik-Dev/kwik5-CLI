--- zz_consistency_spec.lua
-- Runs last in `test/specs/animation/` (the `zz_` prefix): after every other
-- animation spec has had its turn at the shared project, the whole book must
-- still match the reference.
--
-- The per-page checks live in each page's own suite, so a spec that runs later
-- can mutate a page that has already been checked — a scratch layer added to a
-- page whose suite has finished — and nothing looks at that page again. This is
-- the invariant that catches it. See `S.consistency_tests`.

local S = require("animation_support")
local M = {}

S.consistency_tests(M)

return M
