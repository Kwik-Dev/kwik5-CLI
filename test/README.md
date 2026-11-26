# Tests

Two layers:

| | |
|---|---|
| `go test ./...` | unit and contract tests for the Go host and the Lua libs |
| `kwik test` | lunatest specs that drive the real CLI, headlessly |

## Public recipes vs internal tests

The specs come in two kinds, and the difference is deliberate:

| | |
|---|---|
| **public recipes** | `test/specs/animation/`, `test/specs/interaction/` and `test/specs/layer/` — one `<page>_spec.lua` per page of a sample book. Each is a self-contained, copy-pasteable recipe in the same shape: `M.props`, `t1` (create the page), `t2` (modify it), `S.page_tests(M, "<page>", t1, t2)`. They document how the CLI reproduces a book. |
| **generated reference recipes** | `test/specs/<book>/<page>_spec.lua` for every other sample book (`asset`, `book`, `keyboard`, `lingualSample`, `page`, `particles`, `physics`, `replacement`, `shape`, `snowMan`). Same shape as the recipes above — `M.props`, literal `t1`/`t2` command blocks, `S.page_tests(M, "<page>", t1, t2)` — with the commands derived from the reference scene. Structural recipes: the generated bodies are the plugin's templates, not the exporter's output. |
| **internal tests** | `test/internal/layer/` (CRUD edge cases), the `*_support.lua` modules (the build/assert machinery the recipes `require`), and the Go `*_test.go` unit tests under `test/go/`. |

A public recipe carries only the raw CLI commands a user would type; everything
else — reference parsing, the shared build, the assertions — lives in the support
module beside it. `$PROJECT` expands to the recipe's temporary project and
`$KWIK_SAMPLE_BOOKS` to the reference checkout, so the blocks are copyable shell
commands too.

## lunatest specs

`test/lunatest.lua` is the same library the Solar2D projects bundle
(`Solar2D/lua_modules/lunatest.lua`, MIT, © 2009 Scott Vokes). `kwik test` runs
it inside the CLI's own Lua VM — no Lua interpreter, no Node, no npm.

```bash
cd kwik5-CLI
./kwik test                                              # every *_spec.lua under test/specs/ and test/internal/
./kwik test test/specs/animation/blink_spec.lua          # one spec
./kwik test test/internal/                               # only the internal tests
./kwik test --verbose                                    # keep the CLI's own output
./kwik test --json                                       # machine-readable summary
```

Specs are discovered as `*_spec.lua` at any depth under the default dirs
(`test/specs`, then `test/internal`), or under whatever files/dirs/`--dir` you
pass. Each spec's directory is put on `package.path`, so a spec can `require` a
support module that sits next to it.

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

### Capturing output: restore globals one statement each

Most support modules capture what a command prints by swapping the global
`print` (and `io.write`/`io.read`) for a function that appends to a table. Two
rules keep that safe, and both matter:

- **Restore one target per statement.** Write

  ```lua
  print = real_print
  io.write = real_write
  ```

  and *not* `print, io.write = real_print, real_write`. gopher-lua v1.1.2
  mis-assigns a multi-target assignment that mixes a global with a table field:
  the value lands in the wrong place, and the global ends up holding something
  that is not a function. On 2026-11-24 exactly that left `print` holding the
  `io` table, and the 36 public recipe specs that call `print("")` — the layer,
  animation and interaction books — failed with *"attempt to call a non-function
  object"* for no reason of their own. The offending shape existed in
  `test/internal/tui/tui_support.lua`, `test/internal/skill/skill_support.lua`
  and `test/internal/install/update_spec.lua`.
- **A capture must put back what it took, even on error.** `pcall` the command,
  restore, and only then re-raise.

The runner does not rely on either rule: `lua/commands/test.lua` snapshots
`print`, `io.write` and `io.read` before any spec runs, repairs them after every
test, and reports the spec that leaked —

```
warn test_line_mode_quits_on_q left print (table)
==> 822 passed, 0 failed, 0 error(s), 4 skipped, 1 spec(s) leaked a global
```

`--json` carries the same list as `leaked_globals`, and
`test/go/test_globals_test.go` fails if a leak reappears (it runs the two
capturing suites and asserts the list is empty), so this class of bug cannot come
back silently.

