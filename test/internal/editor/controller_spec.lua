--- controller_spec.lua
-- `lua/lib/editor_controller.lua` — the offline command layer: attach/dispatch,
-- target normalization, the result/raise contract and the write derivation
-- (docs/EDITOR.md §4, docs/EDITOR-TESTING.md §3.1–3.3).
--
-- The "one writer" equality lives in equality_spec.lua; this suite is the unit
-- layer, so it asserts shape, flags and codes rather than whole documents.

local E = require("editor_support")

local scene = require("lib.scene")

local M = {}

E.suite(M)

-- scene_names(path) -> "bg,readMe,hero" (the scene's own order)
local function scene_names(path)
  local names = {}
  for _, entry in ipairs(scene.parse(kwik.fs.read(path)) or {}) do
    names[#names + 1] = entry.name
  end
  return table.concat(names, ",")
end

-- ---------------------------------------------------------------------------
-- lifecycle
-- ---------------------------------------------------------------------------

function M.test_attach_needs_a_project_root()
  local Editor = require("lib.editor_controller")
  local err = E.expect(1, function() return Editor.attach(nil) end)
  lunatest.assert_match("context", err.message)

  err = E.expect(1, function() return Editor.attach({}) end)
  lunatest.assert_match("ctx.project", err.message)
end

function M.test_a_directory_that_is_not_a_project_is_exit_9()
  local root = E.path("no-project")
  kwik.fs.rm_rf(root)
  kwik.fs.mkdir(root)

  local err = E.expect(9, function() return E.controller(root):state() end)
  lunatest.assert_match("not a kwik project", err.message)
  lunatest.assert_match("kwik new", err.hint)

  kwik.fs.rm_rf(root)
end

function M.test_an_unknown_noun_or_verb_is_a_usage_error()
  local ed = E.controller()
  local err = E.expect(1, function() return ed:dispatch{ noun = "widget" } end)
  lunatest.assert_match("unknown editor noun widget", err.message)
  lunatest.assert_match("state", err.hint)

  err = E.expect(1, function() return ed:dispatch{ noun = "layer", verb = "explode" } end)
  lunatest.assert_match("unknown editor command layer%.explode", err.message)
  lunatest.assert_match("remove", err.hint)

  -- `state` is the one row without a verb
  E.expect(1, function() return ed:dispatch{ noun = "state", verb = "list" } end)

  err = E.expect(1, function() return ed:dispatch("state") end)
  lunatest.assert_match("command table", err.message)
end

function M.test_dispatch_never_prints()
  E.reset()
  local out = {}
  local real_print = print
  print = function(...) out[#out + 1] = table.concat({ ... }, "\t") end
  local ed = E.controller()
  local ok, result = pcall(ed.dispatch, ed, { noun = "layer", verb = "list" })
  print = real_print

  lunatest.assert_equal(true, ok, tostring(result))
  lunatest.assert_equal("", table.concat(out, "\n"))
  lunatest.assert_equal(0, #result.warnings)
end

-- ---------------------------------------------------------------------------
-- inspect: state, book, page
-- ---------------------------------------------------------------------------

function M.test_state_reports_the_books_pages_and_the_selection()
  E.reset()
  local result = E.dispatch{ noun = "state" }

  lunatest.assert_equal(true, result.ok)
  lunatest.assert_equal("state", result.cmd)
  lunatest.assert_equal(false, result.changed)
  lunatest.assert_equal("B", result.target.book)

  -- the selection is `env.book`/`env.page` when the target does not name one
  lunatest.assert_equal("B", result.data.book)
  lunatest.assert_equal("page1", result.data.page)
  lunatest.assert_equal(1, #result.data.books)
  lunatest.assert_equal("B", result.data.books[1].book)
  lunatest.assert_equal("page1", result.data.books[1].pages[1].name)
  lunatest.assert_equal(true, result.data.books[1].pages[1].inIndex)
  lunatest.assert_equal(true, result.data.books[1].pages[1].onDisk)
  lunatest.assert_equal("page2", result.data.books[1].pages[2].name)

  -- a clean project states itself without a warning (docs/EDITOR-TESTING §3.3)
  lunatest.assert_equal(0, #result.warnings)
end

function M.test_state_takes_an_addressed_page_as_the_selection()
  E.reset()
  local result = E.dispatch{ noun = "state", target = { page = "page2" } }
  lunatest.assert_equal("page2", result.target.page)
  lunatest.assert_equal("page2", result.data.page)
end

function M.test_list_book_is_the_books_and_their_pages()
  E.reset()
  local result = E.controller():list("book")

  lunatest.assert_equal("book.list", result.cmd)
  lunatest.assert_equal(false, result.changed)
  lunatest.assert_equal(1, #result.data)
  lunatest.assert_equal("B", result.data[1].book)
  lunatest.assert_equal(2, #result.data[1].pages)
  lunatest.assert_equal("page2", result.data[1].pages[2].name)
end

function M.test_list_page_reports_the_selected_books_pages()
  E.reset()
  local result = E.controller():list("page")

  lunatest.assert_equal("page.list", result.cmd)
  lunatest.assert_equal("B", result.data.book)
  lunatest.assert_equal("page1", result.data.pages[1].name)
  lunatest.assert_equal(true, result.data.pages[1].inIndex)
  lunatest.assert_equal(true, result.data.pages[1].onDisk)
end

-- ---------------------------------------------------------------------------
-- inspect: layer, class
-- ---------------------------------------------------------------------------

function M.test_layer_list_reads_every_page_by_default()
  E.reset()
  local result = E.dispatch{ noun = "layer", verb = "list" }

  lunatest.assert_equal(false, result.changed)
  lunatest.assert_equal(2, #result.data.pages)

  local names = {}
  for _, layer in ipairs(result.data.pages[1].layers) do
    names[#names + 1] = layer.name
  end
  lunatest.assert_equal("bg,readMe,readMe/en,hero", table.concat(names, ","))
end

function M.test_layer_list_with_the_page_in_the_target_reads_one_page()
  E.reset()
  local result = E.dispatch{ noun = "layer", verb = "list", target = { page = "page2" } }

  lunatest.assert_equal(1, #result.data.pages)
  lunatest.assert_equal("page2", result.data.pages[1].page)
  lunatest.assert_equal("bg", result.data.pages[1].layers[1].name)
end

function M.test_layer_get_reports_the_files_of_a_layer()
  E.reset()
  local result = E.dispatch{ noun = "layer", verb = "get", target = { layer = "hero" } }

  lunatest.assert_equal("layer.get", result.cmd)
  lunatest.assert_equal(false, result.changed)
  lunatest.assert_equal(2, #result.data.pages)
  lunatest.assert_equal("page1", result.data.pages[1].page)
  lunatest.assert_equal(true, result.data.pages[1].present)
  lunatest.assert_equal(false, result.data.pages[2].present)

  local kinds = {}
  for _, file in ipairs(result.data.pages[1].files) do
    kinds[#kinds + 1] = file.kind
    -- the sources are presentation (`--content`), never the report
    lunatest.assert_equal(nil, file.src)
  end
  lunatest.assert_equal("code,properties,class:video", table.concat(kinds, ","))

  -- the class's M.actions against the page's commands
  lunatest.assert_equal(1, #result.data.pages[1].actions)
  lunatest.assert_equal("ok", result.data.pages[1].actions[1].status)
end

function M.test_layer_get_summary_carries_the_class_summary()
  E.reset()
  local result = E.dispatch{
    noun = "layer", verb = "get",
    target = { layer = "hero", class = "video" },
    flags = { summary = true },
  }

  local summary
  for _, entry in ipairs(result.data.pages[1].summaries) do
    if entry.kind == "class:video" then
      summary = entry.summary
    end
  end
  lunatest.assert_equal("table", type(summary))

  local props = {}
  for _, pair in ipairs(summary.properties) do
    props[pair.key] = pair.source
  end
  lunatest.assert_equal("", props.filename)
  lunatest.assert_equal("videos", props.folder)
  lunatest.assert_equal(1, #summary.actions)
end

-- `class get` is `layer get --class <c> --summary`: the class's own summary.
function M.test_class_get_is_the_class_summary()
  E.reset()
  local result = E.dispatch{ noun = "class", verb = "get", target = { layer = "hero", class = "video" } }

  lunatest.assert_equal("class.get", result.cmd)
  lunatest.assert_equal(false, result.changed)

  local summary
  for _, entry in ipairs(result.data.pages[1].summaries) do
    if entry.kind == "class:video" then
      summary = entry.summary
    end
  end
  local props = {}
  for _, pair in ipairs(summary.properties) do
    props[pair.key] = pair.source
  end
  lunatest.assert_equal("videos", props.folder)
end

function M.test_class_get_needs_a_layer_and_a_class()
  local ed = E.controller()
  lunatest.assert_match("layer the class is on",
    E.expect(1, function() return ed:dispatch{ noun = "class", verb = "get", target = { class = "video" } } end).message)
  lunatest.assert_match("needs a class",
    E.expect(1, function() return ed:dispatch{ noun = "class", verb = "get", target = { layer = "hero" } } end).message)
end

function M.test_layer_diff_against_the_project_itself_finds_nothing()
  E.reset()
  local result = E.dispatch{
    noun = "layer", verb = "diff",
    target = { layer = "hero" },
    flags = { against = E.root },
  }

  lunatest.assert_equal("layer.diff", result.cmd)
  lunatest.assert_equal(0, result.data.differing)
end

function M.test_layer_diff_without_against_is_a_usage_error()
  E.reset()
  local err = E.expect(1, function()
    return E.dispatch{ noun = "layer", verb = "diff", target = { layer = "hero" } }
  end)
  lunatest.assert_match("--against", err.message)
end

-- ---------------------------------------------------------------------------
-- inspect: command, asset
-- ---------------------------------------------------------------------------

function M.test_command_list_reports_the_module_and_the_model()
  E.reset()
  local result = E.dispatch{ noun = "command", verb = "list" }

  lunatest.assert_equal("command.list", result.cmd)
  lunatest.assert_equal(false, result.changed)
  lunatest.assert_equal("B", result.data.book)
  local commands = result.data.pages[1].commands
  lunatest.assert_equal(1, #commands)
  lunatest.assert_equal("onTap", commands[1].name)
  lunatest.assert_equal(true, commands[1].module)
  lunatest.assert_equal(true, commands[1].model)
end

function M.test_command_diff_against_the_project_itself_finds_nothing()
  E.reset()
  local result = E.dispatch{
    noun = "command", verb = "diff",
    target = { command = "onTap" },
    flags = { against = E.root },
  }

  lunatest.assert_equal(0, result.data.differing)
end

function M.test_asset_show_reads_the_model_and_its_links()
  E.reset()
  local result = E.dispatch{ noun = "asset", verb = "show", target = { book = "B" } }

  lunatest.assert_equal("asset.show", result.cmd)
  lunatest.assert_equal(false, result.changed)
  lunatest.assert_equal("B", result.data.book)
  lunatest.assert_equal("assets/model.lua", result.data.model)

  local sections = {}
  for _, section in ipairs(result.data.sections) do
    sections[#sections + 1] = section.name
  end
  lunatest.assert_equal("videos,images", table.concat(sections, ","))
end

function M.test_asset_check_reports_a_finding_without_raising()
  E.reset()
  local result = E.dispatch{ noun = "asset", verb = "check", target = { book = "B" } }

  lunatest.assert_equal(false, result.data.clean)
  lunatest.assert_gte(1, result.data.counts.stale)
end

-- ---------------------------------------------------------------------------
-- edit
-- ---------------------------------------------------------------------------

function M.test_layer_set_writes_the_property_and_reports_changed()
  E.reset()
  local result = E.dispatch{
    noun = "layer", verb = "set",
    target = { layer = "hero", page = "page1" },
    args = { width = 200, alpha = 0.5, visible = true },
  }

  lunatest.assert_equal(true, result.changed)
  lunatest.assert_equal("layer.set", result.cmd)

  local page = result.data.pages[1]
  lunatest.assert_equal("page1", page.page)
  lunatest.assert_equal(true, page.created)
  -- the property map is written in key order, whatever order JSON arrived in
  local keys = {}
  for _, pair in ipairs(page.keys) do
    keys[#keys + 1] = pair.key
  end
  lunatest.assert_equal("alpha,visible,width", table.concat(keys, ","))

  local src = kwik.fs.read(E.layer_path("hero_properties"))
  lunatest.assert_match("width = 200", src)
  lunatest.assert_match("alpha = 0.5", src)
  lunatest.assert_match("visible = true", src)
end

function M.test_layer_set_dry_run_reports_the_plan_and_writes_nothing()
  E.reset()
  local before = E.serialize()

  local result = E.dispatch{
    noun = "layer", verb = "set",
    target = { layer = "hero", page = "page1" },
    args = { width = 200 },
    flags = { dryRun = true },
  }

  lunatest.assert_equal(false, result.changed)
  lunatest.assert_equal(true, result.data.dry_run)
  lunatest.assert_equal("200", result.data.pages[1].keys[1].source)

  local same, why = E.same_tree(before, E.serialize())
  lunatest.assert_equal(true, same, why)
end

function M.test_layer_set_twice_is_a_no_op()
  E.reset()
  local cmd = {
    noun = "layer", verb = "set",
    target = { layer = "hero", page = "page1" },
    args = { width = 200 },
  }
  lunatest.assert_equal(true, E.dispatch(cmd).changed)

  local after_first = E.serialize()
  local second = E.dispatch(cmd)
  lunatest.assert_equal(false, second.changed)

  local same, why = E.same_tree(after_first, E.serialize())
  lunatest.assert_equal(true, same, why)
end

function M.test_layer_set_unset_removes_the_key()
  E.reset()
  E.dispatch{
    noun = "layer", verb = "set",
    target = { layer = "hero", page = "page1" },
    args = { width = 200, height = 100 },
  }

  local result = E.dispatch{
    noun = "layer", verb = "set",
    target = { layer = "hero", page = "page1" },
    flags = { unset = { "width" } },
  }

  lunatest.assert_equal(true, result.changed)
  local src = kwik.fs.read(E.layer_path("hero_properties"))
  lunatest.assert_match("width = nil", src)
  lunatest.assert_match("height = 100", src)
end

function M.test_class_set_writes_the_class_file()
  E.reset()
  local result = E.dispatch{
    noun = "class", verb = "set",
    target = { layer = "hero", class = "video", page = "page1" },
    args = { filename = "intro.mp4" },
  }

  lunatest.assert_equal(true, result.changed)
  lunatest.assert_equal("class.set", result.cmd)
  lunatest.assert_equal(E.layer_path("hero_video"), result.data.pages[1].file)
  lunatest.assert_match('filename = "intro%.mp4"', kwik.fs.read(E.layer_path("hero_video")))
end

function M.test_class_set_is_layer_set_with_the_class_option()
  E.reset()
  local ed = E.controller()
  local result = ed:set({ layer = "hero", class = "video", page = "page1" }, { folder = "clips" })
  lunatest.assert_equal("class.set", result.cmd)
  lunatest.assert_match('folder = "clips"', kwik.fs.read(E.layer_path("hero_video")))
end

function M.test_layer_remove_deletes_the_layer_and_its_scene_entry()
  E.reset()
  local result = E.dispatch{
    noun = "layer", verb = "remove",
    target = { layer = "hero", page = "page1" },
  }

  lunatest.assert_equal(true, result.changed)
  lunatest.assert_equal(false, kwik.fs.exists(E.layer_path("hero")))
  lunatest.assert_equal(false, kwik.fs.exists(E.layer_path("hero_video")))
  lunatest.assert_equal("bg,readMe", scene_names(E.scene_path()))
end

function M.test_command_remove_deletes_the_module_and_the_model()
  E.reset()
  local result = E.dispatch{
    noun = "command", verb = "remove",
    target = { command = "onTap", page = "page1" },
  }

  lunatest.assert_equal(true, result.changed)
  lunatest.assert_equal(2, #result.data.pages[1].files)
  lunatest.assert_equal(false, kwik.fs.exists(E.app() .. "/commands/page1/onTap.lua"))
  lunatest.assert_equal(false, kwik.fs.exists(E.app() .. "/models/page1/commands/onTap.json"))
end

function M.test_asset_sync_repopulates_the_registry_and_reports_changed()
  E.reset()
  kwik.fs.write(E.model_path(), "local M = {\n  images = {\n  },\n}\nreturn M\n")

  local result = E.dispatch{ noun = "asset", verb = "sync", target = { book = "B" } }

  lunatest.assert_equal(true, result.changed)
  lunatest.assert_equal(1, result.data.registry.images)
  lunatest.assert_match("bg%.png", kwik.fs.read(E.model_path()))
end

function M.test_asset_sync_dry_run_writes_nothing()
  E.reset()
  kwik.fs.write(E.model_path(), "local M = {\n  images = {\n  },\n}\nreturn M\n")
  local before = E.serialize()

  local result = E.dispatch{
    noun = "asset", verb = "sync",
    target = { book = "B" },
    flags = { dryRun = true },
  }

  lunatest.assert_equal(false, result.changed)
  lunatest.assert_equal(true, result.data.dryRun)
  local same, why = E.same_tree(before, E.serialize())
  lunatest.assert_equal(true, same, why)
end

-- ---------------------------------------------------------------------------
-- misses and routing seams (the verbs that need a plugin template)
-- ---------------------------------------------------------------------------

function M.test_an_unknown_page_is_exit_3()
  E.reset()
  local err = E.expect(3, function()
    return E.dispatch{ noun = "layer", verb = "list", target = { page = "nope" } }
  end)
  lunatest.assert_match("nope%.lua does not exist", err.message)
  lunatest.assert_match("kwik page add", err.hint)
end

function M.test_an_unknown_command_is_exit_3()
  E.reset()
  local err = E.expect(3, function()
    return E.dispatch{ noun = "command", verb = "remove", target = { command = "nope", page = "page1" } }
  end)
  lunatest.assert_match("has no command nope", err.message)
end

function M.test_an_unknown_asset_is_exit_3()
  E.reset()
  local err = E.expect(3, function()
    return E.dispatch{
      noun = "asset", verb = "link",
      target = { class = "video", layer = "hero", asset = "videos/nope.mp4" },
    }
  end)
  lunatest.assert_match("nope%.mp4", err.message)
end

function M.test_command_add_without_an_action_list_is_a_usage_error()
  E.reset()
  local err = E.expect(1, function()
    return E.dispatch{ noun = "command", verb = "add", target = { command = "newTap", page = "page1" } }
  end)
  lunatest.assert_match("nothing to add", err.message)
end

function M.test_layer_add_reports_the_conflict_before_rendering()
  E.reset()
  local err = E.expect(3, function()
    return E.dispatch{ noun = "layer", verb = "add", target = { layer = "bg", page = "page1" } }
  end)
  lunatest.assert_match("already has a layer bg", err.message)
end

function M.test_layer_add_rejects_an_invalid_layer_name()
  E.reset()
  local err = E.expect(1, function()
    return E.dispatch{ noun = "layer", verb = "add", target = { layer = "a/b" } }
  end)
  lunatest.assert_match("invalid layer name", err.message)
end

function M.test_a_command_that_needs_its_address_says_so()
  local ed = E.controller()
  lunatest.assert_match("which pages%?",
    E.expect(1, function()
      return ed:dispatch{ noun = "layer", verb = "set", target = { layer = "hero" }, args = { width = 1 } }
    end).message)
end

-- ---------------------------------------------------------------------------
-- addressing (docs/EDITOR.md §4.3, §4.2.2)
-- ---------------------------------------------------------------------------

function M.test_a_nested_layer_is_addressed_by_its_scene_path()
  E.reset()
  local result = E.dispatch{ noun = "layer", verb = "get", target = { layer = "readMe/en" } }

  lunatest.assert_equal("readMe/en", result.target.layer)
  lunatest.assert_equal("readMe/en", result.data.layer)
  lunatest.assert_equal(true, result.data.pages[1].present)
end

function M.test_a_bare_child_alias_resolves_to_the_scene_path()
  E.reset()
  local result = E.dispatch{ noun = "layer", verb = "get", target = { layer = "en" } }

  lunatest.assert_equal("readMe/en", result.target.layer)
  lunatest.assert_equal("readMe/en", result.data.layer)
  lunatest.assert_equal(true, result.data.pages[1].present)
end

function M.test_a_row_label_is_stripped_before_addressing()
  E.reset()
  local result = E.dispatch{ noun = "layer", verb = "get", target = { layer = "├ en " } }

  lunatest.assert_equal("readMe/en", result.target.layer)
  lunatest.assert_equal(true, result.data.pages[1].present)
end

function M.test_a_top_level_name_is_not_alias_resolved()
  E.reset()
  local result = E.dispatch{ noun = "layer", verb = "get", target = { layer = " bg " } }

  lunatest.assert_equal("bg", result.target.layer)
  lunatest.assert_equal(true, result.data.pages[1].present)
end

function M.test_the_page_in_the_target_resolves_the_alias()
  E.reset()
  local result = E.dispatch{
    noun = "layer", verb = "get",
    target = { layer = "en", page = "page1" },
  }

  lunatest.assert_equal("readMe/en", result.target.layer)
  lunatest.assert_equal(1, #result.data.pages)
  lunatest.assert_equal("page1", result.data.pages[1].page)
end

function M.test_a_bare_name_that_is_not_a_child_stays_as_typed()
  E.reset()
  -- page2 has no nested layer, so a bare child there is not an address
  local result = E.dispatch{
    noun = "layer", verb = "get",
    target = { layer = "en", page = "page2" },
  }

  lunatest.assert_equal("en", result.target.layer)
  lunatest.assert_equal(false, result.data.pages[1].present)
end

function M.test_arguments_override_the_target()
  E.reset()
  local result = E.dispatch{
    noun = "layer", verb = "get",
    target = { layer = "bg" },
    args = { layer = "hero" },
  }

  lunatest.assert_equal("hero", result.target.layer)
  lunatest.assert_equal("hero", result.data.layer)
end

function M.test_a_missing_book_falls_back_to_env_book()
  E.reset()
  local result = E.dispatch{ noun = "layer", verb = "list", target = {} }
  lunatest.assert_equal("B", result.target.book)
end

function M.test_an_address_that_is_not_a_string_is_a_usage_error()
  local err = E.expect(1, function()
    return E.dispatch{ noun = "layer", verb = "list", target = { layer = true } }
  end)
  lunatest.assert_match("layer must be a non%-empty string", err.message)
end

function M.test_get_infers_the_noun_from_the_address()
  E.reset()
  local ed = E.controller()

  lunatest.assert_equal("layer.get", ed:get({ layer = "hero" }).cmd)
  lunatest.assert_equal("class.get", ed:get({ layer = "hero", class = "video" }).cmd)
  lunatest.assert_equal("asset.show", ed:get({ asset = "videos/intro.mp4" }).cmd)

  local err = E.expect(1, function() return ed:get({}) end)
  lunatest.assert_match("needs a layer, class or asset", err.message)
  lunatest.assert_match("there is no command get",
    E.expect(1, function() return ed:get({ command = "onTap" }) end).message)
end

-- ---------------------------------------------------------------------------
-- instance isolation (docs/EDITOR-TESTING §3.3)
-- ---------------------------------------------------------------------------

function M.test_two_editors_do_not_share_state()
  local alpha = E.build("alpha", "Alpha")
  local beta = E.build("beta", "Beta")

  local a = E.controller(alpha)
  local b = E.controller(beta)
  lunatest.assert_equal("Alpha", a:state().data.book)
  lunatest.assert_equal("Beta", b:state().data.book)

  -- a write through one instance never reaches the other's project
  lunatest.assert_equal(true, a:set({ layer = "hero", page = "page1" }, { width = 100 }).changed)
  local written = alpha .. "/Solar2D/App/Alpha/components/page1/layers/hero_properties.lua"
  local untouched = beta .. "/Solar2D/App/Beta/components/page1/layers/hero_properties.lua"
  lunatest.assert_equal(true, kwik.fs.is_file(written))
  lunatest.assert_equal(false, kwik.fs.exists(untouched))
end

return M
