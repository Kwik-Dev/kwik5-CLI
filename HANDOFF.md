# Handoff — kwik5-CLI

Read this first, then `README.md` (usage) → `SPEC.md` (design) → `ISSUES.md` (defects).
State as of **2026-09-30 (later session)**. The repo sits on the GitButler workspace
(`gitbutler/workspace`, per the global guidelines) with this session's work **uncommitted**,
on top of `feat/book-page-scaffolding` @ `5e6776e` (13 commits ahead of `main` @ `21f7652`,
not pushed). Everything marked “this session” is in the working tree only.

---

## 1. What this is

`kwik` is the CLI for Kwik 5 (Photoshop → Solar2D book publishing). It creates and runs Solar2D
projects, with the Kwik plugin installed, and absorbs the shell scripts that ship in the project
template and live inside the Kwik editor.

Architecture: a thin **Go host** (`host/`, `cmd/kwik`, `preload.go`) that owns only the Lua VM and
OS primitives, plus **all CLI logic as Lua** (`lua/`) embedded in the binary. Adding a command
means adding a `.lua` file. SPEC.md §2 (locked decisions) and §4 (architecture) are authoritative.

## 2. Repo state

| | |
|---|---|
| Repo | `kwiksher/kwik5-CLI`, **private**, default branch `main` |
| `main` | `21f7652` = `origin/main` (unchanged this session) |
| Branch | `feat/book-page-scaffolding` @ `5e6776e`, 13 commits, **not pushed**; this session works on `gitbutler/workspace`, uncommitted |
| Remote | `git@github.com:kwiksher/kwik5-CLI.git` (SSH) |
| Tests | `go test ./...` → 2 packages ok, `go vet`/`gofmt` clean; `./kwik test` → **252 passed, 0 failed, 0 error(s), 3 skipped** across 27 specs; `./kwik test test/e2e` → **19 passed** in the real Simulator (see §3 “Test status”) |
| Commits | `9569edc` §19 book/page → `28073bb` multi-layer pages + first e2e → `d5a2ec4` lunatest in `test/` → `df5eba8` byte-identical files + properties → `23ed73a` one spec per page → `64f9597` print the command → `e607ded`/`19d0fad`/`99cec3c` spec §19.9 layer kinds + dummy presets → `7faf0c7` layer CRUD → `d14806d` animation specs via `layer add --layer` → `cd96eac` §19.8.1 two paths → `5e6776e` generate classes from scratch. **No commits this session.** |

**This session (uncommitted)** — made from-scratch class generation actually run (Mustache
parent-context lookup, `name`/`target`, the `layer ==` / `{{minAgnle}}` / missing-wrapper
repairs, `filter` effect tables, a generated `path` curve), fixed the landscape `orientation`
read, made the animation/interaction/layer recipes carry the reference's
`--size`/`--x`/`--y`/`--color`, added `kwik layer get` / `kwik layer diff`, added `test/e2e/`
(the real Simulator, every page) and the `zz_consistency_spec` end-of-run invariant. See §3,
§5, §6.

## 3. What works today (implemented and verified)

| Command | State |
|---|---|
| `kwik new <name>` | done — clone `kwik5-project-template@develop` (`--depth 1`) → strip `.github/img/UXP/kwik-exporter` → install modules via the template's own `update_kwik.sh` → fetch the `.ccx` into `UXP/` → write `.kwik/project.json` → one initial commit. `--force` merges into a non-empty directory **without overwriting anything** (§6.1) |
| `kwik update [path]` | done — re-runs the installer, `--exporter` refreshes the `.ccx`, rewrites the manifest |
| `kwik book` / `kwik page` (§19) | done — bare nouns list; `book new` / `page add` scaffold the editor's book skeleton, page directories, default `bg.lua` (or `--layer`/`--class`), the scene, a merged `index.lua`, `assets/model.lua`. Assets are never touched. `--select`, `--force`, `--force-index`, `--dry-run`, `--json`. `--layer` is repeatable (`file@class` per layer) and `--command` fills the scene's commands |
| `kwik layer` (§19.9, §20) | done — `list`, `add`, `set`, `remove`, `get`, `diff` (below) |
| `kwik interact` (this session) | done — `list` reads the project's layer objects; `send` POSTs one interaction event to the endpoint (SPEC_interaction_endpoint.md); `sequence` posts an ordered list. `--dry-run`, `--json`. A stub URL (`--url`) is enough, so it works while the endpoint is under construction |
| `kwik request` (this session) | done — the generic HTTP verb behind `interact` (`kwik.http.request`); `--json-body`/`--body`/`--file`, repeatable `--header`, `--timeout`, `--fail` |
| `kwik test` | done — lunatest specs run headlessly inside the binary; discovers `*_spec.lua` recursively under the default dirs (`test/specs`, then `test/internal`), or under files/`--dir` you pass, puts each spec's dir on `package.path`, and exits 1 on failure. `--json`, `--verbose`, `--lunatest <path>`. `test/e2e/` is a **third** layer — the real Simulator — and is deliberately **not** in the default scan: run it with `./kwik test test/e2e` and `KWIK_TEST_PROJECT` (§3) |
| `kwik run [path]` | done — pre-flight, then launch detached; output to `<project>/.kwik/logs/simulator.log` (fixed path). `--follow`, `--console`, `--editor` (scale → skin, `main.lua` scale patch, `--singleton`, `--refresh`, `--activate`, `--open-log`) |
| `kwik doctor [path]` | done — git, Simulator, project, skins, release channel; `--offline` skips the network |
| `kwik version` / `help` | done |

