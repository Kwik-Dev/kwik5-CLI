--- required_spec.lua
-- The controller's address guards and the one non-raising ask.
--
-- `layer.*`, `class.*`, `command.*` and `asset.link|unlink` used to reach the
-- ops without a name, which was a silent no-op (every page `present=false`) or a
-- raw Lua error mapped to exit 10. They are usage errors (exit 1) now, and
-- `find` is the documented ask that returns nil + a plain error instead of
-- raising (docs/EDITOR.md §4.2.3, §4.4). Reviewer P1 on A.3.

local E = require("editor_support")

local M = {}

E.suite(M)

-- the rows that need an address field, and the field they need
local NEEDS = {
  { "layer", "get", "layer" },
  { "layer", "set", "layer" },
  { "layer", "remove", "layer" },
  { "layer", "diff", "layer" },
  { "layer", "add", "layer" },
  { "command", "add", "command" },
  { "command", "set", "command" },
  { "command", "remove", "command" },
  { "command", "diff", "command" },
  { "asset", "link", "asset" },
  { "asset", "unlink", "asset" },
}

function M.test_a_missing_name_is_a_usage_error_not_exit_10()
  E.reset()
  for _, row in ipairs(NEEDS) do
    local noun, verb, field = row[1], row[2], row[3]
    local err = E.expect(1, function()
      return E.dispatch{ noun = noun, verb = verb }
    end)
    lunatest.assert_match(noun .. "%." .. verb .. " needs " .. field, err.message)
    lunatest.assert_match("address", err.hint)
  end
end

function M.test_class_rows_need_the_layer_and_the_class()
  E.reset()

  local err = E.expect(1, function()
    return E.dispatch{ noun = "class", verb = "get" }
  end)
  lunatest.assert_match("layer the class is on", err.message)

  err = E.expect(1, function()
    return E.dispatch{ noun = "class", verb = "get", target = { layer = "hero" } }
  end)
  lunatest.assert_match("needs a class", err.message)

  err = E.expect(1, function()
    return E.dispatch{ noun = "class", verb = "set", target = { layer = "hero" } }
  end)
  lunatest.assert_match("needs a class", err.message)
end

function M.test_find_returns_the_result_or_nil_and_a_code_3()
  E.reset()
  local ed = E.controller()

  local res = ed:find{ layer = "hero" }
  lunatest.assert_true(res ~= nil and res.ok == true, "an existing layer is found")
  lunatest.assert_equal("layer.get", res.cmd)

  res = ed:find{ layer = "readMe/en" }
  lunatest.assert_true(res ~= nil and res.ok == true, "a nested layer is found")

  res = ed:find{ command = "onTap" }
  lunatest.assert_true(res ~= nil and res.ok == true, "an existing command is found")

  local missing, err = ed:find{ layer = "ghost" }
  lunatest.assert_nil(missing)
  lunatest.assert_equal(3, err.code)

  missing, err = ed:find{ command = "ghost" }
  lunatest.assert_nil(missing)
  lunatest.assert_equal(3, err.code)
end

function M.test_close_is_a_noop_offline()
  E.reset()
  local ed = E.controller()
  lunatest.assert_nil(ed.live)
  ed:close()
  lunatest.assert_nil(ed.live)
end

-- ---------------------------------------------------------------------------
-- D13: the row addresses `select`/`right-click` take (docs/EDITOR.md §4.10)
-- ---------------------------------------------------------------------------
--
-- The live rows resolve their address *before* they talk to the server, so the
-- usage errors and the offline class resolution are assertable here; the body
-- they then send is `test/go/editor_live_test.go`'s (the stub endpoint). A case
-- that resolves cleanly surfaces the transport's own exit 4, which is what
-- "resolution succeeded" looks like without a Simulator.

-- A page whose two top-level classes are both `button`: the ambiguous case.
local AMBIGUOUS_PAGE = [[local sceneName = ...
--
local scene = require('controller.scene').new(sceneName, {
    components = {
      layers = {
        { readMe = { { en = { class={ "button" } } } } },
        { menu = { class = { "button" } } },
        { hero = { class = { "video" } } }
      },
      page = { }
    },
    commands = { },
    onInit = function(scene) end
})
--
return scene
]]

