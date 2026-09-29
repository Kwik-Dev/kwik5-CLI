--- book_spec.lua
-- Book-level checks for the reproduced `layer` book: the index lists its pages,
-- every page exists, and each holds its reference layers.
--
-- The shared machinery is layer_support.lua; see <page>_spec.lua for the CRUD
-- recipe of a page.

local S = require("layer_support")
local M = {}

S.book_tests(M)

return M
