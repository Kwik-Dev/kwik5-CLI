# Tests

Two layers:

| | |
|---|---|
| `go test ./...` | unit and contract tests for the Go host and the Lua libs |
| `kwik test` | lunatest specs that drive the real CLI, headlessly |

## lunatest specs

`test/lunatest.lua` is the same library the Solar2D projects bundle
(`Solar2D/lua_modules/lunatest.lua`, MIT, © 2009 Scott Vokes). `kwik test` runs
it inside the CLI's own Lua VM — no Lua interpreter, no Node, no npm.

```bash
cd kwik5-CLI
./kwik test                                              # every *_spec.lua under test/specs/
./kwik test test/specs/animation/blink_spec.lua          # one spec
./kwik test --verbose                                    # keep the CLI's own output
./kwik test --json                                       # machine-readable summary
```

Specs are discovered as `*_spec.lua` at any depth under `--dir` (default
`test/specs`), and each spec's directory is put on `package.path`, so a spec can
`require` a support module that sits next to it.

`lunatest` prints progress dots, the totals line, and a `FAIL:`/`SKIP:` block per
problem; `kwik test` exits 1 when anything failed or errored, 0 otherwise.

Specs are modules returning a table — exactly the Solar2D suite shape:

```lua
local cli = require("cli")
local M = {}

function M.suite_setup() ... end                 -- optional, once
function M.test_something()
  lunatest.assert_equal(0, cli.main({ "doctor", "--offline" }))
end

return M
```

Two small shims make lunatest work outside Solar2D, both in
`lua/commands/test.lua`: its `setvbuf("line")` call is proxied (gopher-lua
accepts only `no`/`full`), and the CLI's own progress output is silenced so the
runner's output stays readable. Real failures are still reported.

## `test/specs/animation/`

One file per page, plus the shared machinery:

```
animation/
├── animation_support.lua   shared: reference parsing, the build, assertions
├── book_spec.lua           index order, book skeleton, assets/model.lua, copied assets
├── flags_spec.lua          page add flag behaviour
├── blink_spec.lua          ┐
├── bounce_spec.lua         │
├── filter_spec.lua         │
├── linear_spec.lua         │  one page each, 8 cases
├── path_spec.lua           │
├── pulse_spec.lua          │
├── rotation_spec.lua       │
├── switch_spec.lua         │
└── tremble_spec.lua        ┘
```

A page spec is three lines plus a header that shows how the page is built:

```lua
--- blink_spec.lua
-- Reproduced with (test_reproducing_command prints this command and checks its
-- parameters against the reference scene):
--
-- kwik page add animation blink --force --project <project> \
--   --layer $KWIK_SAMPLE_BOOKS/…/blink/layers/bg.lua \
--   --layer $KWIK_SAMPLE_BOOKS/…/blink/layers/rect_0.lua --class blink \
--   --layer $KWIK_SAMPLE_BOOKS/…/blink/layers/ellipse_0.lua

local S = require("animation_support")
local M = {}
S.page_tests(M, "blink")
return M
```

Each page suite has a `test_reproducing_command` that **prints** the exact
command (the one `build()` runs, with `<project>` and `$KWIK_SAMPLE_BOOKS` for
readability) and asserts its `--layer`/`--class` parameters round-trip the
reference scene — so the documented command cannot drift from what the test does.
`book_spec.lua` does the same for `kwik book new`.

`animation_support.lua` reproduces `kwik5-sample-books/Solar2D/App/animation`
**once** — the first suite to run calls `prepare()`; the rest reuse the build — so
eleven suites cost one build. It is built with the CLI, one layer at a time:

1. `kwik book new animation <pages> --no-layer --select`
2. `kwik page add animation <page> --force --no-layer [--command …]` — the page
   skeleton, carrying `linear`'s `eventPlay`
3. `kwik layer add <layer> --book animation --pages <page> --shape <kind> --class <class>`
   per layer — generated from the plugin's templates, nothing read from the
   exporter, which is the incremental path a real project takes
4. the reference's assets and command modules are copied in — exporter and asset
   outputs, not something the CLI synthesises

Every layer here is therefore created **from scratch** (SPEC.md §19.8.1): the
layer body is rendered from the plugin's `shape/<kind>.lua` template, and each
class from `<group>/defaults/<class>.lua`. The reference is used only for the
target — the layer names, their classes and their kinds — never its files.

`import_spec.lua` is the one **opt-in import** case: it adds a layer with
`--layer <reference file>` and checks the copy is byte-identical and reported as
`source = "exporter"`.

The **target is read from the reference itself** (`index.lua` and each
`<page>.lua`), not hardcoded.

Per page it asserts:

| assertion | what it proves |
|---|---|
| the printed `kwik page add` command describes the reference scene | the documentation is verified |
| the scene declares exactly the reference layers, in order, with their classes | the reproduction is complete |
| the scene declares the reference commands | `linear` needs `eventPlay` |
| every `<layer>.lua` and `<layer>_<class>.lua` is **byte-identical** to the reference | the files are the reference's, not a lookalike |
| `components/<page>/layers/` holds exactly those files — no extras, none missing | the file set matches the scene |
| each class file's `name`, `class`, `properties`, `layerOptions`, `from`, `to`, `actions` parse equal to the reference's | the declarative properties survive |
| the component skeleton exists | the editor's layout, not just the scene |

plus the book skeleton, `index.lua` order, `assets/model.lua`, and that every
reference page was created (`book_spec.lua`).

Byte comparison normalises the one rewrite the CLI applies to class files
(`emitter_gemini.lua` → `<page>.json`, SPEC.md §19.4) before comparing, and
reports the first differing byte with a short window rather than dumping both
files. The animation book's class files contain no such reference, so in practice
the comparison is exact.

## `test/specs/layer/`

Layer CRUD (`kwik layer`), against a small throwaway project:

```
layer/
├── layer_support.lua   build the project, run the CLI, read scenes and PNG sizes
├── add_shape_spec.lua  shape is the default; presets, colours, conflicts, dry-run
├── add_image_spec.lua  reuse an existing asset, or a generated dummy at 1x/2x/4x
├── list_spec.lua       the read half, and the refusals
├── set_spec.lua        _properties.lua / class files, typing, --unset
├── remove_spec.lua     code + scene entry, --class, --images, all-or-nothing
└── scene_spec.lua      lib.scene directly: both scene shapes
```

`layer_support.lua` copies the plugin's `shape/` templates from the reference
checkout, so `layer add` renders real templates; without the reference the
suites skip. It also exposes a PNG-header reader so the dummy's size can be
asserted without a decoder.

These specs cover the **from-scratch** path — the default — and the opt-in
**import** path (`--layer <file>`), including that the report distinguishes them
(`"source": "generated" | "exporter" | "file"`).

| variable | default | meaning |
|---|---|---|
| `KWIK_SAMPLE_BOOKS` | `$HOME/GitHub/kwik5-sample-books` | the reference checkout; without it the spec skips |
| `KWIK_LUNATEST` | `test/lunatest.lua` | where `kwik test` finds lunatest |
| `KWIK_E2E_KEEP` | unset | `1` keeps the spec's temporary project |

`test/sample-books/` and `test/MyBook/` are scratch projects (gitignored); only
`test/lunatest.lua` and `test/specs/` are committed.