function M.test_a_class_alone_resolves_the_one_layer_that_carries_it()
  E.reset()
  -- `readMe/en` is the only row with class `button`, so the address resolves and
  -- the row proceeds to the transport (exit 4: no server in this suite)
  local err = E.expect(4, function()
    return E.dispatch{ noun = "select", target = { page = "page1", class = "button" } }
  end)
  lunatest.assert_match("HTTP server", err.message)

  -- without --page the class is searched across the book's pages
  err = E.expect(4, function()
    return E.dispatch{ noun = "select", target = { class = "video" } }
  end)
  lunatest.assert_match("HTTP server", err.message)
end

function M.test_a_class_alone_with_no_resolvable_book_is_a_diagnosis_not_a_crash()
  E.reset()
  -- `--class` alone has to read the book's scenes. Two books and no `env.book`
  -- means there is nothing to read yet: this used to concatenate a nil
  -- (`lib/scaffold.lua:79`) and end as an internal error, exit 10.
  kwik.fs.mkdir(E.app("SecondBook"))
  local main = kwik.fs.read(E.root .. "/Solar2D/main.lua") or ""
  kwik.fs.write(E.root .. "/Solar2D/main.lua", (main:gsub('env%.book%s*=%s*"[^"]*"\n?', "")))

  local err = E.expect(3, function()
    return E.dispatch{ noun = "select", target = { class = "button" } }
  end)
  lunatest.assert_match("cannot tell which book", err.message)
  lunatest.assert_match("several books", err.message)
  lunatest.assert_match("%-%-book", err.hint)
end

function M.test_an_ambiguous_class_is_refused_with_the_candidates()
  E.reset()
  kwik.fs.write(E.scene_path("page1"), AMBIGUOUS_PAGE)

  local err = E.expect(3, function()
    return E.dispatch{ noun = "select", target = { page = "page1", class = "button" } }
  end)
  -- the candidates are scene paths, so a nested row is named the way `--layer`
  -- spells it
  lunatest.assert_match("readMe/en", err.message)
  lunatest.assert_match("menu", err.message)
  lunatest.assert_match("--layer", err.hint)
end

function M.test_a_class_no_layer_carries_is_a_miss()
  E.reset()
  local err = E.expect(3, function()
    return E.dispatch{ noun = "select", target = { page = "page1", class = "ghost" } }
  end)
  lunatest.assert_match("no layer carries the class ghost", err.message)
end

function M.test_two_addresses_need_the_table_or_are_a_usage_error()
  E.reset()

  local err = E.expect(1, function()
    return E.dispatch{ noun = "select", target = { layer = "hero", asset = "videos/intro.mp4" } }
  end)
  lunatest.assert_match("select was given two addresses: %-%-layer and %-%-asset", err.message)
  lunatest.assert_match("assetTable %(%-%-asset%)", err.hint)

  -- --table names one of the two tables: that address is the row's
  err = E.expect(4, function()
    return E.dispatch{ noun = "select",
      target = { layer = "hero", asset = "videos/intro.mp4" },
      flags = { table = "assetTable" } }
  end)
  lunatest.assert_match("HTTP server", err.message)

  -- and a --table that names neither is still ambiguous
  err = E.expect(1, function()
    return E.dispatch{ noun = "select",
      target = { layer = "hero", asset = "videos/intro.mp4" },
      flags = { table = "bookTable" } }
  end)
  lunatest.assert_match("%-%-table bookTable does not match either address", err.message)
end

function M.test_the_address_fields_are_one_list()
  local editor_tables = require("lib.editor_tables")
  lunatest.assert_true(editor_tables.is_address("action"), "action is an address field")
  lunatest.assert_true(editor_tables.is_address("command"), "command is an address field")
  lunatest.assert_false(editor_tables.is_address("table"), "table is an option, not an address")
  -- D14's `--index` and `--new` are options too: a position is not a name and a
  -- mode is not an address (docs/EDITOR.md §4.11)
  lunatest.assert_false(editor_tables.is_address("index"), "index is an option, not an address")
  lunatest.assert_false(editor_tables.is_address("new"), "new is an option, not an address")
end

-- ---------------------------------------------------------------------------
-- D14: the action panel's two editing surfaces (docs/EDITOR.md §4.11)
-- ---------------------------------------------------------------------------
--
-- `commandView`/`commandbox` are addressed by `--table` plus a command class, in
-- either mode, and the endpoint serves neither — so every form below is the
-- refusal, exit 4 with kwik5-plugin#47, and never a request. Which exit 4 it is
-- matters: the refusal says "cannot select in", the transport says "HTTP server".

