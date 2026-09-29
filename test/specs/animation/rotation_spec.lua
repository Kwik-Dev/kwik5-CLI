--- rotation_spec.lua
-- One page of the reproduced animation book. The reference is read, the book is
-- built once with the kwik CLI, and the assertions live in animation_support.lua.

local S = require("animation_support")
local M = {}

S.page_tests(M, "rotation")

return M
