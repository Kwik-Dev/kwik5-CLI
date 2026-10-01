--- page_rename_spec.lua
-- `kwik page rename` — the five paths a page owns, the scene name, `env.page` and
-- every `<page>/<layer>` reference (SPEC.md §21.4).

local S = require("rename_support")
local M = {}

S.suite(M)

local NEW = "cover"

local function scene_name(path)
  local src = S.read(path)
  return src and src:match("sceneName")
end

function M.test_renames_the_five_paths_models_included()
  S.reset()
  lunatest.assert_equal(0, S.run({ "page", "rename", S.PAGE, NEW, "--book", S.BOOK, "--project", S.root }))

  -- the five, in the order `page remove` lists them (gap 21.2.1: models/ was
  -- the one the editor's rename_page never touched)
  lunatest.assert_false(S.exists(S.scene_path(S.PAGE)))
  lunatest.assert_false(S.exists(S.book_dir() .. "/components/" .. S.PAGE))
  lunatest.assert_false(S.exists(S.book_dir() .. "/commands/" .. S.PAGE))
  lunatest.assert_false(S.exists(S.book_dir() .. "/models/" .. S.PAGE))
  lunatest.assert_false(S.exists(S.images_dir(S.PAGE)))

  lunatest.assert_true(S.is_file(S.scene_path(NEW)))
  lunatest.assert_true(S.is_file(S.book_dir() .. "/components/" .. NEW .. "/layers/hat.lua"))
  lunatest.assert_true(S.is_file(S.book_dir() .. "/components/" .. NEW .. "/groups/gp_hat.lua"))
  lunatest.assert_true(S.is_file(S.book_dir() .. "/commands/" .. NEW .. "/actHat.lua"))
  lunatest.assert_true(S.is_file(S.book_dir() .. "/models/" .. NEW .. "/commands/actHat.json"))
  lunatest.assert_true(S.is_file(S.images_dir(NEW) .. "/hat.png"))
  lunatest.assert_true(S.is_file(S.images_dir(NEW) .. "/hat@2x.png"))

  -- page2 is not the page being renamed
  lunatest.assert_true(S.is_file(S.scene_path(S.PAGE2)))
  lunatest.assert_true(S.is_file(S.layers_dir(S.PAGE2) .. "/Layer_1.lua"))
  lunatest.assert_equal("sceneName", scene_name(S.scene_path(NEW)))

  lunatest.assert_equal(0, #S.bak_files())
end

function M.test_updates_the_index_scene_name_in_place()
  S.reset()
  lunatest.assert_equal(0, S.run({ "page", "rename", S.PAGE, NEW, "--book", S.BOOK, "--project", S.root }))

  local index = S.read(S.index_path())
  lunatest.assert_true(index:find('"' .. NEW .. '"', 1, true) ~= nil, "the new name is not in index.lua")
  lunatest.assert_true(index:find('"' .. S.PAGE .. '"', 1, true) == nil, "the old name is still in index.lua")
  -- the list, its order and its trailing newline survive
  lunatest.assert_true(index:find('local scenes = {\n  "' .. NEW .. '",\n  "' .. S.PAGE2 .. '",\n}\nreturn scenes\n', 1, true) ~= nil,
    "index.lua was not edited in place: " .. index)
end

function M.test_repoints_env_page()
  S.reset()
  lunatest.assert_equal(0, S.run({ "page", "rename", S.PAGE, NEW, "--book", S.BOOK, "--project", S.root }))

  local main = S.read(S.main_path())
  lunatest.assert_true(main:find('env.page = "' .. NEW .. '"', 1, true) ~= nil, "env.page was not repointed")
  lunatest.assert_true(main:find('env.book = "' .. S.BOOK .. '"', 1, true) ~= nil, "env.book changed too")
end

function M.test_rewrites_the_page_layer_reference_in_another_pages_override()
  S.reset()
  local shared = S.layers_dir(S.PAGE2) .. "/Layer_1_properties.lua"
  lunatest.assert_true(S.read(shared):find('name = "page1/Layer_1"', 1, true) ~= nil)

  local code, out = S.capture({ "page", "rename", S.PAGE, NEW, "--book", S.BOOK, "--project", S.root })
  lunatest.assert_equal(0, code)

  local updated = S.read(shared)
  lunatest.assert_true(updated:find('name = "' .. NEW .. '/Layer_1"', 1, true) ~= nil,
    "the shared-asset path was not repointed (gap 21.2.2): " .. updated)
  -- each hit is reported, with its line
  lunatest.assert_true(out:find("Layer_1_properties.lua", 1, true) ~= nil)
  lunatest.assert_true(out:find('name = "page1/Layer_1"', 1, true) ~= nil, "the hit is not reported: " .. out)
end

function M.test_rewrites_the_pages_own_layer_image_path()
  S.reset()
  lunatest.assert_equal(0, S.run({ "page", "rename", S.PAGE, NEW, "--book", S.BOOK, "--project", S.root }))

  local layer = S.read(S.book_dir() .. "/components/" .. NEW .. "/layers/hat.lua")
  lunatest.assert_true(layer:find('M.imagePath   = "' .. NEW .. '/hat.png"', 1, true) ~= nil,
    "the layer's own imagePath was not repointed: " .. layer)
  -- and the layer name itself is not touched by a page rename
  lunatest.assert_true(layer:find('name = "hat"', 1, true) ~= nil)
end

function M.test_a_bare_page_reference_is_reported_and_refused_without_force()
  S.reset()
  S.write(S.layers_dir(S.PAGE) .. "/hat_linear.lua",
    S.read(S.layers_dir(S.PAGE) .. "/hat_linear.lua") .. 'M.psdPage = "page1"\n')
  local before = S.read(S.layers_dir(S.PAGE) .. "/hat_linear.lua")

  local code, out = S.capture({ "page", "rename", S.PAGE, NEW, "--book", S.BOOK, "--project", S.root })
  lunatest.assert_equal(3, code, "an unexpected hit must refuse without --force")
  lunatest.assert_true(out:find('M.psdPage = "page1"', 1, true) ~= nil, "the hit was not reported: " .. out)

  -- nothing was renamed and nothing was rewritten
  lunatest.assert_true(S.exists(S.scene_path(S.PAGE)))
  lunatest.assert_true(S.exists(S.book_dir() .. "/components/" .. S.PAGE))
  lunatest.assert_false(S.exists(S.scene_path(NEW)))
  lunatest.assert_equal(before, S.read(S.layers_dir(S.PAGE) .. "/hat_linear.lua"))
  lunatest.assert_true(S.read(S.main_path()):find('env.page = "' .. S.PAGE .. '"', 1, true) ~= nil)
end

function M.test_force_accepts_the_bare_page_reference()
  S.reset()
  S.write(S.layers_dir(S.PAGE) .. "/hat_linear.lua",
    S.read(S.layers_dir(S.PAGE) .. "/hat_linear.lua") .. 'M.psdPage = "page1"\n')

  lunatest.assert_equal(0, S.run({ "page", "rename", S.PAGE, NEW, "--book", S.BOOK, "--project", S.root, "--force" }))

  local moved = S.read(S.book_dir() .. "/components/" .. NEW .. "/layers/hat_linear.lua")
  lunatest.assert_true(moved:find('M.psdPage = "' .. NEW .. '"', 1, true) ~= nil,
    "--force did not rewrite the accepted hit: " .. moved)
  lunatest.assert_false(S.exists(S.book_dir() .. "/components/" .. S.PAGE))
end

function M.test_dry_run_reports_the_plan_and_writes_nothing()
  S.reset()
  local code, out = S.capture({ "page", "rename", S.PAGE, NEW, "--book", S.BOOK, "--project", S.root, "--dry-run" })

  lunatest.assert_equal(0, code)
  for _, needle in ipairs({
    "components/page1 -> Solar2D/App/bookA/components/cover",
    "models/page1 -> Solar2D/App/bookA/models/cover",
    "assets/images/page1 -> Solar2D/App/bookA/assets/images/cover",
    "index.lua",
    'env.page = "cover"',
    'M.imagePath   = "page1/hat.png"',
  }) do
    lunatest.assert_true(out:find(needle, 1, true) ~= nil, "the plan is missing " .. needle)
  end

  lunatest.assert_true(S.exists(S.scene_path(S.PAGE)))
  lunatest.assert_false(S.exists(S.scene_path(NEW)))
  lunatest.assert_true(S.read(S.index_path()):find('"' .. S.PAGE .. '"', 1, true) ~= nil)
  lunatest.assert_true(S.read(S.layers_dir(S.PAGE2) .. "/Layer_1_properties.lua"):find('"page1/Layer_1"', 1, true) ~= nil)
end

function M.test_json_reports_the_moves_the_hits_and_the_rule()
  S.reset()
  local code, obj = S.json({ "page", "rename", S.PAGE, NEW, "--book", S.BOOK, "--project", S.root, "--dry-run" })

  lunatest.assert_equal(0, code)
  lunatest.assert_equal("page", obj.kind)
  lunatest.assert_equal(S.BOOK, obj.book)
  lunatest.assert_equal(S.PAGE, obj.page)
  lunatest.assert_equal(5, #obj.moves)

  local layer = S.entry(obj.edits, S.book_dir() .. "/components/" .. NEW .. "/layers/hat.lua")
  lunatest.assert_true(layer ~= nil, "the moved layer's rewrite is not in the payload")
  lunatest.assert_equal(1, #layer.hits)
  lunatest.assert_equal('M.imagePath   = "page1/hat.png"', layer.hits[1].source)
  lunatest.assert_equal(6, layer.hits[1].line)

  local shared = S.entry(obj.edits, S.layers_dir(S.PAGE2) .. "/Layer_1_properties.lua")
  lunatest.assert_true(shared ~= nil, "the shared-asset rewrite is not in the payload")
  lunatest.assert_equal('  name = "page1/Layer_1",', shared.hits[1].source)

  local index = S.entry(obj.edits, S.index_path())
  lunatest.assert_true(index ~= nil, "the index edit is not in the payload")
end

function M.test_an_existing_destination_is_refused_even_with_force()
  S.reset()
  kwik.fs.mkdir(S.images_dir(NEW))

  lunatest.assert_equal(3, S.run({ "page", "rename", S.PAGE, NEW, "--book", S.BOOK, "--project", S.root }))
  lunatest.assert_equal(3, S.run({ "page", "rename", S.PAGE, NEW, "--book", S.BOOK, "--project", S.root, "--force" }))
  lunatest.assert_true(S.exists(S.scene_path(S.PAGE)), "the page moved anyway")
  lunatest.assert_true(S.exists(S.book_dir() .. "/components/" .. S.PAGE))
  lunatest.assert_true(S.read(S.main_path()):find('env.page = "' .. S.PAGE .. '"', 1, true) ~= nil)
end

function M.test_an_invalid_new_name_is_exit_3()
  S.reset()
  -- the empty name is covered by the missing-argument case below
  for _, name in ipairs({ "a/b", "a.b", "a b", S.PAGE }) do
    lunatest.assert_equal(3, S.run({ "page", "rename", S.PAGE, name, "--book", S.BOOK, "--project", S.root }),
      "expected exit 3 for " .. name)
  end
  lunatest.assert_true(S.exists(S.scene_path(S.PAGE)))
end

function M.test_a_missing_new_name_is_exit_1()
  S.reset()
  lunatest.assert_equal(1, S.run({ "page", "rename", S.PAGE, "--book", S.BOOK, "--project", S.root }))
end

function M.test_a_name_another_page_uses_is_exit_3()
  S.reset()
  local code, out = S.capture({ "page", "rename", S.PAGE, S.PAGE2, "--book", S.BOOK, "--project", S.root })
  lunatest.assert_equal(3, code)
  lunatest.assert_true(out == "", "a refusal prints no plan")
end

function M.test_a_missing_page_is_exit_3()
  S.reset()
  local code, out = S.capture({ "page", "rename", "page9", NEW, "--book", S.BOOK, "--project", S.root })
  lunatest.assert_equal(3, code)
  lunatest.assert_true(out == "", "a refusal prints no plan")
  lunatest.assert_false(S.exists(S.scene_path(NEW)))
  lunatest.assert_true(S.exists(S.scene_path(S.PAGE)))
end

function M.test_an_unreadable_index_is_exit_3()
  S.reset()
  S.write(S.index_path(), "this is not a scenes list\n")
  lunatest.assert_equal(3, S.run({ "page", "rename", S.PAGE, NEW, "--book", S.BOOK, "--project", S.root }))
  lunatest.assert_true(S.exists(S.scene_path(S.PAGE)))
  lunatest.assert_false(S.exists(S.scene_path(NEW)))
end

function M.test_a_positional_book_and_a_book_flag_are_exclusive()
  S.reset()
  lunatest.assert_equal(1,
    S.run({ "page", "rename", S.PAGE, NEW, S.BOOK, "--book", S.BOOK, "--project", S.root }))
end

function M.test_the_book_positional_selects_the_book()
  S.reset()
  lunatest.assert_equal(0, S.run({ "page", "rename", S.PAGE, NEW, S.BOOK, "--project", S.root }))
  lunatest.assert_true(S.is_file(S.scene_path(NEW)))
end

function M.test_mv_is_an_alias_for_rename()
  S.reset()
  lunatest.assert_equal(0, S.run({ "page", "mv", S.PAGE, NEW, "--book", S.BOOK, "--project", S.root }))
  lunatest.assert_true(S.is_file(S.scene_path(NEW)))
end

return M
