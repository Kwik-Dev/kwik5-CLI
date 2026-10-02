# Editor controller — test specification

**Status**: Test spec, 2026-10-01. Companion to `docs/EDITOR.md` (the design) and ROADMAP Phase 6
task **A.5**. Design rationale is `EDITOR.md`; this document is the acceptance contract for the
editor controller.

**Goal**: make the controller testable to a standard `Solar2D/Test/helper.lua` never reached —
deterministic, offline, assertable, and complete over the command catalog and the `EDITOR.md` §4.2
invariants. This is also the harness that makes the **A.2 extraction** provably behaviour-preserving.

**Non-goals**: the panel's rendering; the plugin's write path (out of scope, `EDITOR.md` D3);
`GET /unittest` (fire-and-forget, `EDITOR.md` §10 Q6). A live Simulator never runs in the default
`kwik test` scan.

---

## 1. Test layers

The repo's existing split is reused; nothing new is invented.

| layer | location | needs | runs in |
|---|---|---|---|
| **L0 — controller unit** | `test/internal/editor/*_spec.lua` | a scratch project (one fixture for most) | `./kwik test` |
| **L1 — protocol / contract** | `test/go/editor_test.go` | a stub HTTP server | `go test ./...` |
| **L2 — CLI integration** | `test/internal/editor/cli_spec.lua` | a scratch project | `./kwik test` |
| **L3 — golden** | `test/go/testdata/editor/*.json` | `test/reference-books` | `go test ./...` |
| **L4 — extraction regression** | goldens from L3 + `test/go` | `test/reference-books` | `go test ./...` |
| **L5 — live e2e** | `test/e2e/editor_spec.lua` | the real Simulator | opt-in |

L0–L4 are network-free and Simulator-free. L5 stays out of the default scan, exactly like
`test/e2e/pages_spec.lua`.

L0 calls `editor_controller.dispatch` directly, which is the point: no argv, no `print`, no timers —
the properties `helper.lua` lacked (`EDITOR.md` Appendix B). L2 drives the same operations through
`cli.main` to prove the CLI wrapper (flags, `--json`, exit codes) and the controller agree.

---

## 2. Fixtures and harness

### 2.1 Fixtures

| fixture | used by | notes |
|---|---|---|
| **scratch project** | L0, L2 | built by `editor_support.build()`; manifest + `main.lua` + a book/page/scene; no reference checkout needed (the `interact_support.lua` pattern) |
| **reference checkout** `test/reference-books` | class/asset/golden specs | the tracked golden fixture `kwik asset` already uses; specs **skip** without `KWIK_SAMPLE_BOOKS` |
| **stub HTTP server** | L1 | an `httptest` server (Go) or the python stub pattern (`test/specs/interaction/dispatch_stub.lua`) |
| **real project** | L5 | `KWIK_TEST_PROJECT`, default `test/sample-books` |

No scratch project is committed. A spec that builds one registers `_G.KWIK_TEST_CLEANUP`, as the
existing support modules do; `KWIK_TEST_PROJECT` opts out of cleanup.

### 2.4 Fixture health gate (required before any editor spec reads the reference)

`test/reference-books/` is hand-authored, so nothing else would notice it rotting. Before an editor
spec depends on it, **`test/internal/reference/health_spec.lua` must be green** (it is in the default
`kwik test` scan, network-free and Simulator-free):

| assertion | what it proves |
|---|---|
| `.kwik/project.json` + `Solar2D/main.lua` exist | it is still a kwik project |
| every `.lua` under `Solar2D/` compiles (53 files) | no syntax rot anywhere in the fixture |
| all nine `asset` page scenes compile | a broken scene cannot silently drop a page |
| `lib.scaffold.list_pages` returns all nine pages | the CLI's own reader agrees |
| `kwik asset check --book asset` exits 0 | the golden is internally consistent |

