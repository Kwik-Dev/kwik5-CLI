--- big_orange_flame_spec.lua
-- The `kwik` recipe for one page of the `particles` reference book (`particles/big_orange_flame`), and
-- how each of its layers and classes is created with the CLI. Structural: the
-- layer bodies are the plugin's templates, not the exporter's output. Shared
-- machinery: test/specs/support/reference_support.lua.

return require("support.reference_support").spec("particles", "big_orange_flame")
