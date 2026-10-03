---
name: kwik-spec-authoring
description: "Author or extend a kwik public test recipe (test/specs/<book>/<page>_spec.lua) that reproduces one page of a kwik5-sample-books reference book with raw `kwik` CLI commands. Use when asked to add a spec for a sample-book page, document how a book/page is built with kwik, regenerate the reference recipes, add a book_spec.lua, or explain/reproduce `test/specs/animation/linear_spec.lua`-style recipes. Covers deriving t1/t2 command blocks from the reference scene and layer files, the ref_<book>_support shim, M.props/$PROPS, and how to run the spec."
---

# Authoring a `kwik` public test recipe

A **public recipe** is `test/specs/<book>/<page>_spec.lua`: a lunatest module whose body
carries the literal `kwik` CLI commands that reproduce one page of a `kwik5-sample-books`
book. The suite runs exactly those commands and asserts the built page matches the
reference. The point of the file is that a human can **copy the command blocks into a
shell** and reproduce the page by hand.

Read `test/README.md` (the "public recipe vs internal test" split) and look at these before
writing anything:

| Read this | To learn |
|---|---|
| `test/specs/animation/linear_spec.lua` | the canonical shape: `M.props`, `t1` (create), `t2` (modify), `S.page_tests(M, page, t1, t2)` |
| `test/specs/support/reference_support.lua` | the generic machinery used by most books (`page_tests`, `book_spec`, `$PROPS`) |
| `test/specs/animation/animation_support.lua` | the richer animation-only machinery (asserts `kwik layer list` equality against the reference) |
| `test/specs/interaction/button_spec.lua` | commands + `--action` bindings + nested `--parent` layers |
| `test/specs/lingualSample/page2_spec.lua` | deep nesting and images |
| `test/specs/shape/rect_spec.lua` | the smallest generated recipe |

## The two machinery flavours

Most books (`asset`, `book`, `keyboard`, `lingualSample`, `page`, `particles`, `physics`,
`replacement`, `shape`, `snowMan`) use a thin per-book shim + the generic module:

```lua
-- test/specs/shape/ref_shape_support.lua   (one per book; create it if missing)
local shared = require("support.reference_support")
local M = { BOOK = "shape" }
function M.page_tests(mod, page, t1, t2) return shared.page_tests(mod, M.BOOK, page, t1, t2) end
function M.book_tests(mod) return shared.book_spec("shape") end
return M
```

`test/specs/animation/` uses `animation_support.lua` instead — same `page_tests(M, page, t1,
t2)` call shape, but it also builds the whole book, asserts `kwik layer list` output is
byte-identical to the reference, prints each class's `M.properties`, and verifies `t2`
landed. Use it when the target book is `animation`; use the shim for every other book.

## Inputs

- Reference checkout: `$KWIK_SAMPLE_BOOKS`, default `~/GitHub/kwik5-sample-books`.
- The page under `$KWIK_SAMPLE_BOOKS/Solar2D/App/<book>/`:
  - `index.lua` — the book's pages, in order.
  - `<page>.lua` — the scene: layers, their classes, the page's commands, nesting.
  - `components/<page>/layers/<layer>.lua` — the layer body: `width`/`height`, `x`/`y`,
    `color`, `shapedWith` (the shape kind), `imageFile` (an image).
  - `commands/<page>/<name>.lua` — a page command's module (only when the scene declares
    commands).
- The CLI in this repo: build with `go build -o kwik ./cmd/kwik`.

## Step 1 — derive the `t1` block (create the page)

Start with the page itself, then one `kwik layer add` per scene layer **in scene order**
(nesting: parent before child).

```
kwik page add <book> <page> --force --no-layer --project $PROJECT [--command <a,b>]
```

`--command` lists the names in the scene's `commands = { … }`. If any class binds an action
to a command (`--action onTap=<cmd>`), the command module must exist first:

```
kwik command add <name> --book <book> --pages <page> --project $PROJECT \
  --from $KWIK_SAMPLE_BOOKS/Solar2D/App/<book>/commands/<page>/<name>.lua
```

(For `animation`, `animation_support.lua` copies the whole `commands/` tree, so `page add
--command …` is enough. Every other book needs the explicit `command add --from`.)

Then each layer. Map every reference field to a flag:

| Reference (`components/<page>/layers/<layer>.lua` / `<page>.lua`) | `kwik layer add` flag |
|---|---|
| layer name (scene key) | first argument |
| `shapedWith = "new_rectangle"` (default) | `--shape new_rectangle` |
| `shapedWith = "new_ellipse"` | `--shape new_ellipse` |
| `shapedWith = "new_text"` | `--shape new_text` |
| `imageFile = "x.png"` / `kind = "pixel"` / `type = "png"\|"jpg"` | `--image` |
| `width`, `height` (a shape) | `--size <W>x<H>` (or nearest preset `ss\|s\|m\|l\|ll`) |
| `width`, `height` (an image) | `--dummy-size <W>x<H>` |
| `x`, `y` | `--x <n> --y <n>` |
| `color = { r, g, b, a }` | `--color #rrggbb[aa]` (round `r*255` etc.; drop `ff` alpha) |
| scene `class = { "a", "b" }` | `--class a,b` (skip the editor's `properties` marker) |
| a child table inside the parent | `--parent <parent>` on the child |
| parent layer with no geometry of its own | `--shape new_rectangle` |

Values in the reference are Lua, so evaluate arithmetic before writing the flag
(`width = 1920/4` → `--size 480x320`; `x = 424` stays `424`). A layer whose reference body
centres itself with `app.getCenter` (usually `bg`) is placed at the canvas centre:
`--x 960 --y 640` landscape, `--x 640 --y 960` portrait (`lib/layer.lua` `CANVAS`).

Colors: `{ 0.8, 0.8, 0.8, 1 }` → `#cccccc` (`0.8*255 = 204 = 0xcc`). The `animation` recipes
deliberately give `bg`/`rect_0`/`ellipse_0` *distinct* colours (`#ffffff`/`red`/`blue`) because
that suite asserts no two of them share a fill — follow that convention for `animation` only.

## Step 2 — derive the `t2` block (modify a class)

`t2` is optional. It is the `kwik layer set --class` command that changes properties on a
generated class, using `$PROPS` (fed from `M.props`):

```
kwik layer set rect_0 --book <book> --pages <page> --class <c> --project $PROJECT $PROPS
```

`M.props` is a plain table of the keys being set; nested tables flatten with dots:
`{ duration = 1500, loop = 2, layerOptions = { deltaX = 40 } }` becomes
`duration=1500 loop=2 layerOptions.deltaX=40`. Values arrive unquoted, so use bare words for
strings (`easing = "outBack"` → `easing=outBack`). Read the class file's `M.properties` /
`M.layerOptions` to pick keys that exist. A `command set … --actions '$PROPS'` form is used
when the modification targets an action (see `interaction/button_spec.lua`, where `M.props` is
the action list itself).

## Step 3 — write the files

Recipe (`test/specs/<book>/<page>_spec.lua`), for a book using the shim:

```lua
local S = require("ref_<book>_support")
local M = {}

M.props = { autoPlay = true }

local t1 = [[
kwik page add particles air_stars --force --no-layer --project $PROJECT
kwik layer add rect_0 --book particles --pages air_stars --project $PROJECT --shape new_rectangle --size 62x59 --x 424 --y 272.5 --color #cccccc --class particles
]]

local t2 = [[
kwik layer set rect_0 --book particles --pages air_stars --class particles --project $PROJECT $PROPS
]]

S.page_tests(M, "air_stars", t1, t2)

return M
```

For `animation`, `require("animation_support")` and keep the header comment that says the
blocks are copy-pasteable (see `linear_spec.lua`).

If the book has no `book_spec.lua`, add one so the index is checked too:

```lua
-- test/specs/<book>/book_spec.lua
return require("support.reference_support").book_spec("<book>")
```

Notes:

- The file is a lunatest module: it returns a table whose `test_*` functions are the tests.
  `S.page_tests` installs them and registers the shared build (one build per book per run).
- The spec directory is on `package.path`, so `require("ref_<book>_support")` resolves.
- `$PROJECT` is the throwaway (or `KWIK_TEST_PROJECT`) build root; `$KWIK_SAMPLE_BOOKS` is the
  reference root; `$PROPS` is `M.props` rendered. Only `t1`/`t2` expand them — do not hardcode
  absolute paths.
- Only write a spec for a book the CLI targets. `BTree*`, `elevenlab`, `TheLastSpark` are
  plugin/editor demos, not CLI targets.

## Step 4 — verify

```bash
go build -o kwik ./cmd/kwik                                  # ALWAYS rebuild: ./kwik runs the embedded Lua
./kwik test test/specs/<book>/<page>_spec.lua                # the one spec
./kwik test --lua-dir lua test/specs/<book>/<page>_spec.lua  # or run Lua/ from disk, no rebuild
./kwik test                                                  # whole suite (do not regress the 665)
```

Useful environment:

```bash
export KWIK_SAMPLE_BOOKS=~/GitHub/kwik5-sample-books
export KWIK_TEST_PROJECT=$PWD/test/specs-scratch             # keep the built project to open in the Simulator
./kwik test test/specs/<book>/<page>_spec.lua --verbose
```

Without a reference checkout the spec **skips** (it does not fail) — that is the contract, so
a green run with no `KWIK_SAMPLE_BOOKS` proves nothing. Confirm the skip reason is the missing
reference and not a page the CLI cannot express.

## Invariants to respect

- **Structural, not byte-identical.** A generated layer body is the plugin's template, not
  the exporter's PSD output. Never assert byte equality against the reference.
- **Never edit the reference checkout.** It is a read-only input (the shim stages a copy with
  its own `.kwik/project.json` when the generic machinery needs a project around it).
- **One spec per page.** `t1` creates exactly the page it is named for; do not build other
  pages in it. `zz_consistency_spec.lua` (and, for `animation`, the shared build) re-checks
  every page at the end, so a spec that mutates another page fails somewhere far away.
- **Scene order matters** — `layer add` appends, so list layers in the order the reference
  scene declares them; a parent must be added before its `--parent` children.
- **Nesting is one level for the generic path.** `layer add --parent` takes a top-level
  parent, so `page_tests` skips (and the shim refuses to build) a page nested more than one
  level deep; `animation_support` has the same limit. Do not try to encode deeper nesting.
- Names in the reference that the CLI cannot generate (a class with no plugin template) must
  be left out of `--class`, not invented.

## Quick checklist

1. `cat` `<book>/index.lua` → confirm the page exists.
2. `cat` `<book>/<page>.lua` → layer names, classes, commands, order, nesting.
3. For each layer, `cat` `components/<page>/layers/<name>.lua` → kind, size, x/y, color.
4. Emit `ref_<book>_support.lua` (if missing), `<page>_spec.lua`, `book_spec.lua` (if missing).
5. `go build -o kwik ./cmd/kwik && ./kwik test test/specs/<book>/<page>_spec.lua`.
6. Run `./kwik test` and confirm the pass count went up, with nothing broken.