## Other books: the generated reference recipes

`test/specs/<book>/<page>_spec.lua` covers the remaining `kwik5-sample-books` books
(`asset`, `book`, `keyboard`, `lingualSample`, `page`, `particles`, `physics`, `replacement`,
`shape`, `snowMan`; `BTree*`, `elevenlab` and `TheLastSpark` are plugin/editor demos, not CLI
targets). A spec has the established recipe shape — `M.props`, literal `t1`/`t2` command blocks,
`S.page_tests(M, "<page>", t1, t2)` — with the commands derived from the reference page (each
layer's `--shape`/`--image`, `--size`, `--x`/`--y`, `--color` and `--class`; `$PROPS` from
`M.props`). The shared `test/specs/support/reference_support.lua` runs the blocks and asserts:

1. `kwik layer add` per reference layer (kind from its reference file; classes the CLI can
   generate — the editor's `properties` marker is not a class and is skipped),
2. the page declares the same layers, and every generated file compiles.

These are **structural** recipes — they show the command for each layer/class, not byte-identical
output. They skip without `KWIK_SAMPLE_BOOKS`, and a page the CLI cannot express is skipped with the
reason (`book/portrait` nests two levels deep, and `layer add --parent` takes a top-level parent).

To author one by hand (or with an AI agent), the step-by-step derivation from the reference scene
and layer files — the field → flag mapping, the `t1`/`t2` templates, and the verification commands —
lives in **`.pi/skills/kwik-spec-authoring/SKILL.md`** (a project skill, auto-discovered by pi).

## `test/specs/animation/`

The canonical **public recipes**: one `<page>_spec.lua` per page, plus the internal
shared machinery.

```
animation/
├── animation_support.lua   shared: the build, the layer-list comparison, assertions
├── book_spec.lua           the raw `kwik book new`, index order, book skeleton, assets
├── flags_spec.lua          page add flag behaviour
├── blink_spec.lua          ┐
├── bounce_spec.lua         │
├── filter_spec.lua         │
├── linear_spec.lua         │  one page each, 10 cases
├── path_spec.lua           │
├── pulse_spec.lua          │
├── rotation_spec.lua       │
├── switch_spec.lua         │
└── tremble_spec.lua        ┘
```

Each page spec carries the **raw kwik CLI commands** that create its page, so
the test and the documentation are the same text and a human can copy the block
into a shell (`PROJECT=… ./kwik …`):

```lua
--- blink_spec.lua
local S = require("animation_support")
local M = {}

S.page_tests(M, "blink", [[
kwik page add animation blink --force --no-layer --project $PROJECT
kwik layer add bg --book animation --pages blink --project $PROJECT --shape new_rectangle
kwik layer add rect_0 --book animation --pages blink --project $PROJECT --shape new_rectangle --class blink
kwik layer add ellipse_0 --book animation --pages blink --project $PROJECT --shape new_ellipse
]])

return M
```

`animation_support.lua` reproduces `kwik5-sample-books/Solar2D/App/animation`
**once** — the first suite to run calls `prepare()`; the rest reuse the build — so
the eleven suites cost one build. It runs the raw blocks verbatim (nothing is
generated from Lua), in reference order:

1. the raw `kwik book new animation <pages> --no-layer --select` from `book_spec.lua`
2. each page's raw block: `kwik page add …` (the skeleton, carrying `linear`'s
   `eventPlay`) followed by one `kwik layer add …` per layer
3. the reference's assets and command modules are copied in — exporter and asset
   outputs, not something the CLI synthesises

Every layer is therefore created **from scratch** (SPEC.md §19.8.1): the layer
body is rendered from the plugin's `shape/<kind>.lua` template, and each class
from `<group>/defaults/<class>.lua`. The reference checkout supplies the plugin
templates and the target — the layer names, their classes and their kinds — never
its files.

### Validating the layers with `kwik layer` itself

`prepare()` also writes a **reference project** in `/tmp`: a kwik manifest next to
a copy of the reference's own `index.lua` and `<page>.lua` files. The CLI is then
pointed at both projects and the two listings must be identical:

