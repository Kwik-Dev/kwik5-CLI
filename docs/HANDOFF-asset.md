# Handoff — the asset library (`kwik asset`)

A feature handoff for a future session. Read `HANDOFF.md` first for the repo state, then this.
Paths are relative to the repository root unless they start with `docs/`; this document lives in
`docs/`.

**State: implemented and fixture-verified (ROADMAP Phase 2, landed 2026-10-03).** The contract, the
CLI command surface and the editor-side changes are written down, and a real reference book
(`test/reference-books`, book `asset`) has been built and rendered end-to-end in the Simulator
(**9/9 pages, no errors**). The `kwik asset` command (`list`/`show`/`check`/`link`/`unlink`/`sync`),
the `--asset` shortcut on `layer add`/`layer set`, and the README section all **landed on `main`**
with the Phase 2–7 stack (`acd5d70`). Two things remain: the `--copy` import flag (SPEC §23.3, Q34),
and the **editor half**, which is specified in `kwik5-plugin/kwik/editor/asset/SPEC.md` but not
implemented there (§6.2). See `HANDOFF.md` for the authoritative current state.

---

## 1. Goal

Give the CLI the console equivalent of the Kwik editor's **asset panel**
(`lua_modules/kwiksher/kwik/editor/asset/`): list the files in a book's `assets/` folder, bind one
of them to a layer's class (the "choose a video from the table, set it on a layer" flow) or to an
audio page component, and keep `<book>/assets/model.lua` — the page/layer link map — in step.

Class files already name an asset (`M.properties.url`, `M.properties.filename`, `sync`'s
`audioProps.filename`); what was missing is (a) a way to set that from the console, and (b)
anything that writes `model.lua`, which today is written only by the editor, destructively.

## 2. Where things stand

| | State |
| **Spec (CLI)** | `SPEC.md` §23, complete: §23.1 verified editor behaviour, §23.1.1 sample-book survey, §23.1.2 how `kwik/editor` writes `model.lua`, §23.1.3 the editor's disabled test suite, §23.2–§23.7 surface/rules, §23.8 resolved questions, §23.9 test plan, §23.10 the editor contract, §23.11 the reference book |
| **Spec (editor)** | `kwik5-plugin/kwik/editor/asset/SPEC.md` (new, untracked there) — the editor half, with an implementation-status table and the defects |
| **README** | **done** — the asset section and command-table rows, landed with Phase 2 on `main`. `--copy` is still marked *(planned)* |
| **Reference book** | **built** — `test/reference-books/` (9 pages, real media, `model.lua`, scenes, classes), with `PLAN.md` (why) and `BUILD.md` (how) |
| **E2E** | **green** — `KWIK_TEST_PROJECT=$PWD/test/reference-books ./kwik test test/e2e` → `9 passed, 0 failed` |
| **Defects** | `ISSUES.md` #24–#29, all found by this work |
| **`kwik asset`** | **`show`/`list`/`check`/`link`/`unlink`/`sync` implemented** (`feat/asset`, ROADMAP 2.1–2.5), incl. the page-level `link --class audio` and the `--asset` shortcut |
| **`--asset`** | **implemented** on `layer add` / `layer set` (ROADMAP 2.4) |
| **`--copy`** | **not implemented** — the import path (SPEC §23.3, Q34); the only spec'd `asset` flag without code |
| **Editor changes** | **not implemented** — the plugin spec (`kwik5-plugin/kwik/editor/asset/SPEC.md`) is the plan; see §6.2 |

## 3. The contract (do not re-derive it)

`SPEC.md` §23 is authoritative. The short version:

**`<book>/assets/model.lua` sections.** `audios`, `syncs`, `videos`, `particles`, `sprites`,
`www` (linkable — every entry is something a class references), plus `images`, `fonts`,
`thumbnails` (registry — plain file lists with `links = {}`).

**Entry.** `{ name, path, links }`, plus optional `sheetInfo` (sprites).
Key = `path .. "/" .. name` for a file asset, `path` alone for a **folder** asset (`video_png`:
`{ name = "my_png_seq", path = "videos/my_png_seq" }`). `path` is the folder under `assets/`,
nothing stripped.