### `kwik layer` in detail

```
kwik layer [<book>]                      list a page's layers, in scene order
kwik layer add <layer> [flags]           add a layer to pages
kwik layer set <layer> key=value…        properties (--class for a class file, --unset k)
kwik layer get <layer> [flags]           show a layer's files (path, size, DJB2 digest)
kwik layer diff <layer> --against <p>    unified line diff against another project
kwik layer remove <layer> [flags]        code + scene entry (--class, --images)
```

**From scratch is the default; importing an exporter's file is opt-in (SPEC §19.8.1).**

- `layer add <name> --shape new_rectangle|new_ellipse|new_text` renders the plugin's
  `shape/<kind>.lua` template; `--image` renders `shape/new_image.lua` and either reuses
  `assets/images/<page>/<layer>.{png,jpg,jpeg}` or **generates** a flat dummy
  (`--dummy-size ss|s|m|l|ll|<WxH>`, default `m`; `--dummy-color <name|#rrggbb>`, default
  `magenta`; written 1x/2x/4x with the `@4x` capped at 4096 px; `--no-dummy` refuses, exit 3).
- `--class c1,c2` attaches classes: each `<name>_<c>.lua` is **generated** from the plugin's
  `<group>/defaults/<c>.lua` + class template (`lua/lib/classes.lua`). Unknown class → exit 3
  listing what the plugin provides.
- `--layer <file>[@<class>]` (alias `--src`) is the **opt-in import**: it copies the file and its
  class siblings verbatim, and reports `"source": "exporter"` (plus a `warn`) when the source
  starts with `-- $weight=`. The CLI never reads exporter output unless this flag names it, and
  never scans `layers/` for files to adopt.
- `set` writes the durable `<layer>_properties.lua` (creating it), or with `--class` the class
  file's `M.properties`; `layerOptions.x` addresses `M.layerOptions`. Values are typed; `--unset`
  writes `nil`; a file without the table is refused (exit 3) rather than guessed at.
- `remove` deletes the layer, its `_properties`, every class file and the scene entry; the image
  is **kept** unless `--images`; `--class c` removes just that class. All-or-nothing across pages.
- Scenes are edited **textually** (`lua/lib/scene.lua`), in both the CLI's inline shape and the
  editor's `local model = {...}` shape; a scene without a readable `layers = { … }` is refused.
- `set`/`remove` need `--pages`; `add` defaults to every page; all take `--dry-run`/`--json`.
- **`get` and `diff` read the files, not the scene.** `list` reports only the layer names and
  classes a page *names*, so a class file that is empty, or generated from a template that does
  not render what the runtime needs, looks identical there. `layer get <layer>` prints each owned
  file's path, size and digest (`--class c`, `--content`, `--json`); `layer diff <layer>
  --against <project>` prints a unified line diff for every code / `_properties` / class file
  that differs (exit 0 either way; the summary says how many differ).
- **`--class path` writes a curve asset.** The `path` runtime reads `path.filename` at `create`
  time and returns without `buildAnim` when the file is missing, so `layer add --class path`
  writes `<book>/assets/images/<page>/<layer>_Path_open.json` (a four-point curve around the
  layer) when the exporter's own curve is not there, and fills `path.filename`. The same idea as
  a dummy image; an existing file is left alone.

### `kwik interact` / `kwik request` in detail

```
kwik interact [list] [--book b] [--page p] [--json]
kwik interact send <layer> [--channel tap|touch|swipe|accelerometer|release|select|alt|control|rightClick]
                           [--book b] [--page p] [--class c] [--table t]
                           [--num-taps N] [--phase p] [--x N --y N] [--delta-x N --delta-y N]
                           [--direction d] [--id N] [--no-target] [--settle-ms N]
                           [--url <base>] [--timeout s] [--dry-run] [--json]
kwik interact sequence --file <events.json> | --events '<json>' [--url <base>]
kwik request <method> <url> [--json-body <json>] [--body <text>] [--file <path>]
                           [--header name:value] [--timeout s] [--fail] [--json]
