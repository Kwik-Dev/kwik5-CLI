-- commands/help — usage text.

local M = {}

local LINES = {
  "kwik - create and run Kwik 5 Solar2D projects",
  "",
  "usage: kwik <command> [options]",
  "",
  "commands:",
  "  new <name>      create a project from the template",
  "  update [path]   update modules, skins and the exporter",
  "  run [path]      launch Solar2D/main.lua in the Solar2D Simulator",
  "  book [list]     list the project's books",
  "  book new <b>    create a book, optionally with its first pages",
  "  page [<book>]   list a book's pages",
  "  page add <b>    add pages, optionally with a layer and classes",
  "  layer [<book>]  list a page's layers",
  "  layer add <l>   add a layer (a shape by default) to pages",
  "  layer set <l>   set layer or class properties",
  "  layer get <l>   show a layer's files (path, size, digest)",
  "  layer diff <l>  diff a layer against another project (--against)",
  "  layer remove <l>  remove a layer, or one of its classes",
  "  command [<book>]  list a page's command actions",
  "  command add <c>   add a command action to pages",
  "  command set <c>   edit a command action's actions",
  "  command remove <c>  remove a command action from pages",
  "  interact list    list the layer objects an interaction can target",
  "  interact send <l>  dispatch a synthetic event to the interaction endpoint",
  "  interact sequence  dispatch an ordered list of events (--file)",
  "  request <m> <url>  send one HTTP request and print the response",
  "  screenshot [path]  save a PNG of the running Simulator's screen",
  "  test [file]     run lunatest specs from test/specs + test/internal",
  "  doctor [path]   check the environment and the project",
  "  version         print versions",
  "  help            this text",
  "",
  "common options:",
  "  --json          machine-readable output",
  "  --yes           assume yes for prompts",
  "  --dry-run       print the plan, change nothing",
  "",
  "exit codes:",
  "  0 ok            1 usage         2 doctor found a problem",
  "  3 conflict      4 network       5 release has no plugin asset",
  "  6 git failed    7 no simulator  8 module install failed",
  "  9 not a kwik project           10 internal error",
}

function M.run()
  print(table.concat(LINES, "\n"))
  return 0
end

return M
