-- cli.lua — argv dispatch and the exit-code contract.
--
-- Everything the CLI does is reached from here. Each command module returns a
-- table with run(ctx) -> exit code; failures are raised as structured errors so
-- they can be reported with a cause and a next step (SPEC.md §13).

local args = require("lib.args")
local log = require("lib.log")

local M = {}

local COMMANDS = {
  new = "commands.new",
  update = "commands.update",
  install = "commands.install",
  run = "commands.run",
  doctor = "commands.doctor",
  cloud = "commands.cloud",
  tui = "commands.tui",
  skill = "commands.skill",
  book = "commands.book",
  page = "commands.page",
  layer = "commands.layer",
  command = "commands.command",
  asset = "commands.asset",
  interact = "commands.interact",
  setup = "commands.setup",
  request = "commands.request",
  rag = "commands.rag",
  screenshot = "commands.screenshot",
  editor = "commands.editor",
  record = "commands.recording",
  font = "commands.font",
  psd = "commands.psd",
  script = "commands.script",
  bookserver = "commands.bookserver",
  provenance = "commands.provenance",
  verify = "commands.verify",
  icon = "commands.icon",
  exporter = "commands.exporter",
  test = "commands.test",
  version = "commands.version",
  help = "commands.help",
}

local ALIASES = {
  init = "new",
  sim = "run",
  open = "run",
  dispatch = "interact",
  mouse = "interact",
  shot = "screenshot",
  rec = "record",
  icons = "icon",
}

function M.main(argv)
  local ctx = args.parse(argv)
  local name = table.remove(ctx.positional, 1)

  if name == nil or name == "--version" or name == "-v" then
    name = "version"
  elseif name == "--help" or name == "-h" then
    name = "help"
  end

  name = ALIASES[name] or name

  local module = COMMANDS[name]
  if not module then
    io.stderr:write(string.format("kwik: unknown command %q\n", name))
    io.stderr:write("run `kwik help` for usage\n")
    return 1
  end

  ctx.command = name
  -- The raw argv, for the one command that forwards arguments verbatim
  -- (`kwik script run <name> [args…]` needs the script's own flags in order).
  ctx.argv = argv

  local quiet_before = log.is_quiet()
  local ok, result = pcall(function()
    return require(module).run(ctx)
  end)

  -- A command that emitted machine-readable output may have muted its human
  -- progress; restore the caller's setting rather than leak the change (specs
  -- call main many times in one Lua state).
  log.set_quiet(quiet_before)

  if ok then
    return tonumber(result) or 0
  end

  -- Structured, diagnosed failure raised by log.failure().
  if type(result) == "table" and result.kwikError then
    io.stderr:write("kwik: " .. result.message .. "\n")
    if result.hint then
      io.stderr:write("hint: " .. result.hint .. "\n")
    end
    return result.code
  end

  -- Anything else means a bug in the CLI: exit 10.
  io.stderr:write("kwik: internal error: " .. tostring(result) .. "\n")
  return 10
end

return M