The **Simulator half** of "runs fine" cannot run in `kwik test` and is an opt-in gate: symlink an
installed plugin tree to `Solar2D/lua_modules` (the fixture ships without it), `kwik run
test/reference-books`, and assert `ERROR` never appears in `.kwik/logs/simulator.log`; remove the
symlink afterwards (never commit `lua_modules`). **Verified 2026-10-01**: `asset/video` booted,
`video.lua:onInit` ran, the asset scan completed, no `ERROR` (the only lines were the known
`turnOffNativeVideo` notes and a `GotoLastSelection` warning).

### 2.2 `test/internal/editor/editor_support.lua`

```lua
local S = require("editor_support")

S.build(opts)            -> root            -- scratch project; registers cleanup
S.controller(root, opts) -> ed              -- Editor.attach{ project = root, live = opts.live }
S.dispatch(root, cmd)    -> result          -- ed:dispatch(cmd); raises on failure
S.expect(code, fn)       -> err             -- pcall; asserts err.code == code, returns err
S.serialize(root)        -> { [relpath] = content }  -- a whole-tree snapshot for write assertions
S.normalize(result)      -> result          -- strip timestamps, absolute paths, host names
S.cli(argv)              -> exitCode        -- cli.main(argv), with output captured
```

Rules the harness enforces so a spec stays honest:

- `S.dispatch` performs **no** `print`; a test asserts that (4.2, no-`print`).
- `S.serialize` is the only way to assert "nothing was written": compare full-tree snapshots, not
  individual files, so an unexpected extra file fails.
- `S.normalize` is applied to every result before comparison, so a report's `createdAt`/path never
  makes a golden flaky.

### 2.3 `test/go/editor_test.go`

```go
runEditorSession(t, root, lines string, flags ...string) (exit int, responses []editorResponse)
```

It drives the real `lua/lib/editor_session.lua` through `newLuaState` (the pattern in
`test/go/interact_test.go`), replacing `print` with a collector and feeding `io.read` from the
script. `editorResponse` decodes `{id, ok, cmd, data, warnings, error}`.

The stub server reuses `interact_test.go`'s `captureServer`; the live adapter's requests are asserted
the same way `kwik interact`'s are today (method, path, `Content-Type`, body).

Goldens are compared with the Go JSON encoder's sorted keys (`test/go/asset_test.go`'s pattern) so
the expectation is deterministic.

---

## 3. Coverage contract

Every row below is a required test. A command is "covered" only when the whole row passes.

### 3.1 Per-command matrix — inspect (`EDITOR.md` §4.7)

For each of `state`, `book list`, `page list`, `layer list`, `layer get`, `class get`,
`command list`, `command get`, `asset list`, `asset show`, `asset check`:

| case | expectation |
|---|---|
| happy, scratch | `ok`, `changed=false`, `data` shape, `warnings` |
| happy, reference fixture | `data` matches the L3 golden (normalized) |
| empty | a book/page with no layers returns an empty list, not an error |
| miss | unknown book/page/layer/class/command → raises **3** with a hint naming the next command |
| bad address | a bare `en` that is not on the page → **3**; a valid nested path `readMe/en` → ok |
| determinism | two dispatches of the same command produce identical normalized `data` |

### 3.2 Per-command matrix — edit (`EDITOR.md` §4.7)

For each of `layer add|set|remove`, `class set`, `command add|set|remove`,
`asset link|unlink|sync`:

| case | expectation |
|---|---|
| happy | `changed=true`; `S.serialize` shows exactly the expected delta; generated files compile |
| scene updated | the scene names/omits the target as the operation implies |
| `--dry-run` | `data` describes the plan; `S.serialize` is byte-identical to before; `changed` still reported |
| idempotent | a second identical dispatch is `changed=false` and writes nothing |
| conflict | target exists without `--force` → **3**; with `--force` → replaces as documented |
| miss | unknown target → **3** |
| `--unset` / removal | the key/file/scene entry is gone, not emptied |
| warnings | a class whose `M.actions` names a missing command returns the warn-and-record case (`layer add --class`) |
| atomicity | a failing multi-page operation leaves the tree unchanged |

