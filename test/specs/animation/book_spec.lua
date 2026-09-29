--- book_spec.lua
-- Book-level checks for the reproduced animation book: index order, the editor
-- skeleton, assets/model.lua, and the copied assets/commands.
--
-- The book itself is created with the raw command below; the pages are then
-- created by each `<page>_spec.lua`'s own raw block. Copy the command into a
-- shell with PROJECT set to a kwik project to create the book by hand.

local S = require("animation_support")
local M = {}

S.book_tests(M, [[
kwik book new animation blink bounce filter linear path pulse rotation switch tremble --no-layer --select --project $PROJECT
]])

return M
