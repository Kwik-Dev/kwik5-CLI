-- commands/help — usage text and the action/class syntax reference (SPEC.md §24).
--
-- Bare `kwik help` is the static usage page and stays project-free. The syntax
-- topics read the plugin tree the project already has, through the same readers
-- the CLI validates with — `lib.action` for commands, `lib.classes` for the
-- classes — so help cannot describe a verb `command add` would reject or a class
-- `layer add --class` would refuse. Nothing here writes, needs the network,
-- touches `App/`, or needs the Simulator.

local action = require("lib.action")
local args = require("lib.args")
local classes = require("lib.classes")
local log = require("lib.log")
local project = require("lib.project")

local M = {}

local LINES = {
  "kwik - create and run Kwik 5 Solar2D projects",
  "",
  "usage: kwik <command> [options]",
  "",
  "commands:",
  "  new <name>      create a project from the template",
  "  update [path]   update modules, skins and the exporter",
  "  install [path]  install the plugin modules and the Simulator skins",
  "  run [path]      launch Solar2D/main.lua in the Solar2D Simulator",
  "  book [list]     list the project's books",
  "  book new <b>    create a book, optionally with its first pages",
  "  book rename <b>  rename a book: App/<b> -> App/<new>, env.book follows",
  "  book remove <b> detach a book from main.lua ('--force' deletes it)",
  "  page [<book>]   list a book's pages",
  "  page add <b>    add pages, optionally with a layer and classes",
  "  page rename <p>  rename a page and every reference that names it",
  "  page remove <p>  remove pages, their files and their index.lua entries",
  "  layer [<book>]  list a page's layers",
  "  layer add <l>   add a layer (a shape by default); --parent nests it",
  "  layer set <l>   set layer or class properties",
  "  layer get <l>   show a layer's files (path, size, digest; --summary)",
  "  layer diff <l>  diff a layer against another project (--against, --summary)",
  "  layer rename <l>  rename a layer, its _properties, its assets and its refs",
  "  layer remove <l>  remove a layer, or one of its classes",
  "  command [<book>]  list a page's command actions",
  "  command add <c>   add a command action to pages",
  "  command set <c>   edit a command action's actions",
  "  command remove <c>  remove a command action from pages",
  "  command diff <c>  diff a command's module+model against a project (--against)",
  "  asset [<book>]  list a book's asset files (--linked, --orphans)",
  "  asset show <b>  print assets/model.lua: entries, paths, links",
  "  asset check <b>  report broken links and inconsistencies (exit 3)",
  "  asset link <a> <l>  bind an asset to a layer's class (--class)",
  "  asset link <a> --class audio --page <p>  link a page-level audio component",
  "  asset unlink <a> <l>  drop the link and clear the class property",
  "  asset sync      reconcile model.lua with the code and the files",
  "  asset html      write <book>/DESIGN-BOOK-ASSET.html: every asset, sized (--out)",
  "  interact list    list the layer objects an interaction can target",
  "  interact send <l>  dispatch a synthetic event to the interaction endpoint",
  "  interact sequence  dispatch an ordered list of events (--file)",
  "  request <m> <url>  send one HTTP request and print the response",
  "  rag search <q>  passages from the local Guaardvark knowledge base",
  "  rag ask <q>     an answer from it, with sources (needs Guaardvark running)",
  "  bookserver pack [<book>…]  pack the bookshop a store serves (--server)",
  "  screenshot [path]  save a PNG of the running Simulator's screen",
  "  editor [<noun> <verb>]  run one editor command, or --headless for a JSONL session",
  "  record [path]   record the running Simulator to a video (ffmpeg)",
  "  font [list]     list the pinned Google fonts",
  "  font fetch      download them into the project (sha256-pinned)",
  "  psd [new]       create a layered PSD from a YAML scene spec (python3)",
  "  psd check       validate the YAML and report out-of-bounds layers",
  "  icon [list]     icon target matrix (iOS, Android, launch, splash, desktop)",
  "  icon new <img>  build icon.psd + every icon image from one source",
  "  icon render <d> re-cut every image after editing the PSDs",
  "  icon check <d>  verify sizes and the iOS no-alpha rule (exit 3)",
  "  icon install <d> copy the result into Solar2D/",
  "  exporter status  which of Photoshop / panel / mailbox is ready",
  "  exporter verbs   list the exporter verbs and their arguments",
  "  exporter run <v> send one exporter verb to the Photoshop panel (--arg k=v)",
  "  exporter export  publish pages: --images / --code / --thumbnails [--all]",
  "  exporter publish / code / images   the common export shortcuts",
  "  exporter result  read a --wait 0 command's answer by id",
  "  exporter open    open a psd folder (or a History entry)",
  "  exporter project project open/show/new, as in the panel's Settings",
  "  exporter book    book select/new, as in the panel's Solar2D Project",
  "  exporter config  the folders the panel opens (write/clear, before Photoshop)",
  "  exporter launch  start Adobe Photoshop",
  "  exporter serve   run the exporter HTTP API for tools and agents",
  "  test [file]     run lunatest specs from test/specs + test/internal",
  "  provenance build [<dir>]  hash a book and write book.provenance.json (signed locally)",
  "  provenance verify <f>     re-hash the files and check the seal (0 ok, 11 found a problem)",
  "  provenance colophon [<d>] write the credits page (奥付) that prints the seal (--name, printed in the book)",
  "  provenance attest [<dir>] ask the cloud for its half: render hashes only, never a file",
  "  provenance link [<dir>]   publish your public key as `holder` (membership eligibility)",
  "  verify <file>   the same as `provenance verify`, for a reader",
  "  doctor [path]   check the environment and the project",
  "  setup           ask about the optional tools (ffmpeg, ffprobe, python3, iconutil)",
  "  version         print versions",
  "  help [topic]    this text, or the syntax reference",
  "",
  "syntax reference (a topic needs a project):",
  "  help commands [--json]           every class.verb with its parameter defaults",
  "  help command <class.verb>        one action's parameters and its --actions JSON",
  "  help classes [--json]            every class the plugin ships, with its group",
  "  help class <name> [--json]       the Lua table `layer add --class` writes",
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
  "  11 no Photoshop                12 exporter panel not connected or no answer",
}

