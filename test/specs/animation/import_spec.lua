--- import_spec.lua
-- The **opt-in** exporter-import path (SPEC.md §19.8.1).
--
-- Everything else in this directory builds its layers from scratch. This spec is
-- the other path: the CLI reads an exporter-generated layer only because the
-- caller asked for it with `--layer <file>`, and says so.

local cli = require("cli")
local S = require("animation_support")
local M = {}

S.suite(M)

local function read(path)
  return kwik.fs.read(path)
end

-- run a command and return its code plus the `--json` payload
local function json_run(argv)
  local out = {}
  local real_print = print
  print = function(line)
    out[#out + 1] = line
  end
  local code = cli.main(argv)
  print = real_print
  return code, kwik.json_decode(table.concat(out, "\n"))
end

function M.test_an_exported_layer_is_imported_only_on_request()
  S.need()
  local ref = S.ANIM .. "/components/blink/layers/rect_0.lua"
  local code, payload = json_run({
    "layer", "add", "imported", "--book", "animation", "--pages", "blink",
    "--project", S.root_dir(), "--layer", ref .. "@blink", "--json",
  })

  lunatest.assert_equal(0, code)
  lunatest.assert_equal("imported", payload.pages[1].kind)
  lunatest.assert_equal("exporter", payload.pages[1].source)

  -- both files are the exporter's, byte for byte
  local layers = S.book_dir() .. "/components/blink/layers"
  lunatest.assert_equal(read(ref), read(layers .. "/imported.lua"))
  lunatest.assert_equal(
    read(S.ANIM .. "/components/blink/layers/rect_0_blink.lua"),
    read(layers .. "/imported_blink.lua"))
end

function M.test_the_import_is_in_the_scene_with_its_class()
  S.need()
  local ref = S.ANIM .. "/components/blink/layers/rect_0.lua"
  local code = cli.main({
    "layer", "add", "imported2", "--book", "animation", "--pages", "blink",
    "--project", S.root_dir(), "--layer", ref .. "@blink",
  })
  lunatest.assert_equal(0, code)

  local scene = require("lib.scene")
  local found
  for _, e in ipairs(scene.parse(read(S.book_dir() .. "/blink.lua")) or {}) do
    if e.name == "imported2" then
      found = e
    end
  end
  lunatest.assert_true(found ~= nil, "imported is not in the scene")
  lunatest.assert_equal("blink", found.classes[1])
end

return M