### 3.3 Invariants (`EDITOR.md` §4.2) — one named test each

| invariant | test |
|---|---|
| context injected, no module state | two `attach`ed editors on different roots do not interfere |
| structural addressing | a row label (`"├ en"`, `"en "`) is rejected or normalized, never matched silently |
| result-or-raise | every method returns a table or raises; `find` returns `(value, err)` |
| no `print` | stdout captured across a full happy-path dispatch is empty |
| no fixed timers | offline dispatch returns synchronously (assert wall time under a small bound) |
| idempotent writes | covered by 3.2 |
| `--dry-run` | covered by 3.2 |
| one writer | controller result equals the corresponding CLI command's report (3.5) |
| zero-warning `state` on a clean fixture | no `warnings` on the reference book |

### 3.4 Protocol (`editor_session`) — L1

| case | expectation |
|---|---|
| `id` echo | every response repeats its request `id` |
| happy stream | a 5-command script answers 5 lines, all `ok` |
| unknown `cmd` | `ok:false`, `error.code=1` |
| unparsable line | `{"id":null,"ok":false,"error":{"code":1,…}}`; the stream stays in sync |
| stop-on-error (default) | the first failure ends the stream; exit is that code |
| `--continue` | every line is answered; exit is the first error's code |
| `quit` | answers and exits 0 even mid-stream |
| live pass-through | a select response's `data` is the endpoint body unchanged (plus normalized `target`) |
| `--out` | the file holds request+response lines, in order |
| exit codes | 0 all-ok; 1 bad command; 3 miss; 4 live failure; 9 not a project |

### 3.5 The equality test (the heart of the design)

For a representative set — `layer get`, `layer set`, `command get`, `asset show` — run the operation
twice on the same starting tree:

1. through `kwik editor <noun> <verb>` (L0/L2), and
2. through `kwik <noun> <verb> --json` (the existing CLI),

and assert both the **`--json` payload** and the **resulting file tree** are identical. This is what
makes `EDITOR.md`'s "one writer" claim true instead of aspirational, and it is the test the first
draft could not have written.

### 3.6 Extraction regression (A.2) — L4

Before the `*_ops` extraction, capture the `--json` output of the existing verbs on
`test/reference-books`:

```
kwik layer list|get|diff, kwik command list|diff, kwik asset list|show|check
```

as goldens in `test/go/testdata/editor/`. After the extraction, `go test ./...` must pass with the
goldens **unchanged**. A behaviour-preserving refactor that is not behaviour-preserving fails here.

### 3.7 Live adapter — L1, stub server