-- `help actions` → `commands`, `help action` → `command` (SPEC.md §24.3)
local ALIASES = { actions = "commands", action = "command" }

-- ---------------------------------------------------------------------------
-- reading the plugin
-- ---------------------------------------------------------------------------

-- The syntax topics are the only topics that resolve a project (SPEC.md §24.4);
-- bare `kwik help` never reaches this. A project without the plugin tree is exit
-- 3 with the `kwik update` hint — the same failure `layer add` gives.
local function read_plugin(ctx)
  local root = args.value(ctx, "project", ".")
  project.require_project(root)
  if not kwik.fs.is_dir(classes.base(root)) then
    log.failure(3, "the plugin is not installed in " .. root, "run: kwik update")
  end
  return root
end

local function catalog_of(root)
  local catalog, reason = action.catalog(root)
  if not catalog then
    log.failure(3, reason, "run: kwik update")
  end
  return catalog
end

local function sorted_names(t)
  local out = {}
  for k in pairs(t or {}) do
    out[#out + 1] = k
  end
  table.sort(out)
  return out
end

-- text(value) -> the one-line form of a parameter default: a string is quoted,
-- a table is the encoder's (sorted) JSON, so a column stays deterministic.
local function text(value)
  if type(value) == "string" then
    return string.format("%q", value)
  end
  if type(value) == "table" then
    return kwik.json_encode(value)
  end
  return tostring(value)
end

-- literal(value, indent) -> the Lua literal of a defaults table
local function literal(value, indent)
  if type(value) ~= "table" then
    return text(value)
  end
  local keys = sorted_names(value)
  if #keys == 0 then
    return "{}"
  end
  local parts = {}
  for _, k in ipairs(keys) do
    local key = k:match("^[%a_][%w_]*$") and k or ("[" .. string.format("%q", k) .. "]")
    parts[#parts + 1] = string.rep(" ", indent + 2) .. key .. " = " .. literal(value[k], indent + 2)
  end
  return "{\n" .. table.concat(parts, ",\n") .. ",\n" .. string.rep(" ", indent) .. "}"
end

-- params_text(params) -> "key=default  key=default" | "(no params)"
local function params_text(params)
  local keys = sorted_names(params)
  if #keys == 0 then
    return "(no params)"
  end
  local parts = {}
  for _, k in ipairs(keys) do
    parts[#parts + 1] = k .. "=" .. text(params[k])
  end
  return table.concat(parts, "  ")
end

-- actions_json(command, params) -> the `--actions` argument for one action
local function actions_json(command, params)
  return kwik.json_encode({ { command = command, params = params } })
end

-- `commands` and `command` report the same payload; the second narrows it to one
-- verb of one class (SPEC.md §24.4).
local function command_payload(catalog, names, only_verb)
  local out = { classes = {} }
  for _, name in ipairs(names) do
    local verbs = {}
    for _, verb in ipairs(sorted_names(catalog[name])) do
      if only_verb == nil or verb == only_verb then
        verbs[#verbs + 1] = { name = verb, params = catalog[name][verb] }
      end
    end
    out.classes[#out.classes + 1] = { name = name, verbs = verbs }
  end
  return out
end

-- ---------------------------------------------------------------------------
-- the topics
-- ---------------------------------------------------------------------------

local function show_commands(ctx)
  local root = read_plugin(ctx)
  local catalog = catalog_of(root)
  local names = sorted_names(catalog)

  if args.bool(ctx, "json") then
    print(kwik.json_encode(command_payload(catalog, names)))
    return 0
  end

  local width = 0
  for _, name in ipairs(names) do
    for _, verb in ipairs(sorted_names(catalog[name])) do
      width = math.max(width, #(name .. "." .. verb))
    end
  end

  local lines, first = {}, nil
  for _, name in ipairs(names) do
    if #lines > 0 then
      lines[#lines + 1] = ""
    end
    lines[#lines + 1] = name
    for _, verb in ipairs(sorted_names(catalog[name])) do
      local command = name .. "." .. verb
      lines[#lines + 1] = "  " .. command .. string.rep(" ", width - #command + 1)
        .. params_text(catalog[name][verb])
      first = first or command
    end
  end

  if not first then
    print("(the plugin's command catalog is empty)")
    return 0
  end
  local class, verb = first:match("^([%w_]+)%.(.+)$")
  lines[#lines + 1] = ""
  lines[#lines + 1] = "example:"
  lines[#lines + 1] = "  kwik command add <name> --pages <page> --actions '"
    .. actions_json(first, catalog[class][verb]) .. "'"
  print(table.concat(lines, "\n"))
  return 0
end

local function show_command(ctx)
  local root = read_plugin(ctx)
  local spec = ctx.positional[2]
  if spec == nil or spec == "" then
    log.failure(1, "kwik help command needs a <class>.<verb>",
      "for example: kwik help command animation.play")
  end
  local class, verb = spec:match("^([%w_]+)%.(.+)$")
  if not class then
    log.failure(1, string.format("%q is not <class>.<verb>", spec),
      "for example: kwik help command animation.play")
  end

  local catalog = catalog_of(root)
  if not catalog[class] then
    log.failure(3, string.format("unknown command class %q", class), "run: kwik help commands")
  end
  local params = catalog[class][verb]
  if params == nil then
    log.failure(3, string.format("unknown %s command %q", class, verb), "run: kwik help commands")
  end

  if args.bool(ctx, "json") then
    print(kwik.json_encode(command_payload(catalog, { class }, verb)))
    return 0
  end

  local lines = { spec, "" }
  local keys = sorted_names(params)
  if #keys == 0 then
    lines[#lines + 1] = "params: none"
  else
    lines[#lines + 1] = "params:"
    for _, key in ipairs(keys) do
      lines[#lines + 1] = string.format("  %s  default %s", key, text(params[key]))
    end
  end
  lines[#lines + 1] = ""
  lines[#lines + 1] = "example:"
  lines[#lines + 1] = "  kwik command add <name> --pages <page> --actions '"
    .. actions_json(spec, params) .. "'"
  print(table.concat(lines, "\n"))
  return 0
end

local function show_classes(ctx)
  local root = read_plugin(ctx)
  local names = classes.known(root)

  if args.bool(ctx, "json") then
    local out = { classes = {} }
    for _, name in ipairs(names) do
      out.classes[#out.classes + 1] = { name = name, group = classes.group(root, name) }
    end
    print(kwik.json_encode(out))
    return 0
  end

  local groups, order = {}, {}
  for _, name in ipairs(names) do
    local group = classes.group(root, name)
    if not groups[group] then
      groups[group] = {}
      order[#order + 1] = group
    end
    groups[group][#groups[group] + 1] = name
  end
  table.sort(order)

  local lines = {}
  for _, group in ipairs(order) do
    if #lines > 0 then
      lines[#lines + 1] = ""
    end
    lines[#lines + 1] = group
    for _, name in ipairs(groups[group]) do
      lines[#lines + 1] = "  " .. name
    end
  end

  lines[#lines + 1] = ""
  lines[#lines + 1] = "example:"
  lines[#lines + 1] = "  kwik layer add <layer> --class " .. (names[1] or "<name>")
    .. " --pages <page>"
  print(table.concat(lines, "\n"))
  return 0
end

local function show_class(ctx)
  local root = read_plugin(ctx)
  local name = ctx.positional[2]
  if name == nil or name == "" then
    log.failure(1, "kwik help class needs a class name", "run: kwik help classes")
  end

  -- the same words and the same exit code as `layer add --class`: help must not
  -- accept a class the CLI would refuse
  local group = classes.group(root, name)
  if not group then
    log.failure(3, "unknown class " .. name,
      "the installed plugin provides: " .. table.concat(classes.known(root), ", "))
  end
  local defaults, reason = classes.defaults(root, name)
  if not defaults then
    log.failure(3, reason, "is the plugin installed? run: kwik update")
  end

  if args.bool(ctx, "json") then
    print(kwik.json_encode({
      classes = { { name = name, group = group, defaults = defaults } },
    }))
    return 0
  end

  print(table.concat({
    name .. " (" .. group .. ")",
    "",
    "local M = " .. literal(defaults, 0),
    "",
    "`layer add --class " .. name .. "` fills `name` and any `properties.target`",
    "with the layer it adds.",
    "",
    "example:",
    "  kwik layer add <layer> --class " .. name .. " --pages <page>",
  }, "\n"))
  return 0
end

function M.run(ctx)
  local positional = ctx.positional or {}
  local topic = positional[1]
  if topic == nil then
    print(table.concat(LINES, "\n"))
    return 0
  end

  topic = ALIASES[topic] or topic
  if topic == "commands" then
    return show_commands(ctx)
  elseif topic == "command" then
    return show_command(ctx)
  elseif topic == "classes" then
    return show_classes(ctx)
  elseif topic == "class" then
    return show_class(ctx)
  end

  log.failure(1, "unknown help topic " .. topic,
    "topics: commands, command <class.verb>, classes, class <name>")
end

return M
