--- landscape_spec.lua
-- The `kwik` recipe for one page of the `book` reference book (`book/landscape`), and
-- how each of its layers and classes is created with the CLI. Structural: the
-- layer bodies are the plugin's templates, not the exporter's output. Shared
-- machinery: test/specs/support/reference_support.lua.

return require("support.reference_support").spec("book", "landscape")