**Link.** `{ page, layers = { … } }`, at most one per page per entry; `layers` absent for a
page-level asset (audio/sync).

**Class → asset binding** (verified against the sample books, SPEC §23.1 / §23.4):

| class | property | example |
| `video` | `properties.url` | `videos/kwikplanet.mp4` |
| `video_png` | `properties.url` (the **folder**) | `videos/my_png_seq` |
| `particles` | `properties.filename` | `particles/air_stars.json` (the emitter, not the texture) |
| `sprite` | `properties.filename` + `properties.sheetInfo` | `sprites/uma.png` / `sprites/uma.lua` |
| `web` | `properties.url` (subpaths kept, under `assets/www/`) | `pages/app/index.html` |
| `sync` | `audioProps.filename` + `textProps.sentenceDir` | `sync/alphabet.mp3` / `sync/alphabet` |
| `audio` | `properties.filename` + `properties.folder` (page component, no layer) | `Thunder.wav` + `short` |

## 4. The reference book (`test/reference-books`)

Built and tracked (`.gitignore` has the exceptions). Book `asset`, nine pages —
`audio, video, video_png, particles, sprite, sync, web, image, thumbnails` — each with the layer
and class that names its asset, the real media copied from `kwik5-sample-books`, and the desired
`assets/model.lua`. `PLAN.md` §6 is the literal file; `BUILD.md` reproduces the build.

It exists so the command does not invent its output:

- `kwik asset check` must exit 0 on it (it is consistent by construction);
- `kwik asset show --json` must equal its `model.lua` entry for entry;
- `link` / `sync` on a temp copy must reproduce it.

**How to run the e2e** (the fixture ships without `lua_modules`):

```bash
TPLLM=$PWD/test/MyBook/Solar2D/lua_modules      # any installed plugin tree
ln -s "$TPLLM" test/reference-books/Solar2D/lua_modules
KWIK_TEST_PROJECT=$PWD/test/reference-books ./kwik test test/e2e
mv test/reference-books/Solar2D/lua_modules /tmp/ref-lua-modules
```

Expected `9 passed, 0 failed`. It launches the Simulator once per page (~4 min).

## 5. Defects this work surfaced

| # | what | status |
| #24 | `video_png` template: missing comma after `suffix = ""` → invalid Lua | open (upstream template) |
| #25 | `sprite` template: `frames = { table: 0x… }` (Mustache stringifies a table) → invalid Lua | open (upstream template) |
| #26 | `sync` template: `fontColor = { , , , }` (3-element default not normalised) → invalid Lua | open (upstream template) |
| #27 | `video_png` class requires `layer_video`, not `layer_video_png` | open (upstream template) |
| #28 | `layer add --image` renders a layer that errors at runtime (`setPropsFromDisplayObject`) | **fixed in `kwik5-plugin@develop` (`bd95508`), not released** |
| #29 | a class name containing `_` (`video_png`) breaks `layerMod` derivation | open (plugin `Application.lua:60-84`) |

**Why it matters for this feature:** #24–#26 mean a class the CLI generated today may not parse at
all. `kwik asset check`/`sync`/`link` must therefore read the asset property **textually**
(the way `layer set` already edits `M.properties`), never by executing the class file. And
`link --class video_png|sprite|sync` cannot be trusted until #24–#26 are fixed.

The reference book carries hand fixes for five of the six — #24–#26 and #28–#29 (recorded in
`BUILD.md` §5); #27 is deliberately left as generated, because the book records what the generator
produces today. The fixture is valid Lua and renders while the upstream fixes are pending.

## 6. What remains

### 6.1 CLI — `kwik asset` (the main body of work) — **done**

*(Every numbered step below shipped on `main` with Phase 2 — ROADMAP 2.1–2.5; this list is kept as
the build-order record. The one exception is `--copy`, which is listed in the surface below but
has no code yet, SPEC §23.3 / Q34.)*

New `lua/commands/asset.lua`; register in `lua/cli.lua` (`asset = "commands.asset"`, aliases
`ls`/`use`/`doctor` as appropriate); add to `help.lua`. Surface from SPEC §23.2:

```
kwik asset [list] [<book>] [<folder>] [--page <p>] [--linked] [--orphans] [--json]
kwik asset show  [<book>] [<folder>] [--json]
kwik asset check [<book>] [--json]                  read-only; exit 3 on any finding
kwik asset link  <asset> [<layer>] --class <c> --book <b> [--pages …] [--page <p>]
                        [--type short|long|sync] [key=value …] [--copy] [--no-attach]
                        [--force] [--dry-run] [--json]
kwik asset unlink <asset> [<layer>] --class <c> [--pages …] [--page <p>] [--book <b>]
                        [--force] [--dry-run] [--json]
kwik asset sync  [<book>] [--prune] [--dry-run] [--json]
```

Build order that keeps each step testable against the reference book:

1. **`show`** — read+parse `model.lua`. Needs a Lua-literal reader; `lib/classes.lua`'s
   empty-environment `loadfile` trick is the pattern. `--json` shape is asserted by the fixture.
2. **`list`** — the folder scan (§4.1 rules: skip dotfiles/`*.lua`/`*.json`/`@2x`/`@4x`,
   **except** `particles/`; a `videos/<dir>/` with no file is a folder asset). No cache.
3. **`check`** — the read-only report (`broken`, `dangling`, `unlinked`, `stale`, `duplicate`,
   `bad-entry`); exit 3 on any. **First green run is the reference book.**
4. **`link` / `unlink`** — **done**: the class-file write (generate via `lib/classes.lua`, else edit textually like `layer set`), the scene attach (`lib.scene.set_classes`), and the `model.lua` merge. The writer is section-granular: it re-renders only the edited section and splices it back, preserving every other section byte-for-byte. The page-level `--class audio` form is done too (component + `scene.insert_audio` + `{ page = … }` link).
5. **`sync`** — **done**: extracts the per-class property from the scenes + class files and reconciles
   (`missing`/`broken`/`stale`, `--prune`), and (re)fills `images`/`fonts`/`thumbnails` as plain
   file lists. The same section-granular writer 2.3 introduced is reused.
6. **`--asset` on `layer add`/`layer set`** — **done**: `lib.asset.class_tables` /
   `resolve` are the one binding, so `layer … --asset` and `asset link` cannot drift.
7. **`test/internal/asset/`** — **done** (ROADMAP 2.5): `show`/`list`/`check` (18), `link` (10),
   `sync` (7) and `layer_asset` (9) specs, plus the Go golden `show --json` and the writer unit
   tests. Model it on `test/internal/layer/crud_support.lua`.

No new host primitive is needed: everything is `kwik.fs`, `kwik.json_decode` and the existing
textual editors (`lib.scene`, `layer set`'s `set_key`).

### 6.2 Editor (`kwik5-plugin/kwik/editor/asset/`)

Specified, not implemented — `kwik5-plugin/kwik/editor/asset/SPEC.md`. The parts that unblock the
CLI:

- **§5.2 merge, do not regenerate** — today `renderAssets` re-renders `model.lua` whole from a
  template that carries **only `videos`** (SPEC §23.1.2); everything else is dropped on the next
  save.
- **§5.7 write-disable** — `env.props.assetModelWrite = false` (the reference book's `main.lua`
  already sets it) so the editor stops writing the file the CLI owns.
- **§4.2 / §4.3** — no overwrite of an unparseable `model.lua`; drop the App Support cache.
- **§6.4 / §7.1 / §7.2** — unlink-only trash, `check`, `sync`.

### 6.3 Upstream fixes — **done**

`link --class` depends on the templates emitting valid Lua and on `layerMod` taking the class from
the scene. **#24–#26 are FIXED** (single-line template changes) and **#29 is FIXED** (`layerMod`
now reads the layer name, which the file name alone could not give); see `ISSUES.md` #24–#29. No
upstream fix remains blocking `kwik asset`.

## 7. Acceptance

1. `kwik asset check --project test/reference-books` → exit 0, no findings.
2. `kwik asset show --project test/reference-books --json` → the 12 entries / nine sections of
   `PLAN.md` §6, links included.
