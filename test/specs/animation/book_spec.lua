--- book_spec.lua
-- Book-level checks for the reproduced animation book: index order, the editor
-- skeleton, assets/model.lua, and the copied assets/commands.
--
-- The book is created with (printed by test_reproducing_command):
--
--   kwik book new animation blink bounce filter linear path pulse rotation switch tremble --no-layer --select --project <project>
--
-- then one `kwik page add` per page (see <page>_spec.lua).

local S = require("animation_support")
local M = {}

S.book_tests(M)

return M
