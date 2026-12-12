--- matrix_spec.lua
-- The per-row coverage matrix (docs/EDITOR-TESTING.md §3.1–3.2): one table,
-- `ROWS`, one entry per row of the closed catalog (docs/EDITOR.md §4.7), each
-- naming a happy command and at least one diagnosed failure with its own
-- SPEC.md §13 code — 1 usage, 3 miss/conflict, 9 not-a-project, 4 for a live row
-- that has no server.
--
-- The fixture is `editor_support`'s scratch project (docs/EDITOR-TESTING.md
-- §2.1) plus the plugin's `resources/template` tree, which `layer add` and
-- `command add|set` render from (`lib/layer.lua:163`, `lib/action.lua:20`). The
-- templates are copied out of the same reference checkout the layer/class specs
-- use (`test/internal/layer/crud_support.lua`); the checkout is only read. Three
-- rows have no happy case without it, so the suite says which dependency is
-- missing and skips them rather than pretending (docs/EDITOR-TESTING.md §5.7).
--
-- The six live rows cannot succeed offline by construction: their happy half is
-- the Go stub (`test/go/editor_live_test.go`, §3.7), and this matrix asserts
-- what the offline caller gets — exit 4 with the `httpServer = true` hint — so
-- the row is still covered end to end.

local E = require("editor_support")

local scene = require("lib.scene")

local M = {}

E.suite(M)

-- ---------------------------------------------------------------------------
-- fixture: the scratch project plus the plugin template tree
-- ---------------------------------------------------------------------------

local HOME = kwik.env("HOME") or ""
local REF = kwik.env("KWIK_SAMPLE_BOOKS")
if REF == nil or REF == "" then
  REF = HOME .. "/GitHub/kwik5-sample-books"
end
local TEMPLATE = REF .. "/Solar2D/lua_modules/kwiksher/resources/template"
local HAVE_TEMPLATES = kwik.fs.is_dir(TEMPLATE .. "/components/pageX/shape")

-- install_templates() — the three subtrees the rendered rows read: the shape,
-- layer and interaction templates (`layer add`), and the command catalog
-- (`command add|set`).
local function install_templates()
  if not HAVE_TEMPLATES then
    return
  end
  local root = E.root .. "/Solar2D/lua_modules/kwiksher/resources/template"
  kwik.fs.copy_tree(TEMPLATE .. "/components/pageX/shape", root .. "/components/pageX/shape")
  kwik.fs.copy_tree(TEMPLATE .. "/components/pageX/layer", root .. "/components/pageX/layer")
  kwik.fs.copy_tree(TEMPLATE .. "/components/pageX/interaction", root .. "/components/pageX/interaction")
  kwik.fs.copy_tree(TEMPLATE .. "/commands", root .. "/commands")
end

-- fresh() — the fixture in its built state, with the plugin tree in place
local function fresh()
  E.reset()
  install_templates()
  return E.root
end

local function can_run(row)
  return not row.template or HAVE_TEMPLATES
end

-- ---------------------------------------------------------------------------
-- small readers the checks share
-- ---------------------------------------------------------------------------

local function page_entry(result, name)
  for _, page in ipairs(result.data.pages or {}) do
    if page.page == name then
      return page
    end
  end
  return nil
end

