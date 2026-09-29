--- book_spec.lua
-- Book-level checks for the reproduced animation book: index order, the editor
-- skeleton, assets/model.lua, and that the copied assets/commands are present.

local S = require("animation_support")
local M = {}

S.book_tests(M)

return M
