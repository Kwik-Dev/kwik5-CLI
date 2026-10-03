-- INTERNAL: the shared machinery for this book's recipes. The `<page>_spec.lua`
-- files are the copyable part. See test/specs/support/reference_support.lua.

local shared = require("support.reference_support")
local M = { BOOK = "lingualSample" }

function M.page_tests(mod, page, t1, t2)
  return shared.page_tests(mod, M.BOOK, page, t1, t2)
end

function M.book_tests(mod)
  return shared.book_spec("lingualSample")
end

return M