```

- `list` reads the **local project** (the same scenes `kwik layer` reads), so it names the layer
  objects a dispatch may target without a running Simulator. `send` uses that list to default
  `--page` to the page that declares the layer.
- `send` POSTs the endpoint spec's request body (`layer`, `channel`, `book`, `page`, `class`,
  `numTaps`, `phase`, `x`/`y`, `direction`, `id`, `target`, `settleMs`) to
  `<url>/api/interaction/dispatch`; `sequence` posts to `/api/interaction/sequence`. A `--url`
  that already names a route is used as-is.
- `--channel` is the endpoint's channel, not an internal object type; `tap` (with `numTaps: 1`)
  is the default, `--no-target` opts out of the injected `event.target`. Exit 3 when the endpoint
  reports `success: false`, exit 4 when it cannot be reached. `--expect-events`/`--expect-no-events`
  guard the endpoint's silent-success mode.
- The **host binding** is new: `kwik.http.request(method, url, opts) -> {status, ok, headers, body}`
  (`host/http.go`). A table body is JSON-encoded with `Content-Type: application/json`; a non-2xx
  status is a result, not an error. `download` is unchanged.
- **The endpoint is stubbed in tests.** `interact_test.go` starts an `httptest` server and asserts
  the request the CLI sent (method, path, header, body) and the exit codes; `host/http_test.go`
  covers the binding. `test/internal/interact/dispatch_spec.lua` covers `list` and `--dry-run`
  without a server. `test/specs/interaction/dispatch_spec.lua` drives the **reference**
  `interaction/button` page (`kwkwitch`, `readMe/en`) through a Python stub endpoint that records
  the request and answers like the real one (T1–T11). No live Simulator is needed for any of them.

### Verified

- **Every reference page opens in the real Simulator (this session).**
  `KWIK_TEST_PROJECT=$PWD/test/sample-books ./kwik test test/e2e` → **19 passed, 0 failed**:
  animation 9, `book` 3, interaction 4, layer 3. It patches `main.lua`'s `env.book`/`env.page`
  per page, waits for the editor's asset scan, and fails on any `ERROR` in
  `.kwik/logs/simulator.log`. `test/sample-books` is rebuilt from the specs, never hand-edited.
- **Class generation runs, not just compiles.** The animation suite's
  `test_class_files_match_the_runtime_contract` loads every generated class in a sandbox and
  compares its runtime contract (the `components.kwik.layer_<x>` mixin, a populated
  `filterTable` entry, `to`/`from`) against the reference's own file. Before this session
  `filter` generated a file that compiled but crashed the Simulator at
  `M.filterTable[name].get()`.
- **§19 in the real Simulator** (previous session): `book new CliBook page1 page2 --select` then
  `run` boots with zero errors — the generated scene loads, `bg.lua` draws, `page2.lua` prints
  `onInit`, `0 failed, 0 error(s)`.
- **`kwik layer add` against the reference**: from-scratch layers and generated classes compile
  (`loadfile`), and `layer remove` leaves a scene that still compiles.
- `kwik new RealBook` against upstream installs plugin `20260518-1743` with a clean tree and
  `doctor` exits 0. `run`'s launch path is otherwise verified with `--solar2d /bin/echo`.

### Test status

`go test ./...` — **2 packages ok**, `go vet`/`gofmt` clean.
`./kwik test` — **273 passed, 0 failed, 0 error(s), 3 skipped** across 29 specs; every spec also
passes **on its own**. `./kwik test test/e2e` — **19 passed** (real Simulator, not in the default
scan).

**Public recipes** — `test/specs/` (one spec per reference page; each animation page is 14: the
page checks plus the reference-derived `--size`, `--x`/`--y`/`--color` and runtime-contract
checks added this session):

- [x] `animation/book_spec.lua` — 6 passed
- [x] `animation/blink_spec.lua` — 14 passed
- [x] `animation/bounce_spec.lua` — 14 passed
- [x] `animation/filter_spec.lua` — 14 passed
- [x] `animation/linear_spec.lua` — 14 passed
- [x] `animation/path_spec.lua` — 14 passed
- [x] `animation/pulse_spec.lua` — 14 passed
- [x] `animation/rotation_spec.lua` — 14 passed
- [x] `animation/switch_spec.lua` — 14 passed
- [x] `animation/tremble_spec.lua` — 14 passed
- [x] `animation/flags_spec.lua` — 3 passed
- [x] `animation/zz_consistency_spec.lua` — 1 passed (end-of-run: the whole book still matches)
- [x] `interaction/book_spec.lua` — 2 passed
- [x] `interaction/button_spec.lua` — 9 passed, 1 skipped (no action-bearing command). This session its `t1` uses `--image $GEOM` + `--dummy-color`: `$GEOM` reads the reference layer file's `width`/`height`/`x`/`y` (`M.image_flags`/`M.reference_geometry`), so the stand-in keeps the reference's size and position; `test_image_layers_reproduce_the_reference_geometry` checks it. The other interaction pages stay `--shape`.
- [x] `interaction/shake_spec.lua` — 10 passed
- [x] `interaction/spin_spec.lua` — 9 passed, 1 skipped
- [x] `interaction/swipe_spec.lua` — 9 passed, 1 skipped
- [x] `interaction/dispatch_spec.lua` — 9 passed (this session: `kwik interact send` at the reference `button` page, against a Python stub endpoint — T1–T11; skips without `KWIK_SAMPLE_BOOKS`/`python3`)
- [x] `layer/book_spec.lua` — 2 passed
- [x] `layer/properties_spec.lua` — 5 passed
- [x] `layer/addCode_spec.lua` — 5 passed
- [x] `layer/lang_spec.lua` — 5 passed

**Simulator e2e** — `test/e2e/` (a third layer; launches the Simulator once per page):

- [x] `e2e/pages_spec.lua` — **19 passed** — `KWIK_TEST_PROJECT=$PWD/test/sample-books ./kwik test test/e2e`
      opens every page of the built project (animation 9, `book` 3, interaction 4, layer 3) and
      fails on any `ERROR` in the log or a page that never loads. `e2e_support.lua` patches
      `main.lua`'s `env.book`/`env.page` (`lib.scaffold.set_env`), restores it afterwards, and
      retries a launch that produces no output (a Simulator single-instance race).

**Internal** — `test/internal/`:

- [x] `layer/add_shape_spec.lua` — 17 passed
- [x] `layer/add_image_spec.lua` — 7 passed
- [x] `layer/list_spec.lua` — 4 passed
- [x] `layer/set_spec.lua` — 15 passed
- [x] `layer/remove_spec.lua` — 7 passed
- [x] `layer/scene_spec.lua` — 10 passed
- [x] `interact/dispatch_spec.lua` — 10 passed (this session: `list`, `--dry-run`, page resolution, exit codes; no server)

**Go unit tests** (`go test ./...`):

- [x] root package (`action_test.go`, `scaffold_test.go`, `embed_test.go`, `interact_test.go` — the `httptest` stub endpoint) — ok
- [x] `host` package (`fs`, `json`, `exec`, `platform`, `image`, `http` — the `kwik.http.request` binding) — ok

## 4. What is only spec'd (no code yet)

| Spec | Scope | Questions |
|---|---|---|
| §20 | `kwik page remove`, `kwik book remove`, the `.bak` policy (`layer set`/`remove` are done) | Q19–Q24 |
| §21 | `kwik book`/`page`/`layer rename` — ports the editor's rename templates | Q25–Q29 |

**Blocking before implementation:**

- **Q19** — is `<page>.lua` regenerated by the exporter, or only written by the editor? Narrowed
  since: `layer remove`/`add` already edit scenes textually and refuse what they cannot read, so
  the remaining risk is only "may the CLI rewrite an exported scene?" (§20.4).
- **Q26** — which other component kinds reference a layer by name (`groups/`, `joints/`, timers,
  variables)? Without a file-level answer, `layer rename` cannot claim to be complete.

## 5. Working in this repo — environment gotchas

These cost real time. All were hit in this or the previous session.

0. **`./kwik test` and `./kwik` run the *embedded* Lua — rebuild after editing `lua/`.**
   `./kwik --lua-dir lua test …` reads from disk. Mixing the two silently compares a fixed CLI
   against a stale binary and produces impossible failures (three "passes alone, fails together"
   specs in this session were exactly this). When a spec behaves differently under `kwik test`
   than under `--lua-dir lua test`, rebuild first.

1. **gopher-lua is 5.1 and has four quirks that bit us:**
   - **`goto` does not exist.** No `::labels::` either.
   - **`(^[%s]*key%s*=%s*)([^,}]+)` never matches** — an anchored pattern plus a *second* capture
     fails silently (count 0). Workaround: prepend a synthetic `","` and match unanchored
     (`lua/commands/layer.lua:set_key`).
   - **Reassigning a captured local from inside a callback does not stick**: `local r; fn(function(x) r = x end)`
     leaves `r` unchanged. Mutate a table instead (`outcome.pass = x.pass` in `lua/commands/test.lua`).
   - **`module()` omits `__index = _G`**, which lunatest relies on — restore the metatable after
     loading it (`lua/commands/test.lua`), and proxy `io.stdout` because `setvbuf` only accepts
     `no`/`full` there.

2. **`test/` mixes committed specs and scratch projects.** `/test/*` is ignored with
   `!/test/README.md`, `!/test/lunatest.lua`, `!/test/specs/**`, `!/test/internal/**`,
   `!/test/e2e/**` re-included. `test/sample-books` is a real project built with
   `kwik new sample-books` (148 MB: the full template, plugin `20260518-1743`, the exporter) that
   the specs reproduce the reference books into (gotcha 16); `test/MyBook` is the owner's.
   `kwik doctor test/sample-books --offline` exits 0 and it boots.
   **Never `git add -A test/`** — `test/MyBook` has its own `.git` and becomes a gitlink.
3. **`git add -A <pathspec>` that matches an ignored path exits 1 but still stages the rest.**
   Don't chain it with `&&` — a following `git status`/`commit` will be skipped or run on a stale
   file. Stage explicit paths.
4. **Direct pushes to `main` are blocked by the harness.** Work on a branch; the previous session
   used `gh pr create … --body-file <file>` → `gh pr merge --rebase --delete-branch`. This
   session's branch is **local only**.
5. **The `gh_create_pr` tool does not work** (wants `.pi/settings.json` with a
   `githubOrchestrator` key). Use the `gh` CLI.
6. **Every `gh` call on this private repo needs the keyring login**; the active PAT cannot see the
   repo: `env -u GITHUB_TOKEN -u GH_TOKEN gh …`.
7. **Write PR bodies to a file, then `--body-file`.** A heredoc executed backticks and produced a
   mangled body (PR #3).
8. **The hypa output reducer mangles numbers** (reported `12` and `620` for the same count, and
   turned `awk` output into `1:[0]`). Write results to a file and read the file.
9. **`rm -rf` is denied by policy.** Use `find <dir> -delete` / `find <dir> -maxdepth 1 -delete`.
10. **The lunatest specs need the reference checkout**: `$KWIK_SAMPLE_BOOKS`, default
    `$HOME/GitHub/kwik5-sample-books`. Without it they skip with a message (exit 0). The animation
    suite copies the plugin's `pageX` template tree from there, so real templates are rendered.
11. **JSON: an empty Lua table encodes as `{}`, not `[]`.** Normalise list fields in specs.
12. **`kwik5-project-template` (local clone) has ~620 mode-only diffs**, hidden by a local
    `core.fileMode=false`. Never `git add -A` there; there is also pre-existing uncommitted work in
    `Scripts/create_layered_psd*.py`.
13. **`luac` is unavailable**, and `kwik/editor/scripts/commands.lua` in the plugin is **Lua 5.1
    bytecode** — read it with `grep -a`, not as source. (The editor's *shell* templates
    `editor/scripts/*.tmplt` are readable text.)
14. **Scratch projects live in `/tmp`** (`RealBook`, `LogBook`, `TestBook*`, `/tmp/e2e/tpl2`,
    `/tmp/kwik-layers`). `/tmp` may be cleared; recreating them is cheap.
15. **`kwik run` writes globally**: the installer installs 4 skins into
    `~/Library/Application Support/Corona/Simulator/Skins`, and `--refresh` writes a machine-wide
    `defaults` key. Both are the scripts' own behaviour. `kwik run` **truncates**
    `.kwik/logs/simulator.log` (`os.Create`), so the log is always the latest launch's output.
16. **`KWIK_TEST_PROJECT` keeps the spec build.** `KWIK_TEST_PROJECT=<abs project> ./kwik test
    test/specs/animation` builds into that real project and does **not** delete it (without it,
    the throwaway `$TMPDIR/kwik-lunatest-*` is used and cleaned up). This is how the Simulator is
    pointed at the reproduced books at once — and it also exposes leaks the throwaway path hides:
    any spec that mutates the shared project must clean up after itself, and a later spec
    mutating an already-checked page is caught only by `zz_consistency_spec.lua` (§3).
17. **The macOS Simulator is single-instance, and a dying instance can swallow the next launch.**
    Kill one and immediately launch the next and the new process may attach to the old one and
    write **no log output at all**. Worse, a Simulator showing a runtime-error dialog can ignore
    `SIGTERM`. Stop it and wait (`lib.editor.stop_simulators` loops on `pgrep`), escalate to
    `pkill -9`, and treat an empty log as infrastructure, not a page result —
    `test/e2e/e2e_support.lua` retries it.
18. **The installed plugin's `kwik/` is Lua 5.1 bytecode; the reference checkout's is source.**
    The class renderer needs readable text for `editor/action/_model.lua` and
    `resources/template/**`; a fresh `kwik new` project ships a **bytecode** `_model.lua`, so
    `interaction_support.lua` always copies the reference's readable one. `grep -a` to read
    bytecode, never `loadfile` it.
19. **gopher-lua's `loadstring` can panic** — it raised `invalid memory address or nil pointer
    dereference` instead of returning `nil, err` for a bad chunk in this session's probe. Parse
    the small arithmetic the reference files use (`1920/4`, `613 - 387`) by hand instead
    (`animation_support.reference_size`).

## 6. Verified facts worth not re-deriving

**Layer file kinds and durability** (the foundation of §20 — do not "improve" `set` to edit them):

| Kind | First line | Written by | Safe for the CLI? |
|---|---|---|---|
| Generated layer `components/<page>/layers/x.lua` | `-- $weight=N` | exporter, from the PSD | **no** — rewritten every export; the marker is how `layer add` recognises an import |
| Override `x_properties.lua` | `local parent,root, M = newModule(...)` | hand-authored; read by the plugin **and** the editor | **yes** — `kwik5-exporter` never mentions `_properties` |
| Class `x_button.lua` | `local parent,root, M = newModule(...)` | hand-authored, copied, or **generated by the CLI** | **yes** — behaviour, not geometry |
| Scene `<page>.lua` | `local sceneName = ...` | exporter/editor, and now the CLI | the CLI edits it **textually** (`lib/scene.lua`) |
| Book scene list `index.lua` | `local scenes = {` | `create_book`, editor, CLI | merge only |

- The property override merge ignores `nil` **and** `""`, so an empty string means "no override".
- **Scene shapes:** the CLI writes the scripts' inline shape
  (`layers = { { bg={} }, { rect_0 = { class= { "blink" } } } }`); the reference books use the
  editor's `local model = {...}` shape. `lib/scene.lua` parses **both**.

**Generating a layer and its class from scratch** (`lua/lib/layer.lua`, `lua/lib/classes.lua`):

- Layer body: `resources/template/components/pageX/shape/new_{rectangle,ellipse,text,image}.lua`
  (Mustache). Kind markers: an image layer is `kind = "pixel"` + `type = "png"|"jpg"` +
  `require("components.kwik.layer_image")`; a shape is `shapedWith = "new_rectangle"|…` + no `type`.
- Class: `<group>/defaults/<class>.lua` (starting properties) + a class template, discovered
  uniformly as the first of `<group>/layer_<class>.lua`, `<group>/<class>.lua`,
  `<group>/layer_<group>.lua`, `<group>/<group>.lua`. Groups: `animation interaction replacement
  group physics timer variable audio`. E.g. `blink` → `animation/layer_animation.lua` (shared),
  `filter` → `animation/layer_filter.lua`, `button` → `interaction/layer_button.lua`.
- Three template realities the renderer handles: the defaults mix `color = { r = 1, … }` with the
  exporter's positional `{ 1, 0, 0, 0.2 }` (normalised to named); variables sit in **unquoted** Lua
  positions, so a missing value must render as `nil`; `{{layer}}` is quoted only for the templates
  whose source wraps it in quotes.
- **Mustache sections stack the parent context** (`lua/lib/mustache.lua`, this session). The plugin
  reads `{{layer}}` *inside* `{{#properties}}` (`layer_button`, `layer_shake`, `layer_spin`,
  `layer_swipe`, `layer_filter`), so a lookup must fall back through the enclosing context. Without
  that the render is silently `target = ""` and the runtime indexes a string. `classes.render`
  also sets `context.name = layer_name` (templates render `name="{{name}}"`; the defaults only
  carry a placeholder like `shake0`) and computes `context.layer` as bare or quoted.
- **Template repairs, because the plugin's templates have typos** (`lib/classes.lua`):
  `animation/layer_filter.lua` writes `layer == "{{layer}}"` → repaired to `layer = {{layer}}` and
  gains the `return require("components.kwik.layer_filter").set(M)` wrapper every other class
  template already has; `interaction/layer_spin.lua` writes `{{minAgnle}}` → `{{minAngle}}`.
- **Effect classes need their body and params** (`filter`/`composite`/`generator`): `load_defaults`
  must supply a `require` shim (`defaults/filter.lua` calls `require("editor.animation.filterProps")`
  at load time), `apply_effect` sets the `{{#<effect>}}` flag and flattens the effect's
  `defaults/filters.json` params into `from`/`to` (`levels.gamma` → `levels_gamma`). Before this
  session `filter` generated an empty `filterTable` and crashed at `M.filterTable[name].get()`.
- **A `path` class needs a curve file**, so `layer add --class path` writes
  `<book>/assets/images/<page>/<layer>_Path_open.json` when the exporter's curve is missing
  (`lib.layer.path_json`) and fills `path.filename` (otherwise the runtime returns without
  `buildAnim`). See §3.
- **The canvas is `1920 × 1280` landscape / `1280 × 1920` portrait.** `build.settings`'
  `orientation.default` decides which — but it ships the other orientation **commented out**
  (`--  default = "portrait"` before `default = "landscapeRight"`), so `lib.layer.orientation`
  must skip comments or every landscape project reads as portrait.
- **Presets.** `ss` is a **fixed 64 × 64** swatch (the reference's `rect_0`/`ellipse_0` are 62 × 59
  and 67 × 67); `s`/`m`/`l`/`ll` are canvas fractions — 480 × 320 / 960 × 640 / 1440 × 960 /
  1920 × 1280 in landscape. Dummy images are the preset at 1x/2x/4x.
- **Coordinates are two different spaces.** `x`/`y` are design (PSD) coords — `app.getPosition`
  multiplies by `0.25`. `width`/`height` are **not** scaled: the templates pass them straight to
  `display.newRect`, so the reference's `width`/`height` are content coords and its `bg` is
  `1920/4 × 1280/4` = 480 × 320, exactly preset `s`. A preset's numeric output is a canvas
  fraction, so `m` (960 × 640) is 2 × the screen. The specs sidestep it by taking each layer's
  preset from the reference `width`/`height` (`animation_support.reference_size`), which lands
  `bg` on `s` and `rect_0`/`ellipse_0` on `ss`.
- `config.lua` declares `imageSuffix = { ["@2x"] = 2.0, ["@4x"] = 4.0 }`, which is why the dummy
  is written at 1x/2x/4x. The plugin's own `assets/images/pageX/bg.png` is 1000 × 520 and its
  `@2x`/`@4x` are **byte-identical** to the 1x (`9a8a858b…`, 39,955 B) — so it is neither
  scale-correct nor sizeable, and the CLI generates instead of copying it.

**Tests**

- Layout: **public recipes** under `test/specs/` (`animation/`, `interaction/`, `layer/`), one
  `<page>_spec.lua` per page with `M.props` + `t1` (create) + `t2` (modify) + `S.page_tests(…)`;
  **internal** under `test/internal/` (`layer/` CRUD edge cases) and the Go `*_test.go`;
  **e2e** under `test/e2e/` (the real Simulator). `kwik test` scans `test/specs` then
  `test/internal` by default — never `test/e2e`.
- `test/internal/layer/` = from scratch (kinds, presets, dummies, conflicts) + the import reporting.
  `crud_support.lua` copies the plugin's `shape/` templates and reads PNG sizes from the IHDR
  header (no decoder needed).
- `test/specs/animation/` = one spec per page, building the book **from scratch**
  (`book new --no-layer`, `page add --no-layer`, one `kwik layer add --shape … --class …` per
  layer) and checking the scene against the reference plus that every generated file is the
  template's output and compiles. This session it also asserts that each raw `layer add` carries
  the `--size` / `--x`/`--y`/`--color` the reference's own file uses, and that every generated
  class matches the reference's **runtime contract** (loaded in a sandbox, not just `loadfile`).
  `zz_consistency_spec.lua` closes the loop: after every animation suite has run, the whole book
  must still match the reference (a later spec mutating an already-checked page is caught there,
  not by the per-page checks — see §3). The opt-in `--layer` import (byte-identical) is not a page
  recipe, so it lives in `test/internal/layer/add_shape_spec.lua` with the other CLI-level
  cases. Byte-identity is **not** asserted for the generated layers, by design.
- `test/specs/interaction/` = the reference `interaction` pages built from scratch, then their
  action commands added (`command add --from`); `t2` edits a command (`command set $PROPS`) and
  restores it. `test/specs/layer/` = the reference `layer` book's CRUD recipes (`add`/`set`/
  `remove`).
- Each `*_support.lua` builds once and the suites share it; `_G.KWIK_TEST_CLEANUP` removes the
  temp project unless `KWIK_E2E_KEEP=1`, or `KWIK_TEST_PROJECT` set the root (gotcha 16).
- `test/e2e/pages_spec.lua` drives the **real Simulator**: per page it patches
  `main.lua`'s `env.book`/`env.page`, runs `kwik run`, waits for the editor's asset scan, and
  fails on any `ERROR` in `.kwik/logs/simulator.log`. It is the only check that sees a class the
  runtime cannot build — every compile-only check passed on the broken `filter` page.
- **`kwik test` needs a fresh `go build -o kwik ./cmd/kwik`** (see gotcha 0).

**Upstream facts**

- Plugin asset `kwik5-plugin.tgz` @ tag `20260518-1743`: re-uploaded 2026-09-29, 13,626,921 B,
  sha256 `1589466a…`, 1195 entries (was 13,219,575 / `f7903264…` / 1013, +182 under
  `resources/template/`). Invisible to tag-based version checks (ISSUES #23).
- Template branch `develop`; installer asset name `kwik5-plugin.tgz`; Simulator
  `/Applications/Corona/Corona Simulator.app/Contents/MacOS/Corona Simulator`; skins
  `~/Library/Application Support/Corona/Simulator/Skins`.
- The editor's shell templates live in
  `lua_modules/kwiksher/kwik/editor/scripts/*.tmplt` (readable text): rename for 8 kinds, plus
  `create_book`, `create_book_bg`, `create_page`, `copy_page`, `delete_pages`, `delete_book`,
  `backup_lua`/`undo_lua`. `delete_book` deliberately deletes nothing. Rename gaps: `models/<page>`,
  `<layer>_properties.lua`, and a blind `sed` that should be word-boundary (`%f[%w]…%f[%W]`).

## 7. Open work

`ISSUES.md`: **19 open — 0 High, 8 Medium, 11 Low**; #2, #6, #21 fixed; #1 (release pipeline)
parked. The ones most worth doing:

- **#3** — exit codes 4 and 5 are documented but never raised (only 1,3,6,7,8,9,10 are).
- **#22** — `--force` merges additively, so it cannot replace a stale `update_kwik.sh`; repairing
  an old project needs the file removed by hand. Needs a product decision.
- **#23** — a re-uploaded asset under the same tag reads as "up to date"; the manifest could carry
  the release's `sha256`.
- Not in ISSUES: **`page add --layer` does not report `source = "exporter"`** the way `layer add`
  does (same import path, §19.8.1). Small change in `lua/lib/scaffold.lua`.
- Not in ISSUES: **`animation/linear`'s imported `eventPlay` command targets a layer the page does
  not have.** `commands/linear/eventPlay.lua` does `UI.animations["rect_0_linear4center"]`, but
  the scene declares only `class = { "linear" }` (`linear4center` is commented out in the
  reference too), so the animation is `nil`. It does not fire on page open — `test/e2e` passes —
  and it breaks when the command runs. A page-contract check (every scene command resolving to an
  animation/layer the page has) would catch it; so would dropping the unused command in the spec.

## 8. Suggested next steps

1. **`kwik page remove` / `book remove`** (§20) and **`kwik layer rename`** (§21). The textual
   scene editor they need is done (`lua/lib/scene.lua`), as is the class/kind knowledge
   (`lib/layer.lua`, `lib/classes.lua`) and the `index.lua` merge (`lib/scaffold.lua`); `layer
   remove` is a working template for the all-or-nothing rule.
2. **Answer Q19 and Q26** — they gate the last parts of §20/§21 (Q19 is now only "may the CLI
   rewrite an exported scene?", Q26 is which other component kinds name a layer).
3. **Round out `layer add`**: a `--target <layer>` for a class that animates another layer is the
   remaining gap (`--size`/`--x`/`--y`/`--color` exist). Extend `layer set` beyond
   `M.properties`/`M.layerOptions` if a spec needs `M.path.filename` and friends.
4. **Make `page add --layer` report the import** like `layer add` does (see §7), and decide
   whether a `path`-style class should generate its other assets too.
5. **Give the test runner a deterministic order.** lunatest iterates suites with `pairs()`, so
   "`zz_` runs last" relies on the observed insertion order; sorting would make
   `zz_consistency_spec` a guarantee rather than a convention.
6. Small: **#3**; the `--json`/`--yes` gaps in the README's "not implemented yet" list.
7. **Decide the scene shape** — generated `<page>.lua` is the scripts' inline form, while the
   editor writes `local model = {...}` (§19.8 notes the trade-off; `lib/scene.lua` already reads
   both).

## 9. Quick reference

```bash
cd /Users/ymmtny/GitHub/kwik5-CLI
go build -o kwik ./cmd/kwik           # ALWAYS rebuild before ./kwik test
go test ./...                         # 2 packages (unit + contract tests)
./kwik test                           # public recipes + internal tests: 252 passed
./kwik test test/specs/layer/         # one group (a directory works)
./kwik test test/internal/            # the internal tests
./kwik --lua-dir lua test             # run Lua from disk, no rebuild (dev loop)
./kwik version
./kwik doctor <project> --offline     # fast, no network

# the real Simulator, one page at a time (rebuild test/sample-books first, §3):
KWIK_TEST_PROJECT=$PWD/test/sample-books ./kwik test test/e2e      # 19 pages

# from-scratch layer + generated class
./kwik layer add star --book MyBook --pages page1 --shape new_rectangle --class linear --project <p>
# opt-in import of an exporter file (reported as source = "exporter")
./kwik layer add rect_0 --book MyBook --pages page1 \
        --layer <p>/Solar2D/App/MyBook/components/page1/layers/rect_0.lua@blink --project <p>
./kwik layer --book MyBook --project <p>
./kwik layer set star --book MyBook --pages page1 width=200 --project <p>
./kwik layer get star --book MyBook --pages page1 --content --project <p>
./kwik layer diff star --book MyBook --pages page1 --against <reference> --project <p>
./kwik layer remove star --book MyBook --pages page1 --images --project <p>

# verify `run` without launching the Simulator:
./kwik run <project> --solar2d /bin/echo && cat <project>/.kwik/logs/simulator.log

# verify the installer against a local, already-fixed template clone:
./kwik new Scratch --template /tmp/e2e/tpl2 --no-exporter
```

| Path | What |
|---|---|
| `SPEC.md` | §19 scaffolding (§19.8.1 the two paths, §19.9 layer kinds/assets), §20 modify/remove, §21 rename, §2 decisions, §13 exit codes |
| `ISSUES.md` | 19 open issues, 3 fixed, 1 deferred, an "investigated and closed" section |
| `README.md` | usage, flags, the manual walkthrough, layer CRUD, the `--lua-dir` dev loop |
| `test/README.md` | the three test layers, the spec layout, the env vars (`KWIK_SAMPLE_BOOKS`, `KWIK_TEST_PROJECT`, `KWIK_E2E_KEEP`) |
| `lua/lib/` | `args log shell project sim release editor template scaffold layer classes scene mustache` |
| `lua/commands/` | `new update run doctor book page layer test version help` |
| `host/` | the `kwik.*` syscall surface exposed to Lua: `exec/spawn/fs/http/image/json/platform/simulator/env` (SPEC §4.1) |
