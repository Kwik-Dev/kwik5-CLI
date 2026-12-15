-- commands/bookserver — pack the bookshop a bookstore project serves.
--
--   kwik bookserver pack [<book>…] [--server <dir>] [--project <dir>] [--json]
--
-- The store fetches `<model.URL><book>/assets.json` at startup and downloads
-- `<book>/<assetDir>/<page>.zip` on demand, so a bookstore project needs that tree
-- written somewhere a static server can serve. It used to be a Solar2D app in the
-- template (`BookServer/compress_assets/`), which shelled out to a generated
-- `.command` and therefore needed the Simulator; the work is `pack_assets.py` in the
-- bundled script set (`share/scripts/`), and this command is the front door to it so
-- that the step reads as part of the store pipeline rather than as "run a script".
--
-- The script owns the format: `<book>/assets.json` (per-archive date and size, which
-- is what `isUpdateAvailable()` compares) and archives rooted at `<page>/`, because
-- the runtime extracts into `Application Support/<book>/<assetDir>/` and then moves
-- `<page>` up one level. Nothing here re-implements any of that — the arguments are
-- passed through verbatim.
--
-- Exit codes: 0 packed, 1 usage, 2 no project / no book, 8 the packer failed (the
-- script's own message is printed), 10 a packaging bug in this binary.

local args = require("lib.args")
local log = require("lib.log")
local project = require("lib.project")
local scripts = require("lib.scripts")

local M = {}

local USAGE = table.concat({
  "usage: kwik bookserver pack [<book>…] [--server <dir>] [--project <dir>] [--json]",
  "       kwik bookserver pack                       # every app with an assets/ folder",
  "       kwik bookserver pack bookFree bookOne --server /tmp/shop",
}, "\n       ")

local function root(ctx)
  return args.value(ctx, "project", ".")
end

-- run_pack(ctx) -> exit code
--
-- argv for the script is built here rather than forwarded, because `--project` is
-- the CLI's flag: the script runs *in* the project and searches upwards from there.
local function run_pack(ctx)
  local dir = root(ctx)
  local argv = {}
  for i = 2, #(ctx.positional or {}) do
    local book = ctx.positional[i]
    argv[#argv + 1] = book
  end
  local server = args.value(ctx, "server")
  if server then
    argv[#argv + 1] = "--server"
    argv[#argv + 1] = server
  end
  if ctx.flags.json == true then
    argv[#argv + 1] = "--quiet"
  end

  local code, stdout = scripts.run("pack_assets", argv, { project = dir, capture = ctx.flags.json == true })
  if code ~= 0 then
    return code
  end

  if ctx.flags.json == true then
    local books = {}
    for i = 2, #(ctx.positional or {}) do books[#books + 1] = ctx.positional[i] end
    print(kwik.json_encode({
      project = dir,
      server = server,
      books = books,
      output = (stdout or ""):gsub("%s+$", ""),
    }))
  else
    log.ok("bookserver: packed into %s", server or (dir .. "/BookServer/bookshop"))
    log.note("serve it: python3 -m http.server 8080 --directory BookServer")
  end
  return 0
end

function M.run(ctx)
  local positional = ctx.positional or {}
  local verb = positional[1] or ""
  if verb == "" or verb == "--help" or verb == "-h" or verb == "help" then
    print(USAGE)
    return verb == "" and 1 or 0
  end

  if verb == "pack" then
    return run_pack(ctx)
  end

  log.failure(1, string.format("unknown `bookserver` verb %q", verb), USAGE)
end

return M