| case | expectation |
|---|---|
| `select` happy | the request carries `channel="select"`, the right `table`, `layer`/`class`; `data` passes through |
| `right-click` / `alt` / `control` | the channel is set and `target` is injected (or omitted with the opt-out) |
| unreachable | **4**, hint names the URL and `httpServer = true` |
| non-JSON / non-2xx | **4** |
| non-PNG screenshot body / non-2xx on `screenshot` | **3** (keeps `kwik screenshot`'s codes; unreachable is still 4 — docs/EDITOR.md §8) |
| `{success=false,error="…"}` | **3**, message is the server's string |
| literal `null` body | **3** with "initialize the page first" (`GET /<book>/<page>`) |
| deferred body | honored within `--timeout`; a timeout is **4** |
| bad channel/table | **1** |
| `screenshot` | writes `kwik screenshot`'s fixed path; the result reports the path, never base64 |
| health probe absent | **4** with a version hint, not a mystery |

### 3.8 Golden reports — L3

`state`, `layer get --summary`, `command get` and `asset show|check` on `test/reference-books`,
normalized, compared to `test/go/testdata/editor/*.json`. These are the drift detectors for the
offline side.

### 3.9 Live e2e — L5 (opt-in)

`test/e2e/editor_spec.lua`, gated on `KWIK_TEST_PROJECT` + a Simulator, follows
`test/e2e/pages_spec.lua`: start a project with `httpServer = true`, `select` a layer, edit a
property offline, re-`select`, assert the change is visible and `screenshot` writes a PNG. It is a
**smoke** gate, not a matrix — the matrix is L1.

---

## 4. Layout

```
test/internal/editor/
├── editor_support.lua         the harness (§2.2)
├── state_spec.lua             §3.1 state
├── layer_spec.lua             §3.1–3.2 layer/class inspect+edit
├── command_spec.lua           §3.1–3.2 command inspect+edit
├── asset_spec.lua             §3.1–3.2 asset inspect+edit (skips without the reference)
├── invariants_spec.lua        §3.3
├── equality_spec.lua          §3.5
└── cli_spec.lua               L2: argv, flags, --json, exit codes
test/go/
├── editor_test.go             L1 protocol + goldens (§3.4, §3.6)
├── editor_live_test.go        L1 live adapter (§3.7; same stub pattern)
└── testdata/editor/*.json     L3/L4 goldens
test/e2e/editor_spec.lua       L5 (opt-in, real Simulator)
```

Spec names are `*_spec.lua`; support modules are not (the `kwik test` discovery rule). `zz_` is not
needed here — the controller specs do not share a mutating build the way the animation suite does.

---

## 5. Determinism rules

1. No network in L0–L4. Live is always a stub.
2. No Simulator in the default scan.
3. No wall-clock in assertions: `S.normalize` strips `createdAt`/`updatedAt` and absolute paths.
4. File-tree assertions use `S.serialize` (full tree), never a single `read`.
5. JSON goldens use the Go encoder's sorted keys.
6. The reference fixture is read, never written; a spec that must write copies it first.
7. `KWIK_SAMPLE_BOOKS` absent ⇒ the fixture specs **skip with a reason**, not fail (existing rule).

---

## 6. Definition of done (task A.5)

- [ ] Every `EDITOR.md` §4.7 catalog row has a happy and a failure test.
- [ ] Every `EDITOR.md` §4.2 invariant has a named test.
- [ ] Every `EDITOR.md` §9 correction has a regression test (default URL `127.0.0.1:9090`; the
      four live failure surfaces; error codes per SPEC §13; `id` echo).
- [ ] The `--json` goldens of the existing verbs are unchanged after the A.2 extraction.
- [ ] `go test ./...` passes; `./kwik test` passes; both are network-free and Simulator-free.
- [ ] `test/e2e/editor_spec.lua` passes against a real project when explicitly run.
- [ ] `test/internal/reference/health_spec.lua` is green (§2.4) before any editor spec reads the
      reference fixture, and stays green.
- [ ] `test/README.md` gains an `editor/` section pointing at this document.

---

## 7. Explicitly not tested here

- The in-Simulator panel's layout/rendering (plugin, B; visual, not unit).
- The plugin's write path `POST …/<layer>/<class>` (`EDITOR.md` D3 — offline writes only in 6.A).
- `GET /unittest` (`EDITOR.md` §10 Q6).
- Anything requiring a *second* concurrent writer while a Simulator serves (`EDITOR.md` §10 Q2).

---

## 8. Open test questions

1. **Golden transport**: Lua specs cannot easily produce byte-stable JSON (empty table is `{}`, key
   order), so L3 goldens live in Go. Confirm the harness keeps the Lua-side assertions structural
   (L0) and the byte-level ones in Go (L3).
2. **Stub transport**: reuse the Python HTTP stub pattern (`test/specs/interaction/dispatch_stub.lua`
   starts one) for a Lua-side live spec, or keep **all** live stubbing in Go (`editor_test.go`) and
   let L0 cover only offline? Default: Go only, so `./kwik test` never needs `python3`.
3. **Timing bound** for the no-timers invariant (§3.3): a fixed millisecond budget is host-
   dependent; propose "completes within the same process tick / no `os.clock` sleep observed"
   instead of a hard number.
4. **L5 scope**: is a live smoke test in scope for A.5, or explicitly deferred with the panel work?