function M.test_the_command_surfaces_are_refused_with_the_plugin_issue()
  E.reset()
  local cases = {
    { table = "commandView", flags = { table = "commandView" } },
    { table = "commandbox", flags = { table = "commandbox", index = 1 } },
    -- `--new` is the create flow: it records the mode and changes neither the
    -- code nor the shape of the answer
    { table = "commandView", flags = { table = "commandView", new = true } },
    { table = "commandbox", flags = { table = "commandbox", new = true, index = 1 } },
  }
  for _, case in ipairs(cases) do
    local err = E.expect(4, function()
      return E.dispatch{ noun = "select", target = { page = "page1", class = "page.autoPlay" },
        flags = case.flags }
    end)
    lunatest.assert_match("cannot select in " .. case.table, err.message)
    lunatest.assert_match("kwik5%-plugin#47", err.hint)
  end

  -- an --index with nothing to index is the empty box §4.11 refuses to promise a
  -- success for: the hint says so before the endpoint can
  local err = E.expect(4, function()
    return E.dispatch{ noun = "select", target = { page = "page1", class = "page.autoPlay" },
      flags = { table = "commandbox", index = 1 } }
  end)
  lunatest.assert_match("an %-%-index against an empty commandbox is a miss %(exit 3%)", err.hint)
end

function M.test_a_class_alone_stays_the_layer_filter()
  E.reset()
  -- the two surfaces are named by --table and nothing else: `--class button` with no
  -- table is §4.10's layerTable filter, resolved to `readMe/en` and sent
  local err = E.expect(4, function()
    return E.dispatch{ noun = "select", target = { page = "page1", class = "button" } }
  end)
  lunatest.assert_match("HTTP server", err.message)

  -- with --table the same word is a command class, so it is refused rather than
  -- resolved against the scene — even when it also names a component class there
  err = E.expect(4, function()
    return E.dispatch{ noun = "select", target = { page = "page1", class = "video" },
      flags = { table = "commandbox" } }
  end)
  lunatest.assert_match("cannot select in commandbox", err.message)
  lunatest.assert_match("kwik5%-plugin#47", err.hint)

  -- and the two surfaces take a command class, so a layer beside them is a
  -- contradiction rather than an override
  err = E.expect(1, function()
    return E.dispatch{ noun = "select", target = { layer = "hero", class = "page.autoPlay" },
      flags = { table = "commandView" } }
  end)
  lunatest.assert_match("commandView takes a command class, not %-%-layer", err.message)

  -- a surface named with no class at all is a usage error too, not an empty
  -- address that reaches the endpoint
  err = E.expect(1, function()
    return E.dispatch{ noun = "select", flags = { table = "commandView" } }
  end)
  lunatest.assert_match("commandView needs the command class", err.message)
end

function M.test_index_is_commandbox_only_and_one_based()
  E.reset()

  -- `commandView`'s rows *are* classes, so a position inside one is meaningless
  local err = E.expect(1, function()
    return E.dispatch{ noun = "select", target = { class = "page.autoPlay" },
      flags = { table = "commandView", index = 1 } }
  end)
  lunatest.assert_match("%-%-index picks an entry inside a commandbox class, not commandView",
    err.message)

  -- nor is it a fifth address the other tables read: a flag no table takes is a
  -- usage error, never a dropped flag
  err = E.expect(1, function()
    return E.dispatch{ noun = "select", target = { layer = "hero" }, flags = { index = 1 } }
  end)
  lunatest.assert_match("not layerTable", err.message)

  -- 1-based: entry 1 is the first one in the class
  err = E.expect(1, function()
    return E.dispatch{ noun = "select", target = { class = "page.autoPlay" },
      flags = { table = "commandbox", index = 0 } }
  end)
  lunatest.assert_match("1%-based", err.message)
end

function M.test_new_is_only_the_action_panels_create_flow()
  E.reset()
  local err = E.expect(1, function()
    return E.dispatch{ noun = "select", target = { layer = "hero" }, flags = { new = true } }
  end)
  lunatest.assert_match("%-%-new is the action panel's create flow, not layerTable", err.message)
end

return M
