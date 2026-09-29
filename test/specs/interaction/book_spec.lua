--- book_spec.lua
-- Book-level checks for the reproduced interaction pages: the index lists the
-- action-command pages, every page exists, and each has its reference layers.
--
-- The shared build is interaction_support.lua; see <page>_spec.lua for the
-- per-page command assertions.

local S = require("interaction_support")
local M = {}

S.book_tests(M)

return M