```bash
kwik layer list --book animation --pages <page> --project <reference> --json
kwik layer list --book animation --pages <page> --project <built>     --json
```

That is `test_layer_list_matches_the_reference`, and it asserts the exact same
layer and class structure on both sides — the CLI's reader is the oracle, so a
page the CLI builds but cannot re-read fails the suite. (This is how the suite
found that `lib/scene.lua` counted the `}` in the reference scenes'
commented-out `class={ … }` lines.)

The **target is read from the reference itself** (`index.lua` and each
`<page>.lua`), not hardcoded: `test_reproducing_command` prints the raw block and
checks its layer/`--class` arguments round-trip the reference scene.

Each page spec also carries an optional second raw block of
`kwik layer set --class …` commands — the **modification** case
(`test_class_properties_can_be_modified`). The suite prints every class's
`M.properties` and `M.layerOptions` (so a reader learns what the class accepts),
runs the commands, and checks each named key landed and the file still compiles.
`--unset` and `layerOptions.<key>` are exercised too (on `bounce` and `linear`).

Every page spec names its properties once as a table and refers to it with
`$PROPS` (`linear_spec.lua` also shows a nested `layerOptions`):

```lua
M.props = { duration = 1500, loop = 2, layerOptions = { deltaX = 40 } }
-- the command block:  … --class linear --project $PROJECT $PROPS
```

Nested keys flatten with dots (`layerOptions.deltaX=40`), and the command the
suite prints and runs carries the concrete arguments, so it is still copyable.
Pass the table as `page_tests`' fifth argument, or set it as `M.props`.

Per page it asserts:

| assertion | what it proves |
|---|---|
| `kwik layer list` on the reference and on the built page is identical | the exact layer/class structure is reproduced |
| the raw block's `layer add` names match the reference scene | the copyable commands cannot drift from the reference |
| the scene declares exactly the reference layers, in order, with their classes | the reproduction is complete |
| the scene declares the reference commands | `linear` needs `eventPlay` |
| every `<layer>.lua` is the CLI's rendering of the plugin's `shape/<kind>.lua` and compiles | the layer is generated from a template, not copied from the exporter |
| each raw `layer add` carries the `--size` preset nearest the reference layer's own width/height | the page is reproduced at the reference's scale, not at one default size (the reference's `bg` is 480×320, so it is `--size s`) |
| each raw `layer add` carries the reference's `--x`/`--y` and an explicit `--color` (`bg` is centred on the canvas; `bg`/`rect_0`/`ellipse_0` must not share a fill) | the shapes sit where the reference puts them and are individually visible — the reference reuses one grey for `rect_0` and `ellipse_0`, which hides them on the `bg` |
| `components/<page>/layers/` holds exactly those files — no extras, none missing | the file set matches the scene |
| each class file names its class and compiles | the class is generated, not a lookalike |
| each generated class **loads and matches the reference's runtime contract** (same `components.kwik.layer_<x>` mixin; an effect class has a populated `filterTable` entry and `to`/`from`) | the class is *runnable*, not merely parseable — a compile check misses a class that fails when the Simulator loads the page |
| each raw `kwik layer set --class` change is in the class file | the class's documented properties are editable |
| the component skeleton exists | the editor's layout, not just the scene |

plus the book skeleton, `index.lua` order, `assets/model.lua`, and that every
reference page was created (`book_spec.lua`).

`zz_consistency_spec.lua` is the **end-of-run invariant** (`zz_` sorts last): once every
other animation spec has run, it re-reads every page with the CLI's own reader and
re-checks the layers directory. The per-page checks above run inside each page's own
suite, so a spec that runs later can mutate a page whose checks have already passed and
stay green — a spec that adds a scratch layer, say — and the per-page check cannot see
that. This one can (`blink no longer matches the reference (a later spec changed it?)`).

The **opt-in import** path (`--layer <file>`, byte-identical copy plus
`source = "exporter"`) is not a page recipe — there is no such page — so it lives with
the other CLI-level cases in `test/internal/layer/add_shape_spec.lua`, not here.

## `test/internal/layer/`

Layer CRUD (`kwik layer`), against a small throwaway project — the **internal**
side of the suite:

```
layer/
├── crud_support.lua    build the project, run the CLI, read scenes and PNG sizes
├── add_shape_spec.lua  shape is the default; presets, colours, conflicts, dry-run
├── add_image_spec.lua  reuse an existing asset, or a generated dummy at 1x/2x/4x
├── action_spec.lua     a class's M.actions checked against the page's commands (SPEC §19.9)
├── copy_action_spec.lua book new / page add: a copied class's M.actions, at creation severity
├── list_spec.lua       the read half, and the refusals
├── set_spec.lua        _properties.lua / class files, typing, --unset
├── remove_spec.lua     code + scene entry, --class, --images, all-or-nothing
└── scene_spec.lua      lib.scene directly: both scene shapes
```

`crud_support.lua` copies the plugin's `shape/` templates from the reference
checkout, so `layer add` renders real templates; without the reference the
suites skip. It also exposes a PNG-header reader so the dummy's size can be
asserted without a decoder.

These specs cover the **from-scratch** path — the default — and the opt-in
**import** path (`--layer <file>`), including that the report distinguishes them
(`"source": "generated" | "exporter" | "file"`).

## `test/internal/interact/`

`kwik interact` — listing a project's layer objects and the dispatch request the
command builds for the interaction endpoint:

```
interact/
├── interact_support.lua  builds a throwaway project (no reference checkout needed)
└── dispatch_spec.lua     list, dry-run request bodies, page resolution, exit codes
```

`interact_support.lua` writes the manifest, `main.lua` and two scenes itself, so
these specs never skip. They assert the CLI side only: `interact list` reads the
scenes, `interact send --dry-run` prints the exact request body, an unknown
channel is exit 1, and an unreachable endpoint is exit 4.

The endpoint itself is stubbed in the **Go** tests: `test/go/interact_test.go` starts an
`httptest` server, points `interact send --url <stub>` at it, and asserts the
method, path, `Content-Type` and JSON body that reached it, plus a `success:false`
body (exit 3), a silent dispatch (`--expect-events`, exit 3) and an unreachable
one (exit 4). `host/http_test.go` covers the `kwik.http.request` binding
directly.

## `test/internal/editor/`

`kwik editor` — the editor controller (`lua/lib/editor_controller.lua`), the
headless JSONL session (`lua/lib/editor_session.lua`) and the command
(`lua/commands/editor.lua`). The design is `../docs/EDITOR.md`; the test contract
is `../docs/EDITOR-TESTING.md`.

```
editor/
├── editor_support.lua   builds a throwaway project (no reference checkout needed)
├── controller_spec.lua  attach/dispatch, target normalization, the catalog, writes
├── required_spec.lua    a missing address is a usage error; find/close
├── matrix_spec.lua      the §4.7 matrix: one happy + one diagnosed failure per row
├── invariants_spec.lua  no fixed timers, result-or-raise, no print
├── equality_spec.lua    controller data == the real `kwik <noun> --json` document
└── cli_spec.lua         cli.main: `kwik editor …`, exit codes, the equality case
```

The live adapter (select/right-click/interact/screenshot) is stubbed in the **Go**
tests — `test/go/editor_live_test.go` (httptest) and the protocol in
`test/go/editor_test.go` — so `./kwik test` stays network- and Simulator-free. The
argv layer of the headless session (`--out`, `--continue`, `--dry-run`, the bare
`kwik editor` form) is `test/go/editor_cli_test.go`. `matrix_spec.lua`'s three
rendered rows need the plugin template tree from `KWIK_SAMPLE_BOOKS` and skip with
a reason without it, like the `layer`/`class` specs.
`equality_spec.lua` and `cli_spec.lua` are the "one writer" guardrail: the
controller's `data` must equal what `kwik layer get … --json` prints on the same
project.

## `test/internal/setup/`

`kwik setup` — the ask-first, never-escalate command surface (SPEC.md §30):

```
setup/
└── setup_spec.lua   usage errors, print mode's document, skip installs nothing
```

Every case answers non-interactively (`--tools=print` / `--tools=skip`) or is a
usage error, so a spec run can never install anything. The probes themselves are
injected in `test/go/toolchain_test.go`, which is where the pinned facts live: the
catalog order, the venv path, `wrong`/`no-theora` for an ffmpeg without libtheora
(RVC.3b), `wrong`/`no-packages` for a python3 that cannot import them, iconutil
only on darwin, the seven platform install plans (exec vs print — a print-only plan
has **no** steps), the root block's exact text, and the print-only menu having no
"install it now". The apt and winget branches run on any host through
`KWIK_TEST_TOOLCHAIN_PLATFORM` (**test-only**, the `KWIK_TEST_RELEASE_API` pattern);
nothing in `kwik help` or `README.md` mentions it.

## `test/internal/font/`

`kwik font` — the pinned catalog and where `fetch` would put it (SPEC.md §27.3):

```
font/
├── font_support.lua   two throwaway projects: one book (target resolves) and two (fallback)
└── font_spec.lua      list shape, the target rule, --font selection, usage errors, dry run
```

`list` reads nothing but the catalog, so its specs need no project; every `fetch`
here is `--dry-run`, so no spec downloads a font and none needs the network
(`font_spec.lua` asserts that a dry run creates neither the target directory nor
a file in it).

The download half is `test/go/font_test.go`: an `httptest` stub serves the
pinned paths and the spec patches `lib.fonts.catalog` so one entry expects the
stub's digest (the stub cannot serve the real 146 KB font). It asserts that the
first fetch writes the pinned bytes, the second is `skipped` **without a
request** (the digest of the file on disk, via `kwik.fs.sha256`), that `--force`
re-downloads and that bytes the catalog does not pin are exit 4 with no file
left behind. `KWIK_TEST_FONT_BASE` is **test-only**: it replaces each catalog entry's
scheme+host, so the stub stands in for the origin while the CLI still asks for
the pinned path. Nothing in `kwik help` or `README.md` mentions it.

## `test/specs/interaction/`

Command actions (`kwik command`) on the reference **`interaction`** book, laid out like
`test/specs/animation/`: a book directory with one spec per page.

```
interaction/
├── interaction_support.lua  the build, the reference comparison, the assertions
├── book_spec.lua            index order, every page present, its reference layers
├── button_spec.lua          ┐
├── shake_spec.lua           │  one page each: layers, commands, modules, models
├── spin_spec.lua            │
├── swipe_spec.lua           ┘
├── dispatch_stub.lua        the stub HTTP endpoint (records requests, answers like the real one)
├── dispatch_spec.lua        the dispatch command examples, run without assertions
└── dispatch_spec_assert.lua the same commands with assertions (run it directly)
```

Each page spec carries the raw CLI commands it runs, like the animation specs —
`M.props`, `t1` creates the page from scratch (its layers and classes, then its
commands; run once by the shared build), `t2` edits a command (run by the suite,
then restored):

```lua
M.props = {
  { command = "animation.play", params = { target = "rect_0" } },
}

local t1 = [[
kwik page add interaction spin --force --no-layer --project $PROJECT
kwik layer add bg --book interaction --pages spin --project $PROJECT --shape new_rectangle
kwik layer add rect_0 --book interaction --pages spin --project $PROJECT --shape new_rectangle --class spin
kwik layer add ellipse_0 --book interaction --pages spin --project $PROJECT --shape new_ellipse
kwik command add spinAction --book interaction --pages spin --project $PROJECT --from $KWIK_SAMPLE_BOOKS/Solar2D/App/interaction/commands/spin/spinAction.lua
]]

local t2 = [[
kwik command set spinAction --book interaction --pages spin --project $PROJECT --actions '$PROPS'
]]

S.page_tests(M, "spin", t1, t2)
```

`$PROPS` expands from `M.props` — as `key=value` arguments when it is a map (the
animation recipes) and as the JSON `--actions` list when it is a list of action
tables (the interaction recipes).

`interaction_support.lua` reproduces the pages that use action commands (`button`, `shake`,
`spin`, `swipe`) **from scratch**: `book new interaction <pages> --no-layer` lays down the book,
the plugin's `components/pageX` (the `shape/` templates and the `<group>/` class defaults) and
`commands/pageX` templates and `commands/model.lua` are copied in, and then each page's
`t1` runs: `page add --no-layer`, one `layer add … --class …` per scene layer, and one
`command add --from <reference module>` per scene command. Nothing is read from the reference's
layer files — only its scenes (the target), its command modules (the opt-in import), and, for the
`button` page, its layer files' `width`/`height`/`x`/`y`.

The reference `button` layers are PSD **images** (`kind = smartObject`, `type = "png"`), so that
page's `t1` uses `--image` instead of a shape. Its `$GEOM` token expands to
`--dummy-size WxH --x=… --y=…` read from the reference layer file (`M.image_flags`,
`M.reference_geometry` — a small arithmetic evaluator, since the exporter writes `741 - 437`
and `1450 + (1239 -1450)/2`). The dummy PNG is generated at the reference's design size and
the runtime scales it, so the stand-in keeps the reference's own size and position. The dummy
colour is the recipe's (`#rrggbbaa`, so overlapping stand-ins blend instead of hiding).

Per page it asserts:

| assertion | what it proves |
|---|---|
| the reproduced page has the reference's layer/class structure, in order | the scratch page matches the reference (read back by `kwik layer list`) |
| every layer and class file was generated and compiles | the layer body is the plugin's `shape/<kind>.lua`; the class is the plugin's defaults |
| a `$GEOM` page's image layers carry the reference's own `width`/`height`/`x`/`y` (`button`) | the stand-in reproduces the reference's size and position, not a default |
| the raw `t1` block's `command add` names match the reference scene | the copyable commands cannot drift from the reference |
| every reference command is in the scene list, in order | the scene is reproduced (the list is a set) |
| every command has a module and a model | the paired files are written |
| each imported module is byte-identical to the reference | the import path copies, not re-renders |
| every module compiles | the generated/imported code is valid Lua |
| each model JSON round-trips the module's `ActionCommand.model` | the declarative half survives |
| the raw `t2` `command set` edit changes the module and its action list, and restoring the reference module puts the page back | the edit path |
| a rendered command carries the action list | the `--actions-file` render path (`shake` only; the other pages skip it) |

plus the book's index order and that every action page exists, in `book_spec.lua`.

The interaction book's `shake` page names `shakeAction` twice; the CLI's list is a set, so the
suite normalises the reference and the built list before comparing. The render test's
temporary `renderedCommand` is filtered out of the order comparison and removed afterwards, so
the tests do not depend on lunatest's order.

`lib.action`'s catalog/validate/render and `lib.scene`'s command list also have Go unit tests
(`test/go/action_test.go`), which run without the reference checkout.

### `dispatch_spec.lua` — the interaction endpoint

`SPEC_interaction_endpoint.md` section 8 is the test plan, and the suite follows
it on the reference **`button`** page: `kwkwitch` (a tap listener, `btaps = 1`)
and `readMe/en` (a widget button on `obj.on`). Two files, so the commands stay
readable:

- **`dispatch_spec.lua`** is the human-readable list of `kwik interact …`
  commands (T1–T11), each a copy-pasteable block. It carries the same
  `M.props` + `t1` + `t2` recipe as `button_spec.lua`, registered with
  `S.page_tests(M, "button", t1, t2, { asserts = false })` — the shared build
  creates the page from scratch once, but the page's own assertions stay in
  `button_spec`. Its tests run each command (so the examples are real commands,
  not stale comments) but assert nothing, which is what keeps the file readable
  in `kwik test`.
- **`dispatch_spec_assert.lua`** is the same file with the `lunatest.assert_*`
  lines added: it runs each command and checks the request and response. It is
  not named `*_spec.lua`, so `kwik test` does not discover it as a second suite;
  run it directly for the checks:
  `./kwik test test/specs/interaction/dispatch_spec_assert.lua`.

The endpoint is under construction, so `dispatch_stub.lua` starts a small
**Python HTTP stub** in place of it. The stub records every request (method,
path, `Content-Type`, body) to a JSON-lines file and answers the way the real
endpoint does for those two layers, which is what lets one suite cover T1 (tap
fires the tap button), T2 (`numTaps` is honored, so `btaps=1` filters a double
tap), T3 (`release` runs the widget button), T4 (a tap on the widget button is
accepted but silent — and `--expect-events` turns that into exit 3), T6
(`target` is injected, `--no-target` opts out), T8 at the request level (an
editor channel carries `--table`) and T11 (an unknown channel sends nothing).
No Simulator is needed.

The suite needs the sample-books checkout for the reference page
(`KWIK_SAMPLE_BOOKS`), and `python3` for the stub; without either it skips. The
stub is stopped in `suite_teardown`, so it does not outlive the suite.

## `test/specs/layer/`

The public **CRUD recipes**, one per page of the reference **`layer`** book (`properties`,
`addCode`, `lang`) — each page holds `bg`, `rect_0`, `ellipse_0`:

```lua
local t1 = [[
kwik page add layer properties --force --no-layer --project $PROJECT
kwik layer add bg --book layer --pages properties --project $PROJECT --shape new_rectangle
kwik layer add rect_0 --book layer --pages properties --project $PROJECT --shape new_rectangle
kwik layer add ellipse_0 --book layer --pages properties --project $PROJECT --shape new_ellipse
]]

local t2 = [[
kwik layer set rect_0 --book layer --pages properties --project $PROJECT $PROPS
]]

local t3 = [[
kwik layer add scratch --book layer --pages properties --project $PROJECT --shape new_rectangle
kwik layer remove scratch --book layer --pages properties --project $PROJECT
]]

S.page_tests(M, "properties", t1, t2, t3)
```

`t1` is **create** (`layer add` from the plugin's `shape/` templates), `t2` is **update**
(`layer set … $PROPS`, the durable `_properties.lua` override), `t3` is **delete** (`layer add`
+ `layer remove`). Per page it asserts:

| assertion | what it proves |
|---|---|
| the page's layer structure matches the reference, in order | create (read back by `kwik layer list`) |
| the raw `t1` block's `layer add` names match the reference scene | the copyable commands cannot drift |
| every layer file was generated and compiles | the layer body is the plugin's `shape/<kind>.lua` |
| the raw `t2` `layer set` wrote each property to `<layer>_properties.lua` | update |
| the raw `t3` add-then-remove leaves no layer file, override or scene entry | delete |

plus the book's index order and that every page exists, in `book_spec.lua`. The internal CRUD
edge cases (presets, dummy images, conflicts, `--unset`, dry-run) stay in
`test/internal/layer/`.

## `test/e2e/` — the real Simulator

`test/e2e/pages_spec.lua` is the end-to-end check the headless specs cannot make:
it opens **every page of a real project in the actual Simulator**, one at a time.
For each page it patches `Solar2D/main.lua`'s `env.book`/`env.page`, runs
`kwik run`, waits for the editor's asset scan (the page has loaded), stops the
Simulator and fails if the log gained an `ERROR` line or the page never finished
loading. The caller's `main.lua` is restored afterwards.

A class file that compiles, and a scene `kwik layer list` reads back, can still
explode the moment the runtime builds the layer — those errors only exist in the
Simulator, which is why this layer exists.

```bash
KWIK_TEST_PROJECT=$PWD/test/sample-books ./kwik test test/e2e   # launches the Simulator once per page
```

It is deliberately **not** in the default `kwik test` scan (which launches no
Simulator); point it at a project with `KWIK_TEST_PROJECT` (default
`test/sample-books`) and it skips without a project or without the Simulator.
Each page is a separate test, so a broken page names itself. `e2e_support.lua` is
the machinery; a launch that produces no output at all is retried, because that
is a Simulator single-instance race, not a page result.

| variable | default | meaning |
|---|---|---|
| `KWIK_SAMPLE_BOOKS` | `$HOME/GitHub/kwik5-sample-books` | the reference checkout; without it the spec skips |
| `KWIK_LUNATEST` | `test/lunatest.lua` | where `kwik test` finds lunatest |
| `KWIK_E2E_KEEP` | unset | `1` keeps the spec's temporary project |
| `KWIK_TEST_PROJECT` | `test/sample-books` | the real project `test/e2e` opens pages in |

`test/sample-books/` and `test/MyBook/` are scratch projects (gitignored); only `test/lunatest.lua`,
`test/specs/` (public recipes), `test/internal/` (internal tests) and `test/e2e/`
(the Simulator end-to-end spec) are committed.