3. `kwik asset list` on the same book lists the same files, marks `videos/my_png_seq` a folder
   asset, and `--orphans` finds `alphabet.txt`, `www/pages/app/{style.css,1.jpg}` and
   `particles/air_stars.png` (`sprites/uma.lua` is skipped by the `*.lua` rule, and is linked as
   the sprite's `sheetInfo`).
4. On a temp copy: delete `components/video/layers/rect_0_video.lua`, `kwik asset link
   kwikplanet.mp4 rect_0 --class video --book asset --pages video` → the class file and the link
   come back; `check` is green again.
5. `kwik asset sync` on a book with one entry removed → reports exactly that one `missing` and
   restores it (byte-identical to the fixture); on a book with a class property deleted → reports
   that entry `stale`, and `--prune` drops it. **done**
6. `kwik layer add rect_0 --class video --asset kwikplanet.mp4` produces the same class file +
   link in one pass, and then makes `asset link` a no-op. **done**
7. `test/internal/asset/` passes under `./kwik test` (53 specs); `test/reference-books` e2e still
   `9 passed`. **done**
8. Page-level audio: `kwik asset link Thunder.wav --class audio --type short --page <p>` writes
   the component, the scene's `components.audios.short`, and the `{ page = … }` model link; a
   re-link is byte-identical, and `unlink … --class audio --page <p>` clears the component and
   drops the link, `check` green either way. **done**

## 8. Gotchas

- **The reference book is CLI-owned.** Do not let an editor session write its `model.lua`; that is
  what `assetModelWrite = false` is for. Any test that runs the editor against it must set the
  flag (or copy the book first).
- **`test/e2e` is not in the default `kwik test` scan** — it launches the Simulator. And the
  reference book needs `lua_modules` symlinked in only for that run (§4).
- **Read class files textually.** #24–#26: a generated class may not parse.
- **Do not "fix" the reference book's workarounds.** `bg.lua`'s `setProps` and the pinned
  `M.layerMod` are deliberate (#28/#29); when the plugin fixes land they should become what the
  generator produces, and then be removed.
- **`model.lua` is a data file, not a module.** The editor `require`s it (and caches it); the CLI
  should load it fresh. If the editor spec §4.1 is implemented, both do.
- **CLI side committed, plugin side not.** `SPEC.md` §23, the README section, `ISSUES.md`
  #24–#29, the `.gitignore` exception and `test/reference-books/` (104 tracked files; the extra
  on-disk `.kwik/logs/simulator.log` is ignored) are all committed on
  `feat/class-generation-and-e2e`. The plugin repo (`~/GitHub/kwik5-plugin`) still has an
  untracked `kwik/editor/asset/SPEC.md` plus two pre-existing modified files
  (`kwik/controller/Application.lua`, `kwik/server/SPEC_server.md`) that are **not** this work.
  Treat `but status` / `git log` as the source of truth if this table drifts.

## 9. Files

| Repo | File | State |
| `kwik5-CLI` | `SPEC.md` §23 (+ §19.9, §20.1 cross-refs) | written, **committed** (`uxx`) |
| `kwik5-CLI` | `README.md` asset section, command table, flags | written, **committed** |
| `kwik5-CLI` | `ISSUES.md` #24–#29 | written, **committed** |
| `kwik5-CLI` | `.gitignore` (`test/reference-books`) | written, **committed** |
| `kwik5-CLI` | `test/reference-books/` (104 tracked files, 1.6 MB) | built, **committed** (`0e2e4f3`) |
| `kwik5-CLI` | `lua/commands/asset.lua`, `lua/cli.lua`, `lua/commands/help.lua` | **to create** |
| `kwik5-CLI` | `lua/lib/asset.lua` (model reader/writer, key rules) | **to create** |
| `kwik5-CLI` | `lua/commands/layer.lua` (`--asset`) | **to edit** |
| `kwik5-CLI` | `test/internal/asset/`, `test/go/asset_test.go` | **to create** |
| `kwik5-plugin` | `kwik/editor/asset/SPEC.md` | written, untracked |
| `kwik5-plugin` | `kwik/editor/asset/{index,assetHelper}.lua`, `editor/controller/index.lua` | **to edit** (§6.2) |
| `kwik5-plugin` | `resources/template/components/pageX/replacement/{layer_video_png,defaults/sprite,defaults/sync}.lua` | **to fix** (#24–#26) |
| `kwik5-plugin` | `kwik/controller/Application.lua:60-84` | **to fix** (#29) |
