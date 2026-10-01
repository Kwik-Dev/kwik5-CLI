--- layer_rename_spec.lua
-- `kwik layer rename` — the layer's own files, `_properties`, its assets, the
-- scene key and the cross-references, reported rather than guessed (SPEC.md
-- §21.4, §21.6 Q26).

local S = require("rename_support")
local M = {}

S.suite(M)

local function layers(page)
  return S.layers_dir(page or S.PAGE)
end

local function images(page)
  return S.images_dir(page or S.PAGE)
end

local function components(page)
  return S.book_dir() .. "/components/" .. (page or S.PAGE)
end

local function rename(from, to, pages, extra)
  local argv = {
    "layer", "rename", from, to,
    "--book", S.BOOK, "--pages", pages or S.PAGE, "--project", S.root,
  }
  for _, flag in ipairs(extra or {}) do
    argv[#argv + 1] = flag
  end
  return S.run(argv)
end

local function move_of(obj, from)
  for _, m in ipairs(obj.moves or {}) do
    if m.from == from then
      return m
    end
  end
  return nil
end

-- ---------------------------------------------------------------------------
-- the layer's own files and assets
-- ---------------------------------------------------------------------------

function M.test_renames_the_layer_its_properties_its_class_siblings_and_its_assets()
  S.reset()
  -- `logo` is referenced by nothing else, so this needs no --force
  lunatest.assert_equal(0, rename("logo", "mark"))

  lunatest.assert_false(S.exists(layers() .. "/logo.lua"))
  lunatest.assert_false(S.exists(layers() .. "/logo_properties.lua"))
  lunatest.assert_true(S.is_file(layers() .. "/mark.lua"))
  lunatest.assert_true(S.is_file(layers() .. "/mark_properties.lua"))

  lunatest.assert_false(S.exists(images() .. "/logo.png"))
  lunatest.assert_true(S.is_file(images() .. "/mark.png"))
  lunatest.assert_true(S.is_file(images() .. "/mark@2x.png"))

  -- the scene key, in place: the other entries are untouched
  local scene = S.read(S.scene_path(S.PAGE))
  lunatest.assert_true(scene:find("logo={}", 1, true) == nil, "the old key is still there: " .. scene)
  lunatest.assert_true(scene:find("mark={}", 1, true) ~= nil, "the new key is missing: " .. scene)
  lunatest.assert_true(scene:find("{ bg={} }", 1, true) ~= nil)
  lunatest.assert_true(scene:find('{ hat = { class= { "linear" } } }', 1, true) ~= nil)

  lunatest.assert_equal(0, #S.bak_files())
end

function M.test_the_properties_override_follows_the_layer()
  S.reset()
  lunatest.assert_equal(0, rename("logo", "mark"))

  -- gap 21.2.3: the durable override moves *and* still names the layer, or it
  -- silently stops applying
  local props = S.read(layers() .. "/mark_properties.lua")
  lunatest.assert_true(props:find('name = "mark"', 1, true) ~= nil, props)

  -- the generated layer's own name and imagePath follow too (gap 21.2.4)
  local generated = S.read(layers() .. "/mark.lua")
  lunatest.assert_true(generated:find('name = "mark"', 1, true) ~= nil, generated)
  lunatest.assert_true(generated:find('M.imagePath   = "page1/mark.png"', 1, true) ~= nil, generated)
end

function M.test_the_class_siblings_carry_the_new_name()
  S.reset()
  lunatest.assert_equal(0, rename("hat", "cap", S.PAGE, { "--force" }))

  lunatest.assert_true(S.is_file(layers() .. "/cap_linear.lua"))
  lunatest.assert_false(S.exists(layers() .. "/hat_linear.lua"))
  local class = S.read(layers() .. "/cap_linear.lua")
  lunatest.assert_true(class:find('target = "cap"', 1, true) ~= nil, class)
  lunatest.assert_true(class:find('M.class = "linear"', 1, true) ~= nil, "the class name changed too")
end

function M.test_the_asset_variants_and_the_path_curve_follow_but_a_longer_name_does_not()
  S.reset()
  lunatest.assert_equal(0, rename("hat", "cap", S.PAGE, { "--force" }))

  lunatest.assert_true(S.is_file(images() .. "/cap.png"))
  lunatest.assert_true(S.is_file(images() .. "/cap@2x.png"))
  lunatest.assert_true(S.is_file(images() .. "/cap_Path_open.json"))
  lunatest.assert_false(S.exists(images() .. "/hat_Path_open.json"))

  -- a longer asset name is a different layer's asset, and `other.png` is another
  -- layer entirely
  lunatest.assert_true(S.is_file(images() .. "/hat2.png"))
  lunatest.assert_true(S.is_file(images() .. "/other.png"))

  -- the `path` class names the curve file, so its own reference follows
  local path_class = S.read(layers() .. "/cap_path.lua")
  lunatest.assert_true(path_class:find('filename = "cap_Path_open.json"', 1, true) ~= nil, path_class)
  lunatest.assert_true(path_class:find('target = "cap"', 1, true) ~= nil, path_class)
end

-- ---------------------------------------------------------------------------
-- the references
-- ---------------------------------------------------------------------------

function M.test_a_group_and_a_joint_reference_is_reported_and_needs_force()
  S.reset()
  local group = components() .. "/groups/gp_hat.lua"
  local joint = components() .. "/joints/hat_pivot.lua"
  local before_group, before_joint = S.read(group), S.read(joint)

  local code, out = S.capture({
    "layer", "rename", "hat", "cap", "--book", S.BOOK, "--pages", S.PAGE, "--project", S.root,
  })
  lunatest.assert_equal(3, code, "an unexpected reference must refuse without --force")
  lunatest.assert_true(out:find("groups/gp_hat.lua", 1, true) ~= nil, "the group is not reported: " .. out)
  lunatest.assert_true(out:find("joints/hat_pivot.lua", 1, true) ~= nil, "the joint is not reported: " .. out)
  lunatest.assert_true(out:find("commands/page1/actHat.lua", 1, true) ~= nil,
    "the command's animation key is not reported: " .. out)

  -- nothing was renamed and nothing was rewritten
  lunatest.assert_true(S.is_file(layers() .. "/hat.lua"))
  lunatest.assert_false(S.exists(layers() .. "/cap.lua"))
  lunatest.assert_true(S.is_file(images() .. "/hat.png"))
  lunatest.assert_equal(before_group, S.read(group))
  lunatest.assert_equal(before_joint, S.read(joint))
  lunatest.assert_true(S.read(S.scene_path(S.PAGE)):find("hat = {", 1, true) ~= nil)
end

function M.test_force_accepts_them_and_leaves_the_components_own_names_alone()
  S.reset()
  lunatest.assert_equal(0, rename("hat", "cap", S.PAGE, { "--force" }))

  -- the member follows the layer …
  local group = S.read(components() .. "/groups/gp_hat.lua")
  lunatest.assert_true(group:find('"cap",', 1, true) ~= nil, group)
  -- … but the group's own name is not a reference to the layer
  lunatest.assert_true(group:find('name = "gp_hat"', 1, true) ~= nil,
    "the group's own name was rewritten: " .. group)
  lunatest.assert_true(S.is_file(components() .. "/groups/gp_hat.lua"))

  -- the joint's body and its locals follow …
  local joint = S.read(components() .. "/joints/hat_pivot.lua")
  lunatest.assert_true(joint:find('bodyA = "cap"', 1, true) ~= nil, joint)
  lunatest.assert_true(joint:find('local cap = UI.sceneGroup["cap"]', 1, true) ~= nil, joint)
  -- … while the joint's own name and file name stay, which the report says
  lunatest.assert_true(joint:find('self.name = "hat_pivot"', 1, true) ~= nil,
    "the joint's own name was rewritten: " .. joint)
  lunatest.assert_true(S.is_file(components() .. "/joints/hat_pivot.lua"))

  -- a command's animation key is `<layer>_<class>` and does follow the layer
  local command = S.read(S.book_dir() .. "/commands/" .. S.PAGE .. "/actHat.lua")
  lunatest.assert_true(command:find('"cap_linear"', 1, true) ~= nil, command)
end

function M.test_a_cross_page_shared_asset_reference_follows()
  S.reset()
  -- page2 overrides its own Layer_1 with `page1/Layer_1`, so the asset page1 is
  -- about to move is the one page2 points at
  lunatest.assert_true(S.read(layers(S.PAGE2) .. "/Layer_1_properties.lua"):find('"page1/Layer_1"', 1, true) ~= nil)

  lunatest.assert_equal(0, rename("Layer_1", "Cover_1"))

  local shared = S.read(layers(S.PAGE2) .. "/Layer_1_properties.lua")
  lunatest.assert_true(shared:find('name = "page1/Cover_1"', 1, true) ~= nil, shared)
  lunatest.assert_true(S.is_file(layers() .. "/Cover_1_properties.lua"))
  lunatest.assert_true(S.is_file(images() .. "/Cover_1.png"))
end

function M.test_another_pages_same_named_layer_is_untouched()
  S.reset()
  local before = S.read(layers(S.PAGE2) .. "/hat.lua")

  lunatest.assert_equal(0, rename("hat", "cap", S.PAGE, { "--force" }))

  lunatest.assert_true(S.is_file(layers(S.PAGE2) .. "/hat.lua"), "page2's own hat was renamed")
  lunatest.assert_equal(before, S.read(layers(S.PAGE2) .. "/hat.lua"))
  lunatest.assert_true(S.is_file(images(S.PAGE2) .. "/hat.png"))
end

-- page2's Layer_1 override points at page1's asset, so renaming *page2's* layer
-- must move page2's files and leave `page1/Layer_1` alone (it is page1's file).
function M.test_another_pages_asset_of_the_same_name_is_reported_not_rewritten()
  S.reset()
  local code, out = S.capture({
    "layer", "rename", "Layer_1", "Cover_1", "--book", S.BOOK, "--pages", S.PAGE2,
    "--project", S.root,
  })

  lunatest.assert_equal(0, code, "another page's asset must not block the rename")
  lunatest.assert_true(out:find('name = "page1/Layer_1"', 1, true) ~= nil,
    "the reference was not reported: " .. out)

  -- page2's files moved and its own name followed …
  lunatest.assert_true(S.is_file(layers(S.PAGE2) .. "/Cover_1_properties.lua"))
  lunatest.assert_true(S.read(layers(S.PAGE2) .. "/Cover_1_properties.lua"):find('"page1/Layer_1"', 1, true) ~= nil)
  -- … while page1's asset of that name stays where it is
  lunatest.assert_true(S.is_file(layers(S.PAGE) .. "/Layer_1.lua"))
  lunatest.assert_true(S.is_file(images(S.PAGE) .. "/Layer_1.png"))
  lunatest.assert_true(S.read(layers(S.PAGE) .. "/Layer_1.lua"):find('"page1/Layer_1.png"', 1, true) ~= nil)
end

-- ---------------------------------------------------------------------------
-- refusals, validation and reporting
-- ---------------------------------------------------------------------------

function M.test_an_existing_destination_is_refused_even_with_force()
  S.reset()
  kwik.fs.write(layers() .. "/mark.lua", "local M = {}\nreturn M\n")

  lunatest.assert_equal(3, rename("logo", "mark"))
  lunatest.assert_equal(3, rename("logo", "mark", S.PAGE, { "--force" }))
  lunatest.assert_true(S.is_file(layers() .. "/logo.lua"), "the layer moved anyway")
  lunatest.assert_true(S.is_file(images() .. "/logo.png"))

  -- an asset in the way is a destination too
  kwik.fs.rm_rf(layers() .. "/mark.lua")
  kwik.fs.write(images() .. "/mark.png", "png\n")
  lunatest.assert_equal(3, rename("logo", "mark"))
  lunatest.assert_true(S.is_file(layers() .. "/logo.lua"))

  -- and so is a name another layer of the page already uses
  kwik.fs.rm_rf(images() .. "/mark.png")
  lunatest.assert_equal(3, rename("logo", "hat"))
  lunatest.assert_true(S.is_file(layers() .. "/logo.lua"))
end

function M.test_dry_run_reports_the_plan_and_writes_nothing()
  S.reset()
  local code, out = S.capture({
    "layer", "rename", "hat", "cap", "--book", S.BOOK, "--pages", S.PAGE,
    "--project", S.root, "--dry-run", "--force",
  })

  lunatest.assert_equal(0, code)
  for _, needle in ipairs({
    "layers/hat.lua -> Solar2D/App/bookA/components/page1/layers/cap.lua",
    "layers/hat_properties.lua -> Solar2D/App/bookA/components/page1/layers/cap_properties.lua",
    "assets/images/page1/hat.png -> Solar2D/App/bookA/assets/images/page1/cap.png",
    "page1.lua  (scene)",
    'name = "hat",',
  }) do
    lunatest.assert_true(out:find(needle, 1, true) ~= nil, "the plan is missing " .. needle)
  end
  -- the references that need --force are in the plan, with their lines
  lunatest.assert_true(out:find("(part of a longer name", 1, true) ~= nil,
    "the group's own name is not marked: " .. out)

  lunatest.assert_true(S.is_file(layers() .. "/hat.lua"))
  lunatest.assert_false(S.exists(layers() .. "/cap.lua"))
  lunatest.assert_true(S.is_file(images() .. "/hat.png"))
  lunatest.assert_true(S.read(S.scene_path(S.PAGE)):find("hat = {", 1, true) ~= nil)
end

function M.test_json_reports_the_moves_the_hits_and_the_rule()
  S.reset()
  local code, obj = S.json({
    "layer", "rename", "Layer_1", "Cover_1", "--book", S.BOOK, "--pages", S.PAGE2,
    "--project", S.root, "--dry-run",
  })

  lunatest.assert_equal(0, code)
  lunatest.assert_equal("layer", obj.kind)
  lunatest.assert_equal(S.BOOK, obj.book)
  lunatest.assert_equal(1, #obj.pages)
  lunatest.assert_equal(S.PAGE2, obj.pages[1])

  local props = move_of(obj, layers(S.PAGE2) .. "/Layer_1_properties.lua")
  lunatest.assert_true(props ~= nil, "the override is not in the moves")
  lunatest.assert_equal(layers(S.PAGE2) .. "/Cover_1_properties.lua", props.to)
  lunatest.assert_equal("properties", props.kind)
  lunatest.assert_true(move_of(obj, layers(S.PAGE2) .. "/Layer_1.lua") ~= nil)

  local scene = S.entry(obj.edits, S.scene_path(S.PAGE2))
  lunatest.assert_true(scene ~= nil, "the scene edit is not in the payload")
  lunatest.assert_equal("scene", scene.role)

  -- page1's asset is not this layer's: it is reported, never rewritten
  local other = S.entry(obj.reported, layers(S.PAGE2) .. "/Cover_1_properties.lua")
  lunatest.assert_true(other ~= nil, "the other page's asset is not reported")
  lunatest.assert_equal('  name = "page1/Layer_1",', other.hits[1].source)
  lunatest.assert_equal(false, other.hits[1].embedded)
end

function M.test_json_reports_a_plain_rename()
  S.reset()
  local code, obj = S.json({
    "layer", "rename", "logo", "mark", "--book", S.BOOK, "--pages", S.PAGE,
    "--project", S.root, "--dry-run",
  })

  lunatest.assert_equal(0, code)
  lunatest.assert_equal("layer", obj.kind)
  lunatest.assert_equal(S.BOOK, obj.book)
  lunatest.assert_equal(1, #obj.pages)
  lunatest.assert_equal(S.PAGE, obj.pages[1])

  local layer = move_of(obj, layers() .. "/logo.lua")
  lunatest.assert_true(layer ~= nil, "the layer file is not in the moves")
  lunatest.assert_equal(layers() .. "/mark.lua", layer.to)
  lunatest.assert_equal("layer", layer.kind)
  lunatest.assert_true(move_of(obj, layers() .. "/logo_properties.lua") ~= nil)
  lunatest.assert_equal(layers() .. "/mark_properties.lua",
    move_of(obj, layers() .. "/logo_properties.lua").to)

  local props = S.entry(obj.edits, layers() .. "/mark_properties.lua")
  lunatest.assert_true(props ~= nil, "the override's rewrite is not in the payload")
  lunatest.assert_equal('  name = "logo",', props.hits[1].source)

  local scene = S.entry(obj.edits, S.scene_path(S.PAGE))
  lunatest.assert_true(scene ~= nil, "the scene edit is not in the payload")
  lunatest.assert_equal("scene", scene.role)
end

function M.test_json_marks_an_accepted_hit_and_a_name_it_leaves_alone()
  S.reset()
  local code, obj = S.json({
    "layer", "rename", "hat", "cap", "--book", S.BOOK, "--pages", S.PAGE,
    "--project", S.root, "--dry-run", "--force",
  })

  lunatest.assert_equal(0, code)

  local group = S.entry(obj.ambiguous, components() .. "/groups/gp_hat.lua")
  lunatest.assert_true(group ~= nil, "the accepted group reference is not in the payload")
  lunatest.assert_equal(true, group.accepted)
  lunatest.assert_equal(1, #group.hits)
  lunatest.assert_equal('    "hat",', group.hits[1].source)

  -- the group's own name is reported in its own list, with `embedded` set
  local own_name = S.entry(obj.reported, components() .. "/groups/gp_hat.lua")
  lunatest.assert_true(own_name ~= nil, "the group's own name is not reported")
  lunatest.assert_equal(true, own_name.hits[1].embedded)
  lunatest.assert_equal('  name = "gp_hat",', own_name.hits[1].source)
end

function M.test_an_invalid_new_name_is_exit_3()
  S.reset()
  for _, name in ipairs({ "a/b", "a.b", "a b", "logo", "cap-1" }) do
    lunatest.assert_equal(3, rename("logo", name), "expected exit 3 for " .. name)
  end
  lunatest.assert_true(S.is_file(layers() .. "/logo.lua"))
  lunatest.assert_true(S.read(S.scene_path(S.PAGE)):find("logo={}", 1, true) ~= nil)
end

function M.test_a_missing_new_name_is_exit_1()
  S.reset()
  lunatest.assert_equal(1, S.run({ "layer", "rename", "logo", "--pages", S.PAGE, "--project", S.root }))
end

function M.test_pages_is_required()
  S.reset()
  lunatest.assert_equal(1, S.run({ "layer", "rename", "logo", "mark", "--project", S.root }))
end

function M.test_the_layer_must_exist_on_every_selected_page()
  S.reset()
  local code, out = S.capture({
    "layer", "rename", "logo", "mark", "--book", S.BOOK, "--pages", S.PAGE .. "," .. S.PAGE2,
    "--project", S.root,
  })
  lunatest.assert_equal(3, code)
  lunatest.assert_true(out == "", "a refusal prints no plan")
  lunatest.assert_true(S.is_file(layers() .. "/logo.lua"))
  lunatest.assert_true(S.read(S.scene_path(S.PAGE)):find("logo={}", 1, true) ~= nil)
end

function M.test_an_unknown_page_is_exit_3()
  S.reset()
  lunatest.assert_equal(3, S.run({
    "layer", "rename", "logo", "mark", "--book", S.BOOK, "--pages", "page9", "--project", S.root,
  }))
end

function M.test_mv_is_an_alias_for_rename()
  S.reset()
  lunatest.assert_equal(0, S.run({
    "layer", "mv", "logo", "mark", "--book", S.BOOK, "--pages", S.PAGE, "--project", S.root,
  }))
  lunatest.assert_true(S.is_file(layers() .. "/mark.lua"))
end

return M