local function scene_names(path)
  local names = {}
  for _, entry in ipairs(scene.parse(kwik.fs.read(path)) or {}) do
    names[#names + 1] = entry.name
  end
  return table.concat(names, ",")
end

local function file_names(paths)
  local names = {}
  for _, path in ipairs(paths or {}) do
    names[#names + 1] = path:match("([^/]+)$")
  end
  table.sort(names)
  return table.concat(names, ",")
end

-- ---------------------------------------------------------------------------
-- the matrix (docs/EDITOR.md §4.7)
-- ---------------------------------------------------------------------------
--
-- `cmd` is the happy command; the runner dispatches it on `fresh()`. `failure`
-- (and each `extra`) is dispatched on a `fresh()` fixture too, so one row's
-- write cannot decide another row's case. `template = true` marks the rows that
-- only have a happy case once the plugin tree is installed.

local ROWS = {
  -- inspect -----------------------------------------------------------------
  {
    row = "state",
    cmd = { noun = "state" },
    check = function(result)
      lunatest.assert_equal("state", result.cmd)
      lunatest.assert_equal(false, result.changed)
      lunatest.assert_equal("B", result.target.book)
      lunatest.assert_equal("B", result.data.book)
      lunatest.assert_equal("page1", result.data.page)
      lunatest.assert_equal(1, #result.data.books)
      lunatest.assert_equal(2, #result.data.books[1].pages)
      lunatest.assert_equal(0, #result.warnings)
    end,
    failure = { name = "state takes no verb", cmd = { noun = "state", verb = "list" },
      code = 1, match = "unknown editor command state%.list" },
  },
  {
    row = "book list",
    cmd = { noun = "book", verb = "list" },
    check = function(result)
      lunatest.assert_equal("book.list", result.cmd)
      lunatest.assert_equal(false, result.changed)
      lunatest.assert_equal(1, #result.data)
      lunatest.assert_equal("B", result.data[1].book)
      lunatest.assert_equal("page2", result.data[1].pages[2].name)
    end,
    failure = { name = "no book get", cmd = { noun = "book", verb = "get" },
      code = 1, match = "unknown editor command book%.get" },
  },
  {
    row = "page list",
    cmd = { noun = "page", verb = "list", target = { book = "B" } },
    check = function(result)
      lunatest.assert_equal("page.list", result.cmd)
      lunatest.assert_equal("B", result.data.book)
      lunatest.assert_equal("page1", result.data.pages[1].name)
      lunatest.assert_equal(true, result.data.pages[1].inIndex)
    end,
    failure = { name = "an address that is not a string", cmd = { noun = "page", verb = "list", target = { book = true } },
      code = 1, match = "book must be a non%-empty string" },
  },
  {
    row = "layer list",
    cmd = { noun = "layer", verb = "list" },
    check = function(result)
      lunatest.assert_equal("layer.list", result.cmd)
      lunatest.assert_equal(false, result.changed)
      lunatest.assert_equal(2, #result.data.pages)
      local names = {}
      for _, layer in ipairs(result.data.pages[1].layers) do
        names[#names + 1] = layer.name
      end
      lunatest.assert_equal("bg,readMe,readMe/en,hero", table.concat(names, ","))
    end,
    failure = { name = "an unknown page", cmd = { noun = "layer", verb = "list", target = { page = "nope" } },
      code = 3, match = "nope%.lua does not exist" },
  },
  {
    row = "layer get",
    cmd = { noun = "layer", verb = "get", target = { layer = "hero" } },
    check = function(result)
      lunatest.assert_equal("layer.get", result.cmd)
      lunatest.assert_equal(false, result.changed)
      local page = page_entry(result, "page1")
      lunatest.assert_equal(true, page.present)
      lunatest.assert_equal(false, page_entry(result, "page2").present)
      -- the sources are presentation (`--content`), never the report
      for _, file in ipairs(page.files) do
        lunatest.assert_equal(nil, file.src)
      end
    end,
    -- A layer *name* that is not there is a report (`present = false`), not a
    -- raise: §3.1's "miss → 3" is the `find` ask and the unknown page below.
    failure = { name = "an unknown page", cmd = { noun = "layer", verb = "get", target = { layer = "hero", page = "nope" } },
      code = 3, match = "nope%.lua does not exist" },
    -- `code = 0` is a report the row is expected to answer, not to raise
    extra = {
      { name = "an unknown layer is reported, not raised", code = 0,
        cmd = { noun = "layer", verb = "get", target = { layer = "ghost" } },
        check = function(result)
          lunatest.assert_equal(false, page_entry(result, "page1").present)
          lunatest.assert_equal(false, page_entry(result, "page2").present)
        end },
    },
  },
  {
    row = "layer diff",
    cmd = { noun = "layer", verb = "diff", target = { layer = "hero" }, flags = { against = "SELF" } },
    check = function(result)
      lunatest.assert_equal("layer.diff", result.cmd)
      lunatest.assert_equal(0, result.data.differing)
    end,
    failure = { name = "no --against", cmd = { noun = "layer", verb = "diff", target = { layer = "hero" } },
      code = 1, match = "needs %-%-against" },
  },
  {
    row = "class get",
    cmd = { noun = "class", verb = "get", target = { layer = "hero", class = "video" } },
    check = function(result)
      lunatest.assert_equal("class.get", result.cmd)
      local summary
      for _, entry in ipairs(page_entry(result, "page1").summaries or {}) do
        if entry.kind == "class:video" then
          summary = entry.summary
        end
      end
      lunatest.assert_equal("table", type(summary))
      local props = {}
      for _, pair in ipairs(summary.properties) do
        props[pair.key] = pair.source
      end
      lunatest.assert_equal("videos", props.folder)
    end,
    failure = { name = "no class", cmd = { noun = "class", verb = "get", target = { layer = "hero" } },
      code = 1, match = "needs a class" },
  },
  {
    row = "command list",
    cmd = { noun = "command", verb = "list" },
    check = function(result)
      lunatest.assert_equal("command.list", result.cmd)
      lunatest.assert_equal("B", result.data.book)
      local commands = page_entry(result, "page1").commands
      lunatest.assert_equal(1, #commands)
      lunatest.assert_equal("onTap", commands[1].name)
      lunatest.assert_equal(true, commands[1].module)
      lunatest.assert_equal(true, commands[1].model)
    end,
    failure = { name = "an unknown page", cmd = { noun = "command", verb = "list", target = { page = "nope" } },
      code = 3, match = "nope%.lua does not exist" },
  },
  {
    row = "command diff",
    cmd = { noun = "command", verb = "diff", target = { command = "onTap" }, flags = { against = "SELF" } },
    check = function(result)
      lunatest.assert_equal("command.diff", result.cmd)
      lunatest.assert_equal(0, result.data.differing)
    end,
    failure = { name = "no --against", cmd = { noun = "command", verb = "diff", target = { command = "onTap" } },
      code = 1, match = "needs %-%-against" },
  },
  {
    row = "asset list",
    cmd = { noun = "asset", verb = "list", target = { book = "B" } },
    check = function(result)
      lunatest.assert_equal("asset.list", result.cmd)
      local folders = {}
      for _, folder in ipairs(result.data.folders) do
        folders[#folders + 1] = folder.name
      end
      lunatest.assert_equal("images/page1,videos", table.concat(folders, ","))
    end,
    failure = { name = "an unknown book", cmd = { noun = "asset", verb = "list", target = { book = "Nope" } },
      code = 3, match = "book Nope has no assets" },
  },
  {
    row = "asset show",
    cmd = { noun = "asset", verb = "show", target = { book = "B" } },
    check = function(result)
      lunatest.assert_equal("asset.show", result.cmd)
      lunatest.assert_equal("assets/model.lua", result.data.model)
      local sections = {}
      for _, section in ipairs(result.data.sections) do
        sections[#sections + 1] = section.name
      end
      lunatest.assert_equal("videos,images", table.concat(sections, ","))
    end,
    failure = { name = "an unknown book", cmd = { noun = "asset", verb = "show", target = { book = "Nope" } },
      code = 3, match = "book Nope has no assets" },
  },
  {
    row = "asset check",
    cmd = { noun = "asset", verb = "check", target = { book = "B" } },
    check = function(result)
      -- a finding is the report, not a failure: the CLI owns the exit code
      lunatest.assert_equal("asset.check", result.cmd)
      lunatest.assert_equal(false, result.data.clean)
      lunatest.assert_gte(1, result.data.counts.stale)
    end,
    failure = { name = "an unknown book", cmd = { noun = "asset", verb = "check", target = { book = "Nope" } },
      code = 3, match = "book Nope has no assets" },
  },

  -- edit --------------------------------------------------------------------
  {
    row = "layer add",
    template = true,
    cmd = { noun = "layer", verb = "add", target = { layer = "scratch", page = "page1" } },
    check = function(result)
      lunatest.assert_equal(true, result.changed)
      lunatest.assert_equal("layer.add", result.cmd)
      local page = page_entry(result, "page1")
      lunatest.assert_equal("scratch", page.name)
      lunatest.assert_equal("scratch.lua", file_names(page.files))
      lunatest.assert_equal(true, kwik.fs.is_file(E.layer_path("scratch")))
      lunatest.assert_equal("bg,readMe,hero,scratch", scene_names(E.scene_path()))
    end,
    failure = { name = "the layer already exists", cmd = { noun = "layer", verb = "add", target = { layer = "bg", page = "page1" } },
      code = 3, match = "already has a layer bg" },
    extra = {
      { name = "an invalid name", cmd = { noun = "layer", verb = "add", target = { layer = "a/b" } },
        code = 1, match = "invalid layer name" },
      { name = "--force replaces the files", code = 0, template = true,
        cmd = { noun = "layer", verb = "add", target = { layer = "bg", page = "page1" }, flags = { force = true } },
        check = function(result)
          lunatest.assert_equal(true, result.changed)
          lunatest.assert_equal(true, page_entry(result, "page1").replaced)
        end },
      -- the warn-and-record case (docs/EDITOR.md §4.2.4): the class's `M.actions`
      -- names a command the page does not have, and a diagnostic is not a failure
      { name = "an unbound class action is a warning, not a failure", code = 0, template = true,
        cmd = { noun = "layer", verb = "add", target = { layer = "scratch", page = "page1" },
          flags = { classes = { "button" } } },
        check = function(result)
          lunatest.assert_equal(true, result.changed)
          lunatest.assert_match("button%.onTap is unbound", table.concat(result.warnings, "\n"))
        end },
    },
  },
  {
    row = "layer set",
    cmd = { noun = "layer", verb = "set", target = { layer = "hero", page = "page1" }, args = { width = 200 } },
    check = function(result)
      lunatest.assert_equal(true, result.changed)
      lunatest.assert_equal("layer.set", result.cmd)
      lunatest.assert_match("width = 200", kwik.fs.read(E.layer_path("hero_properties")))
    end,
    failure = { name = "no page", cmd = { noun = "layer", verb = "set", target = { layer = "hero" }, args = { width = 1 } },
      code = 1, match = "which pages%?" },
  },
  {
    row = "layer remove",
    cmd = { noun = "layer", verb = "remove", target = { layer = "hero", page = "page1" } },
    check = function(result)
      lunatest.assert_equal(true, result.changed)
      lunatest.assert_equal(false, kwik.fs.exists(E.layer_path("hero")))
      lunatest.assert_equal(false, kwik.fs.exists(E.layer_path("hero_video")))
      lunatest.assert_equal("bg,readMe", scene_names(E.scene_path()))
    end,
    failure = { name = "an unknown page", cmd = { noun = "layer", verb = "remove", target = { layer = "hero", page = "nope" } },
      code = 3, match = "nope%.lua does not exist" },
  },
  {
    row = "class set",
    cmd = { noun = "class", verb = "set", target = { layer = "hero", class = "video", page = "page1" },
      args = { filename = "intro.mp4" } },
    check = function(result)
      lunatest.assert_equal(true, result.changed)
      lunatest.assert_equal("class.set", result.cmd)
      lunatest.assert_match('filename = "intro%.mp4"', kwik.fs.read(E.layer_path("hero_video")))
    end,
    failure = { name = "no class", cmd = { noun = "class", verb = "set", target = { layer = "hero" }, args = { filename = "x" } },
      code = 1, match = "needs a class" },
  },
  {
    row = "command add",
    template = true,
    cmd = { noun = "command", verb = "add", target = { command = "actWitch", page = "page1" },
      args = { actions = '[{"command":"animation.play","options":{}}]' } },
    check = function(result)
      lunatest.assert_equal(true, result.changed)
      lunatest.assert_equal("command.add", result.cmd)
      local page = page_entry(result, "page1")
      lunatest.assert_equal(true, kwik.fs.is_file(page.file))
      lunatest.assert_equal(true, kwik.fs.is_file(page.model))
      lunatest.assert_match('"actWitch"', kwik.fs.read(E.scene_path()))
    end,
    failure = { name = "nothing to add", cmd = { noun = "command", verb = "add", target = { command = "newTap", page = "page1" } },
      code = 1, match = "nothing to add" },
    extra = {
      -- The code is the row's on both paths; only its message needs the template
      -- (without it the catalog is the first thing missing, as for `command set`).
      { name = "the command already exists", cmd = { noun = "command", verb = "add", target = { command = "onTap", page = "page1" },
        args = { actions = '[{"command":"animation.play","options":{}}]' } },
        code = 3, match = HAVE_TEMPLATES and "already has a command onTap" or nil },
    },
  },
  {
    row = "command set",
    template = true,
    cmd = { noun = "command", verb = "set", target = { command = "onTap", page = "page1" },
      args = { actions = '[{"command":"animation.play","options":{}}]' } },
    check = function(result)
      lunatest.assert_equal(true, result.changed)
      lunatest.assert_equal("command.set", result.cmd)
      local page = page_entry(result, "page1")
      lunatest.assert_equal(true, kwik.fs.is_file(page.file))
    end,
    -- The code is the row's on both paths; only its message needs the template
    -- (without it the catalog is the first thing missing).
    failure = { name = "an unknown command", cmd = { noun = "command", verb = "set", target = { command = "ghost", page = "page1" },
      args = { actions = '[{"command":"animation.play","options":{}}]' } },
      code = 3, match = HAVE_TEMPLATES and "has no command ghost" or nil },
  },
  {
    row = "command remove",
    cmd = { noun = "command", verb = "remove", target = { command = "onTap", page = "page1" } },
    check = function(result)
      lunatest.assert_equal(true, result.changed)
      lunatest.assert_equal(false, kwik.fs.exists(E.app() .. "/commands/page1/onTap.lua"))
      lunatest.assert_equal(false, kwik.fs.exists(E.app() .. "/models/page1/commands/onTap.json"))
    end,
    failure = { name = "an unknown command", cmd = { noun = "command", verb = "remove", target = { command = "ghost", page = "page1" } },
      code = 3, match = "has no command ghost" },
  },
  {
    row = "asset link",
    cmd = { noun = "asset", verb = "link", target = { class = "video", layer = "hero", asset = "videos/intro.mp4" } },
    check = function(result)
      lunatest.assert_equal(true, result.changed)
      lunatest.assert_equal("asset.link", result.cmd)
      lunatest.assert_equal("videos/intro.mp4", result.data.value)
      lunatest.assert_match('url = "videos/intro%.mp4"', kwik.fs.read(E.layer_path("hero_video")))
    end,
    failure = { name = "an unknown asset", cmd = { noun = "asset", verb = "link", target = { class = "video", layer = "hero", asset = "videos/nope.mp4" } },
      code = 3, match = "no asset matches videos/nope%.mp4" },
  },
  {
    row = "asset unlink",
    cmd = { noun = "asset", verb = "unlink", target = { class = "video", layer = "hero", asset = "videos/intro.mp4" } },
    check = function(result)
      lunatest.assert_equal(true, result.changed)
      lunatest.assert_equal("asset.unlink", result.cmd)
      lunatest.assert_equal(page_entry(result, "page1").layer, "hero")
    end,
    failure = { name = "an unknown asset", cmd = { noun = "asset", verb = "unlink", target = { class = "video", layer = "hero", asset = "videos/nope.mp4" } },
      code = 3, match = "no asset matches videos/nope%.mp4" },
  },
  {
    row = "asset sync",
    cmd = { noun = "asset", verb = "sync", target = { book = "B" } },
    check = function(result)
      lunatest.assert_equal(true, result.changed)
      lunatest.assert_equal("asset.sync", result.cmd)
      lunatest.assert_gte(1, #result.data.wrote)
      lunatest.assert_gte(1, #result.data.stale)
    end,
    failure = { name = "an unknown book", cmd = { noun = "asset", verb = "sync", target = { book = "Nope" } },
      code = 3, match = "book Nope has no assets" },
  },

  -- live: the happy half is the Go stub, the offline half is 4 (docs §3.7) ----
  {
    row = "select",
    live = "test/go/editor_live_test.go",
    failure = { name = "no server configured", cmd = { noun = "select", target = { layer = "bg" } },
      code = 4, hint = "httpServer = true" },
    extra = {
      { name = "no address", cmd = { noun = "select" }, code = 1, match = "select has no row" },

      -- docs/EDITOR.md §4.10 (D13): `--asset`/`--action`/`--command` address a row
      -- now. An asset row is served by the endpoint, so it is a transport case;
      -- the two action tables are not, so they are refused here, with the plugin
      -- issue that has to land first, before any request is sent.
      { name = "an asset row without a server",
        cmd = { noun = "select", target = { asset = "intro.mp4" } },
        code = 4, hint = "httpServer = true" },
      { name = "the action table is not served yet",
        cmd = { noun = "select", target = { action = "page" } },
        code = 4, hint = "httpServer = true" },
      -- actionCommandTable is served since kwik5-plugin#52, so `--action` alone reaches
      -- the transport and the diagnosis is the missing server, not a refusal
      { name = "the action table is served",
        cmd = { noun = "select", target = { action = "autoPlay" } },
        code = 4, hint = "httpServer = true" },
      -- the props/command widgets are not rows at all (§4.10 rule 1): they are a
      -- side effect of selecting a row, so the refusal is a usage error naming
      -- the spelling that does reach it
      { name = "the props table is not a row",
        cmd = { noun = "select", target = { layer = "hero" },
          flags = { table = "actionCommandPropsTable" } },
        code = 1, match = "actionCommandPropsTable is not a row to select",
        hint = "%-%-command <name>" },
      -- a D13 address names a row in one table, so a --table naming another is a
      -- contradiction, not an override (a different table beside --layer is a
      -- spelling, and stays legal: test/go/editor_live_test.go "another table")
      { name = "a table that contradicts the asset address",
        cmd = { noun = "select", target = { asset = "intro.mp4" },
          flags = { table = "bookTable" } },
        code = 1, match = "%-%-asset intro%.mp4 names a row in assetTable, not bookTable",
        hint = "drop %-%-table" },
      { name = "two addresses",
        cmd = { noun = "select", target = { layer = "hero", asset = "videos/intro.mp4" } },
        code = 1, match = "select was given two addresses" },

      -- D14 (docs/EDITOR.md §4.11): the action panel's two editing surfaces are
      -- addressed by --table plus a command class, and the endpoint serves neither
      -- yet, so every form is refused with kwik5-plugin#47 before a request is
      -- sent — in either mode, since --new records the flow and changes neither
      -- the code nor the shape of the answer.
      { name = "commandView is not served yet",
        cmd = { noun = "select", target = { class = "page.autoPlay" },
          flags = { table = "commandView" } },
        code = 4, hint = "httpServer = true" },
      { name = "commandbox is not served yet",
        cmd = { noun = "select", target = { class = "page.autoPlay" },
          flags = { table = "commandbox", index = 1 } },
        code = 4, hint = "httpServer = true" },
      { name = "the create flow is refused the same way",
        cmd = { noun = "select", target = { class = "page.autoPlay" },
          flags = { table = "commandView", new = true } },
        code = 4, hint = "httpServer = true" },
      -- `--index` addresses an entry inside a commandbox class; `commandView`'s rows
      -- are the classes, so it is a usage error there rather than a dropped flag
      { name = "an index is not a commandView address",
        cmd = { noun = "select", target = { class = "page.autoPlay" },
          flags = { table = "commandView", index = 1 } },
        code = 1, match = "%-%-index picks an entry inside a commandbox class" },

      -- D15 (docs/EDITOR.md §4.12): a selector bar's rows are tabs, addressed by
      -- --tab. The endpoint serves all three bars, so the offline answer is the
      -- missing server, not a refusal — the tabs cannot be resolved without it.
      { name = "a tab without a server",
        cmd = { noun = "select", target = { tab = "Audio" } },
        code = 4, hint = "httpServer = true" },
      { name = "a tab on another bar",
        cmd = { noun = "select", target = { tab = "Layer" },
          flags = { table = "componentSelector" } },
        code = 4, hint = "httpServer = true" },
      -- --tab is the one address that names three tables, so a bar is never a
      -- contradiction; a non-bar still is (the asset refusal above, same shape)
      { name = "a table that is not a selector bar",
        cmd = { noun = "select", target = { tab = "Audio" },
          flags = { table = "bookTable" } },
        code = 1, match = "%-%-tab Audio names a row in assetsSelector, not bookTable",
        hint = "a tab lives in a selector bar" },
      { name = "a tab needs no --table",
        cmd = { noun = "select", target = { tab = "audios" } },
        code = 4, hint = "httpServer = true" },
    },
  },
  {
    row = "select-book",
    live = "test/go/editor_live_test.go",
    failure = { name = "no server configured", cmd = { noun = "select-book", target = { book = "B" } },
      code = 4, hint = "httpServer = true" },
  },
  {
    row = "select-page",
    live = "test/go/editor_live_test.go",
    failure = { name = "no server configured", cmd = { noun = "select-page", target = { page = "page1" } },
      code = 4, hint = "httpServer = true" },
  },
  {
    row = "right-click",
    live = "test/go/editor_live_test.go",
    failure = { name = "no server configured", cmd = { noun = "right-click", target = { layer = "bg" } },
      code = 4, hint = "httpServer = true" },
    extra = {
      { name = "no address", cmd = { noun = "right-click" }, code = 1,
        match = "right%-click has no row" },
      -- right-click shares `select`'s addressing, so it shares its refusals
      { name = "the action table is not served yet",
        cmd = { noun = "right-click", target = { action = "page" } },
        code = 4, hint = "httpServer = true" },
      { name = "two addresses",
        cmd = { noun = "right-click", target = { layer = "hero", action = "page" } },
        code = 1, match = "right%-click was given two addresses" },
    },
  },
  {
    row = "interact",
    live = "test/go/editor_live_test.go",
    failure = { name = "no server configured", cmd = { noun = "interact", args = { layer = "bg", channel = "tap" } },
      code = 4, hint = "httpServer = true" },
    extra = {
      { name = "an unknown channel", cmd = { noun = "interact", args = { layer = "bg", channel = "mouse" } },
        code = 1, match = "unknown channel mouse" },
    },
  },
  {
    row = "screenshot",
    live = "test/go/editor_live_test.go",
    failure = { name = "no server configured", cmd = { noun = "screenshot" },
      code = 4, hint = "httpServer = true" },
  },
}

-- ---------------------------------------------------------------------------
-- the runner
-- ---------------------------------------------------------------------------

-- row_command(row) -> the happy command, with `against = "SELF"` resolved to
-- the fixture's own root (`layer diff`/`command diff` are read-only comparisons)
local function row_command(row)
  local cmd = row.cmd
  if cmd.flags and cmd.flags.against == "SELF" then
    return { noun = cmd.noun, verb = cmd.verb, target = cmd.target,
      flags = { against = E.root } }
  end
  return cmd
end

-- run(row) -> the happy result, with the row's own fixture state
local function run(row)
  fresh()
  return E.dispatch(row_command(row))
end

-- check_happy(row) — dispatch the row's happy command and hand the result to its
-- own check, prefixed with the row so a failure names the row
local function check_happy(row)
  local result = run(row)
  lunatest.assert_equal(true, result.ok, row.row .. ": ok")
  lunatest.assert_equal(row.cmd.noun .. (row.cmd.verb and ("." .. row.cmd.verb) or ""), result.cmd,
    row.row .. ": cmd")
  local ok, err = pcall(row.check, result)
  if not ok then
    error(row.row .. ": " .. tostring(err), 0)
  end
end

-- check_failure(row, case) — a diagnosed failure: the code, and the message when
-- the row's own string is stable
local function check_failure(row, case)
  fresh()
  local cmd = case.cmd
  if case.code == 0 then
    -- a miss this row reports instead of raising
    local result = E.dispatch(cmd)
    lunatest.assert_equal(true, result.ok, row.row .. ": " .. case.name)
    if case.check then
      local ok, err = pcall(case.check, result)
      if not ok then
        error(row.row .. ": " .. tostring(err), 0)
      end
    end
    return
  end

  local result = E.expect(case.code, function() return E.dispatch(cmd) end)
  if case.match then
    lunatest.assert_match(case.match, result.message, row.row .. ": " .. case.name)
  end
  if case.hint then
    lunatest.assert_match(case.hint, result.hint, row.row .. ": " .. case.name)
  end
  if case.check then
    local ok, err = pcall(case.check, result)
    if not ok then
      error(row.row .. ": " .. tostring(err), 0)
    end
  end
end

-- ---------------------------------------------------------------------------
-- tests
-- ---------------------------------------------------------------------------

function M.test_every_matrix_row_is_a_catalog_row()
  -- A dropped row would answer "unknown editor noun/command" (exit 1) instead of
  -- its own failure, and its happy case (if it has one) would never run.
  lunatest.assert_equal(28, #ROWS, "one entry per row of docs/EDITOR.md §4.7")
  for _, row in ipairs(ROWS) do
    lunatest.assert_equal("string", type(row.row), "a row is named")
    lunatest.assert_true(row.failure ~= nil, row.row .. ": has a diagnosed failure")
    if row.cmd then
      lunatest.assert_equal("function", type(row.check), row.row .. ": has a happy check")
    else
      lunatest.assert_equal("string", type(row.live), row.row .. ": names where its happy half lives")
    end
  end
end

function M.test_every_row_has_a_happy_result()
  for _, row in ipairs(ROWS) do
    if row.cmd and can_run(row) then
      check_happy(row)
    end
  end
end

function M.test_every_row_has_a_diagnosed_failure()
  for _, row in ipairs(ROWS) do
    check_failure(row, row.failure)
    for _, case in ipairs(row.extra or {}) do
      if not (case.template and not HAVE_TEMPLATES) then
        check_failure(row, case)
      end
    end
  end
end

function M.test_every_offline_row_is_exit_9_without_a_project()
  local root = E.path("matrix-no-project")
  kwik.fs.rm_rf(root)
  kwik.fs.mkdir(root)

  -- The row's own valid command, not its failure case: a failure about the verb
  -- is a usage error before the project is looked at at all.
  for _, row in ipairs(ROWS) do
    if row.cmd then
      local err = E.expect(9, function() return E.dispatch(row_command(row), root) end)
      lunatest.assert_match("not a kwik project", err.message, row.row .. ": not a project")
    end
  end

  kwik.fs.rm_rf(root)
end

function M.test_the_live_rows_carry_the_url_hint_when_offline()
  -- The happy half of a live row is the stub server (test/go/editor_live_test.go);
  -- offline, the row must say what is missing, not build a nil URL.
  for _, row in ipairs(ROWS) do
    if row.live then
      fresh()
      local err = E.expect(4, function() return E.dispatch(row.failure.cmd) end)
      lunatest.assert_match("--url", err.hint, row.row .. ": the hint names --url")
      lunatest.assert_match("httpServer = true", err.hint, row.row .. ": the hint names the switch")
      lunatest.assert_match("test/go/editor_live_test.go", row.live, row.row .. ": names its happy half")
    end
  end
end

-- The three rows `layer add` and `command add|set` make their happy case with a
-- plugin template tree (docs/EDITOR-TESTING.md §2.1). Without the reference
-- checkout that is a skip with its reason, not a silent pass.
function M.test_the_render_rows_have_the_plugin_tree()
  if HAVE_TEMPLATES then
    return
  end
  lunatest.skip("plugin templates not found: " .. TEMPLATE .. " (set KWIK_SAMPLE_BOOKS)")
end

-- ---------------------------------------------------------------------------
-- §3.2's write-row columns: --dry-run and idempotence, for every write row
-- ---------------------------------------------------------------------------
--
-- `again` is what a second, identical dispatch does: `noop` is `changed = false`
-- with the tree untouched (docs/EDITOR.md §4.2.6), `conflict` is exit 3 with the
-- tree untouched — the target already exists (or no longer does), which is the
-- row's documented verdict, not a silent second write.

local WRITES = {
  { row = "layer.set", again = "noop",
    cmd = { noun = "layer", verb = "set", target = { layer = "hero", page = "page1" }, args = { width = 200 } } },
  { row = "class.set", again = "noop",
    cmd = { noun = "class", verb = "set", target = { layer = "hero", class = "video", page = "page1" }, args = { filename = "intro.mp4" } } },
  { row = "layer.remove", again = "conflict",
    cmd = { noun = "layer", verb = "remove", target = { layer = "hero", page = "page1" } } },
  { row = "layer.add", again = "conflict", template = true,
    cmd = { noun = "layer", verb = "add", target = { layer = "scratch", page = "page1" } } },
  { row = "command.add", again = "conflict", template = true,
    cmd = { noun = "command", verb = "add", target = { command = "actWitch", page = "page1" },
      args = { actions = '[{"command":"animation.play","options":{}}]' } } },
  { row = "command.set", again = "noop", template = true,
    cmd = { noun = "command", verb = "set", target = { command = "onTap", page = "page1" },
      args = { actions = '[{"command":"animation.play","options":{}}]' } } },
  { row = "command.remove", again = "conflict",
    cmd = { noun = "command", verb = "remove", target = { command = "onTap", page = "page1" } } },
  { row = "asset.link", again = "noop",
    cmd = { noun = "asset", verb = "link", target = { class = "video", layer = "hero", asset = "videos/intro.mp4" } } },
  { row = "asset.unlink", again = "conflict",
    cmd = { noun = "asset", verb = "unlink", target = { class = "video", layer = "hero", asset = "videos/intro.mp4" } } },
  { row = "asset.sync", again = "noop",
    cmd = { noun = "asset", verb = "sync", target = { book = "B" } } },
}

local function with_dry_run(cmd)
  local flags = {}
  for key, value in pairs(cmd.flags or {}) do
    flags[key] = value
  end
  flags.dryRun = true
  return { noun = cmd.noun, verb = cmd.verb, target = cmd.target, args = cmd.args, flags = flags }
end

-- ---------------------------------------------------------------------------
-- §3.1's determinism column
-- ---------------------------------------------------------------------------

local WRITE_ROWS = {}
for _, row in ipairs(WRITES) do
  WRITE_ROWS[row.row] = true -- a dispatch key (`noun.verb`)
end

function M.test_every_inspect_row_is_deterministic()
  for _, row in ipairs(ROWS) do
    local key = row.cmd and (row.cmd.noun .. (row.cmd.verb and ("." .. row.cmd.verb) or "")) or nil
    if key and not WRITE_ROWS[key] then
      fresh()
      local first = E.dispatch(row_command(row))
      local second = E.dispatch(row_command(row))
      lunatest.assert_equal(kwik.json_encode(first.data), kwik.json_encode(second.data),
        row.row .. ": two dispatches of the same command agree")
      lunatest.assert_equal(false, first.changed, row.row .. ": an inspect row changes nothing")
      lunatest.assert_equal(false, second.changed, row.row .. ": an inspect row changes nothing")
    end
  end
end

function M.test_every_write_row_honours_dry_run()
  for _, row in ipairs(WRITES) do
    if can_run(row) then
      fresh()

      local first = E.dispatch(row.cmd)
      lunatest.assert_equal(true, first.changed, row.row .. ": the write row changes the tree")

      fresh()
      local before = E.serialize()
      local planned = E.dispatch(with_dry_run(row.cmd))
      lunatest.assert_equal(false, planned.changed, row.row .. ": a dry run reports changed = false")
      local same, why = E.same_tree(before, E.serialize())
      lunatest.assert_equal(true, same, row.row .. ": a dry run wrote nothing (" .. why .. ")")
    end
  end
end

function M.test_every_write_row_is_idempotent_or_conflicts_the_second_time()
  for _, row in ipairs(WRITES) do
    if can_run(row) then
      fresh()
      lunatest.assert_equal(true, E.dispatch(row.cmd).changed, row.row .. ": the first dispatch writes")
      local after_first = E.serialize()

      if row.again == "noop" then
        local second = E.dispatch(row.cmd)
        lunatest.assert_equal(false, second.changed, row.row .. ": the second dispatch is a no-op")
      else
        local err = E.expect(3, function() return E.dispatch(row.cmd) end)
        lunatest.assert_equal("string", type(err.message), row.row .. ": the conflict says why")
      end

      local same, why = E.same_tree(after_first, E.serialize())
      lunatest.assert_equal(true, same, row.row .. ": the second dispatch wrote nothing (" .. why .. ")")
    end
  end
end

return M
