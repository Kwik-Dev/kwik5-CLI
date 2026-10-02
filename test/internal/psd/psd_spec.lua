--- psd_spec.lua
-- `kwik psd` — the native YAML reader, schema, canvas rule and bounds report
-- (SPEC.md §27.4). Everything here except the last test is offline: `check`
-- never runs Python, and every `new` here is `--dry-run` (which writes nothing).
--
-- The one end-to-end `new` is guarded on `python3` + psd-tools/Pillow/PyYAML, so
-- the default `./kwik test` stays Python-free.

local S = require("psd_support")
local M = {}

S.suite(M)

-- ---------------------------------------------------------------------------
-- check: the report
-- ---------------------------------------------------------------------------

function M.test_check_reports_each_layers_bounds()
  local code, doc = S.check("in_bounds.yaml")
  lunatest.assert_equal(0, code)
  lunatest.assert_true(doc.boundsOk)
  lunatest.assert_equal(0, doc.outOfBounds)

  -- the default canvas is the kwik landscape one, not the script's 1920x1080
  lunatest.assert_equal(1920, doc.canvas.width)
  lunatest.assert_equal(1280, doc.canvas.height)
  lunatest.assert_equal("default", doc.canvas.source)

  lunatest.assert_equal(2, #doc.layers)
  local bg = doc.layers[1]
  lunatest.assert_equal("background", bg.name)
  lunatest.assert_equal(0, bg.bounds.left)
  lunatest.assert_equal(0, bg.bounds.top)
  lunatest.assert_equal(1920, bg.bounds.right)
  lunatest.assert_equal(1280, bg.bounds.bottom)
  lunatest.assert_equal(0, #bg.outOfBounds)
end

function M.test_check_finds_out_of_bounds_layers()
  local code, doc = S.check("out_of_bounds.yaml")
  lunatest.assert_equal(3, code)
  lunatest.assert_false(doc.boundsOk)
  lunatest.assert_equal(2, doc.outOfBounds)

  local wide = doc.layers[2]
  lunatest.assert_equal("wide", wide.name)
  lunatest.assert_equal(1800, wide.x)
  lunatest.assert_equal(2200, wide.bounds.right)
  lunatest.assert_equal(1500, wide.bounds.bottom)
  lunatest.assert_equal(2, #wide.outOfBounds)
  lunatest.assert_match("right edge > 1920", wide.outOfBounds[1])
  lunatest.assert_match("bottom edge > 1280", wide.outOfBounds[2])
end

function M.test_check_reports_the_reference_only_keys_as_ignored()
  local _, doc = S.check("out_of_bounds.yaml")
  local keys = {}
  for _, w in ipairs(doc.warnings) do
    keys[w.key or ""] = true
  end
  lunatest.assert_true(keys.z_index, "z_index should be reported as ignored")
  lunatest.assert_true(keys.visible, "visible should be reported as ignored")
  lunatest.assert_true(keys.opacity, "opacity should be reported as ignored")
end

-- ---------------------------------------------------------------------------
-- check: the canvas rule
-- ---------------------------------------------------------------------------

function M.test_check_resolves_the_canvas_from_build_settings()
  local code, doc = S.check("scene.yaml", { dir = S.portrait })
  lunatest.assert_equal(0, code)
  lunatest.assert_equal(1280, doc.canvas.width)
  lunatest.assert_equal(1920, doc.canvas.height)
  lunatest.assert_equal("build.settings", doc.canvas.source)
  lunatest.assert_equal("portrait", doc.canvas.orientation)
end

function M.test_check_size_overrides_the_canvas()
  local code, doc = S.check("in_bounds.yaml", { extra = { "--size", "800x600" } })
  -- the 1920x1280 background no longer fits an 800x600 canvas
  lunatest.assert_equal(3, code)
  lunatest.assert_equal(800, doc.canvas.width)
  lunatest.assert_equal(600, doc.canvas.height)
  lunatest.assert_equal("--size", doc.canvas.source)
end

function M.test_a_bad_size_is_a_usage_error()
  local _, code = S.capture({
    "psd", "check", S.landscape .. "/in_bounds.yaml", "--project", S.landscape, "--size", "big",
  })
  lunatest.assert_equal(1, code)
end

-- ---------------------------------------------------------------------------
-- check: the reader
-- ---------------------------------------------------------------------------

function M.test_the_reader_accepts_a_layers_wrapper()
  local code, doc = S.check("wrapped.yaml")
  lunatest.assert_equal(0, code)
  lunatest.assert_equal(1, #doc.layers)
  lunatest.assert_equal("tile", doc.layers[1].name)
end

function M.test_a_malformed_config_is_exit_3()
  local _, code = S.capture({
    "psd", "check", S.landscape .. "/malformed.yaml", "--project", S.landscape,
  })
  lunatest.assert_equal(3, code)
end

function M.test_a_missing_required_field_is_exit_3()
  local _, code = S.capture({
    "psd", "check", S.landscape .. "/bad_schema.yaml", "--project", S.landscape,
  })
  lunatest.assert_equal(3, code)
end

function M.test_a_missing_config_file_is_exit_3()
  local _, code = S.capture({
    "psd", "check", S.landscape .. "/no_such.yaml", "--project", S.landscape,
  })
  lunatest.assert_equal(3, code)
end

function M.test_check_without_a_config_is_a_usage_error()
  local _, code = S.capture({ "psd", "check" })
  lunatest.assert_equal(1, code)
end

-- ---------------------------------------------------------------------------
-- new: the plan
-- ---------------------------------------------------------------------------

function M.test_dry_run_writes_nothing()
  local dir = S.root .. "/dry"
  local out = dir .. "/scene.psd"
  local layers = dir .. "/layers"

  local text, code = S.capture({
    "psd", "new", S.landscape .. "/in_bounds.yaml", "--dry-run", "--json",
    "--project", S.landscape, "--out", out, "--layers-dir", layers,
  })
  lunatest.assert_equal(0, code)

  local doc = kwik.json_decode(text)
  lunatest.assert_equal(true, doc.dryRun)
  lunatest.assert_equal(false, doc.ran)
  lunatest.assert_equal(out, doc.out)
  lunatest.assert_equal(layers, doc.layersDir)

  lunatest.assert_false(kwik.fs.exists(out), "a dry run must not write the PSD")
  lunatest.assert_false(kwik.fs.exists(layers), "a dry run must not write the layers")
end

function M.test_new_reports_the_bounds_before_running()
  local text, code = S.capture({
    "psd", "new", S.landscape .. "/out_of_bounds.yaml", "--dry-run", "--json",
    "--project", S.landscape,
  })
  lunatest.assert_equal(0, code)

  local doc = kwik.json_decode(text)
  lunatest.assert_equal(2, doc.layers)
  lunatest.assert_false(doc.boundsOk)
  lunatest.assert_equal(2, doc.outOfBounds)
end

-- ---------------------------------------------------------------------------
-- new: the Python toolchain (guarded)
-- ---------------------------------------------------------------------------

function M.test_new_writes_the_psd_and_relocates_the_layer_pngs()
  if not S.python_ready() then
    lunatest.skip("python3 with psd-tools/Pillow/PyYAML is not available")
  end

  local dir = S.root .. "/e2e"
  local out = dir .. "/scene.psd"
  local layers = dir .. "/layers"

  local text, code = S.capture({
    "psd", "new", S.landscape .. "/tiny.yaml",
    "--out", out, "--layers-dir", layers, "--json", "--project", S.landscape,
  })
  lunatest.assert_equal(0, code)

  local doc = kwik.json_decode(text)
  lunatest.assert_equal(true, doc.ran)
  lunatest.assert_true(kwik.fs.is_file(out), "scene.psd should have been written")
  lunatest.assert_true(kwik.fs.is_file(layers .. "/tiny.png"),
    "the layer PNG should be relocated to --layers-dir")
  lunatest.assert_false(kwik.fs.exists(dir .. "/scene"),
    "the script's own layer directory should have been removed")
end

return M
