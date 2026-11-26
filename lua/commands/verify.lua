-- commands/verify — `kwik verify <file>`, the shorthand the guides print.
--
-- The real implementation is `kwik provenance verify`; this exists because the
-- one thing a reader of a finished book does is check it, and typing a command
-- group for that reads like filing a form. Same code path, same exit codes.

local provenance = require("commands.provenance")

local M = {}

function M.run(ctx)
  table.insert(ctx.positional, 1, "verify")
  return provenance.run(ctx)
end

return M
