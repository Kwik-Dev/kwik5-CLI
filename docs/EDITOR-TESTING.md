# Editor controller — test specification

**Status**: **Implemented** (ROADMAP Phase 6 task A.6, landed 2026-10-03) — the contract this document
specifies is on `main` and green. Kept as the acceptance record. Written 2026-10-01 as a companion
to `docs/EDITOR.md` (the design); design rationale is `EDITOR.md`.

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
| **L1 — protocol / contract** | `test/go/editor_test.go`, `test/go/editor_live_test.go`, `test/go/editor_warnings_test.go` | a stub HTTP server | `go test ./...` |
| **L2 — CLI integration** | `test/internal/editor/cli_spec.lua`, `test/go/editor_cli_test.go` | a scratch project | `./kwik test` / `go test ./...` |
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
| **scratch project** | L0, L2 | built by `editor_support.build(name[, book])`; manifest + `main.lua` + a book/page/scene; no reference checkout needed for the offline rows (the `interact_support.lua` pattern) |
| **plugin template tree** | L0 (the three rendered rows) | the checkout's `Solar2D/lua_modules/kwiksher/resources/template` — `layer add`, `command add` and `command set` render from it (`lib/layer.lua:163`, `lib/action.lua:20`); `matrix_spec.lua` copies `components/pageX/{shape,layer,interaction}` and `commands/` into the scratch project, and those rows **skip with a reason** without it (§5.7) |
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

S.build(name[, book])    -> root            -- scratch project, rebuilt from scratch; registers cleanup
S.prepare() / S.reset()  -> root            -- the suite fixture / back to its built state
S.controller(root)       -> ed              -- Editor.attach{ project = root }
S.dispatch(cmd[, root])  -> result          -- ed:dispatch(cmd); raises on failure
S.expect(code, fn)       -> err             -- pcall; asserts err.code == code, returns err
S.serialize(root)        -> { [relpath] = content }  -- a whole-tree snapshot for write assertions
S.same_tree(a, b)        -> bool, why       -- the "nothing was written" comparison
S.rebase(text, from, to) -> text            -- one project root spelled as another
S.cli(argv)              -> exitCode, stdout -- cli.main(argv), with the output captured
S.cli_json(argv[, code]) -> the `--json` document (asserting the verb's exit code)
```

Rules the harness enforces so a spec stays honest:

- `dispatch` performs **no** `print`; a test asserts that (`controller_spec.test_dispatch_never_prints`,
  `invariants_spec.test_no_print_across_a_write_and_a_diagnosed_failure`).
- `S.serialize` is the only way to assert "nothing was written": compare full-tree snapshots with
  `S.same_tree`, not individual files, so an unexpected extra file fails.
- The controller's reports carry the project's **absolute** paths, exactly as the CLI's `--json`
  does, so the Lua assertions are structural (names, kinds, counts, `changed`) and the byte-level
  comparisons are the Go goldens (§3.6/§3.8), which normalize `<ROOT>`/`<REF>` first. The one
  cross-project comparison is `S.rebase`.

### 2.3 `test/go/editor_*.go`

```go
runEditorSession(t, root, script string, opts editorSessionOptions) (exit int, responses []editorResponse)
runEditorCall(t, root, liveURL string, timeout float64, method, cmdJSON string) editorCall
runEditorCLI(t, script []string, args ...string) (exit int, stdout, stderr string)
```

`runEditorSession` drives the real `lua/lib/editor_session.lua` through `newLuaState` (the pattern in
`test/go/interact_test.go`), replacing `print` with a collector and feeding `io.read` from the
script. `editorResponse` decodes `{id, ok, cmd, changed, target, data, warnings, error}`.
`runEditorCall` drives one controller call (the sugar or `ed:dispatch`) against a stub URL.
`runEditorCLI` drives `cli.main` instead, so `lua/commands/editor.lua` is what wires argv into
`session.run` — that is the L2 half of the protocol rows (§3.4).

The stub server reuses `interact_test.go`'s `captureServer`; the live adapter's requests are asserted
the same way `kwik interact`'s are today (method, path, `Content-Type`, body).

Goldens are compared with the Go JSON encoder's sorted keys (`test/go/asset_test.go`'s pattern) so
the expectation is deterministic.

---

## 3. Coverage contract

Every row below is a required test. A command is "covered" only when the whole row passes.

### 3.1 Per-command matrix — inspect (`EDITOR.md` §4.7)

For each of `state`, `book list`, `page list`, `layer list`, `layer get`, `class get`,
`command list`, `command get`*, `asset list`, `asset show`, `asset check`:

\* `command get` is not a catalog row (`EDITOR.md` §4.7 — the CLI has no such verb); the inspector
for a command is `command list` plus `command diff`.

| case | expectation |
|---|---|
| happy, scratch | `ok`, `changed=false`, `data` shape, `warnings` (`matrix_spec.lua`, one entry per row) |
| happy, the verb's document | `data` is `kwik <noun> <verb> --json` on the same tree (`equality_spec.lua`, `cli_spec.lua`); the L3 goldens pin that document (§3.6) |
| empty | a book/page with no layers returns an empty list, not an error |
| miss, the address | unknown book/page/command → raises **3** with a hint naming the next command |
| miss, the name | an unknown layer or class is a **report**, not a raise: `layer get`/`class get` answer `present = false`, and `find` is what turns that into **3** (`required_spec.lua`) |
| bad address | a bare `en` on a page that has no such child keeps its spelling and is reported `present = false`; a nested path `readMe/en` resolves → ok (`controller_spec.lua`) |
| determinism | two dispatches of the same command produce identical `data` (`matrix_spec.test_every_inspect_row_is_deterministic`) |

### 3.2 Per-command matrix — edit (`EDITOR.md` §4.7)

For each of `layer add|set|remove`, `class set`, `command add|set|remove`,
`asset link|unlink|sync`:

| case | expectation |
|---|---|
| happy | `changed=true`; `S.serialize` shows exactly the expected delta; generated files compile |
| scene updated | the scene names/omits the target as the operation implies |
| `--dry-run` | `data` describes the plan; `S.serialize` is byte-identical to before; `changed` still reported |
| idempotent | a second identical dispatch is `changed=false` and writes nothing — or, where the target is gone (or still there) the documented **3** (`layer add|remove`, `command add|remove`, `asset unlink`), again with the tree untouched |
| conflict | target exists without `--force` → **3**; with `--force` → replaces as documented |
| miss | unknown target → **3** |
| `--unset` / removal | the key/file/scene entry is gone, not emptied |
| warnings | a class whose `M.actions` names a missing command returns the warn-and-record case (`layer add --class`) |
| atomicity | a failing multi-page operation leaves the tree unchanged |

The table is `matrix_spec.lua`'s `ROWS`: one entry per row of `EDITOR.md` §4.7, each naming a happy
command and its diagnosed failures (including the `1`/`3`/`4`/`9` code each one is). Its `WRITES`
table is the right-hand column above — every write row is dispatched twice (`--dry-run`, then twice
for idempotence-or-conflict) with a whole-tree comparison before and after, which is also the
atomicity assertion. The columns that need their own state live where they are cheapest:
`--force` and the warnings case are two `layer add` `extra` cases in the same table, and `--unset`
is `controller_spec.test_layer_set_unset_removes_the_key`.

### 3.3 Invariants (`EDITOR.md` §4.2) — one named test each

| invariant | test |
|---|---|
| context injected, no module state | `controller_spec.test_two_editors_do_not_share_state` |
| structural addressing | `controller_spec.test_a_row_label_is_stripped_before_addressing`, `controller_spec.test_a_bare_child_alias_resolves_to_the_scene_path` |
| result-or-raise | `invariants_spec.test_every_entry_point_returns_a_table_or_raises` (`find`'s `(value, err)` is `required_spec.test_find_returns_the_result_or_nil_and_a_code_3`) |
| no `print` | `controller_spec.test_dispatch_never_prints`, `invariants_spec.test_no_print_across_a_write_and_a_diagnosed_failure` |
| no fixed timers | `invariants_spec.test_offline_dispatch_is_synchronous_and_never_sleeps` |
| idempotent writes | `matrix_spec.test_every_write_row_is_idempotent_or_conflicts_the_second_time` |
| `--dry-run` | `matrix_spec.test_every_write_row_honours_dry_run` |
| one writer | `equality_spec.lua` (controller vs the verb) and `cli_spec.lua` (the same through `cli.main`) |
| zero-warning `state` on a clean fixture | `controller_spec.test_state_reports_the_books_pages_and_the_selection` |

### 3.4 Protocol (`editor_session`) — L1

| case | expectation | where |
|---|---|---|
| `id` echo | every response repeats its request `id` | `editor_test.go` |
| happy stream | a 5-command script answers 5 lines, all `ok` | `editor_test.go` |
| unknown `cmd` | `ok:false`, `error.code=1` | `editor_test.go` |
| unparsable line | `{"id":null,"ok":false,"error":{"code":1,…}}`; the stream stays in sync | `editor_test.go` |
| stop-on-error (default) | the first failure ends the stream; exit is that code | `editor_test.go` |
| `--continue` | every line is answered; exit is the first error's code | `editor_test.go` (opts) and `editor_cli_test.go` (argv) |
| `quit` | answers and exits 0 even mid-stream | `editor_test.go`, `cli_spec.lua` |
| empty `warnings` | `[]`, not `{}` | `editor_warnings_test.go` |
| live pass-through | a select response's `data` is the endpoint body key for key (nested/unknown keys included), its `warnings` are lifted into the result, and `target` is the normalized address | `editor_live_test.go` |
| `--out` | the file holds request+response lines, in order | `editor_test.go` (opts) and `editor_cli_test.go` (argv) |
| `--dry-run` | every write in the stream is planned, none is written | `editor_test.go` (opts) and `editor_cli_test.go` (argv) |
| bare `kwik editor` | a reachable stub exits 0 reporting `GET /health`; without one, 4 with the `httpServer = true` hint | `editor_cli_test.go` (`cli_spec.lua` covers `--help`) |
| exit codes | 0 all-ok; 1 bad command; 3 miss; 4 live failure; 9 not a project | `editor_test.go`, `cli_spec.lua` |

### 3.5 The equality test (the heart of the design)

For a representative set — the reads `layer list`, `layer get`, `layer get --summary`, `class get`,
`command list`, `asset list|show|check`, `page list`, `book list` and the edits `layer set`,
`command remove` — run the operation twice on the same starting tree:

1. through `kwik editor <noun> <verb>` (L0/L2), and
2. through `kwik <noun> <verb> --json` (the existing CLI),

and assert both the **`--json` payload** and the **resulting file tree** are identical
(`equality_spec.lua` for the controller, `cli_spec.lua` for the same through `cli.main`). This is
what makes `EDITOR.md`'s "one writer" claim true instead of aspirational, and it is the test the
first draft could not have written. `command get` is not in the set because the row does not exist
(`EDITOR.md` §4.6 note).

### 3.6 Extraction regression (A.2) — L4

Before the `*_ops` extraction, capture the `--json` output of the existing verbs on
`test/reference-books`:

```
kwik layer list|get|diff, kwik command list|diff, kwik asset list|show|check
```

as goldens in `test/go/testdata/editor/`. After the extraction, `go test ./...` must pass with the
goldens **unchanged**. A behaviour-preserving refactor that is not behaviour-preserving fails here.

### 3.7 Live adapter — L1, stub server

Every row below is `test/go/editor_live_test.go`, which drives one controller call against an
`httptest` `captureServer` and asserts both the request that reached it and the result that came
back.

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

The drift detectors are the extracted verbs' `--json` documents in
`test/go/testdata/editor/*.json`, compared by `test/go/{layer,command,asset}_golden_test.go` — the
same goldens §3.6 uses to prove the A.2 extraction. The controller has no goldens of its own: its
`data` **is** that document, asserted against the live verb instead of a stored copy
(`equality_spec.lua`, `cli_spec.lua`), which cannot drift from the verb by construction. There is no
`state` golden — `state.books` is the `book list --json` document, which
`equality_spec.test_state_reuses_the_book_list_reader` compares directly — and no `command get`
golden, because that row does not exist (`EDITOR.md` §4.7).

### 3.9 Live e2e — L5 (opt-in)

`test/e2e/editor_spec.lua`, gated on `KWIK_TEST_PROJECT` + a Simulator, follows
`test/e2e/pages_spec.lua`: start a project with `httpServer = true`, `select` a layer, edit a
property offline, re-`select`, assert the change is visible and `screenshot` writes a PNG. It is a
**smoke** gate, not a matrix — the matrix is L1.

---

## 4. Layout

```
test/internal/editor/
├── editor_support.lua      the harness (§2.2)
├── controller_spec.lua     §3.1–3.3 attach/dispatch, addressing, the catalog, writes
├── required_spec.lua       §3.3 the address guards and `find`, the one non-raising ask
├── matrix_spec.lua         §3.1–3.2 the per-row matrix, `--dry-run`, idempotence
├── invariants_spec.lua     §3.3 the invariants that had no test of their own
├── equality_spec.lua       §3.5 one writer: controller `data` == the verb's `--json`
└── cli_spec.lua            L2: argv, flags, --json, exit codes

test/go/
├── editor_test.go          L1 protocol (§3.4)
├── editor_live_test.go     L1 live adapter + stub (§3.4 pass-through, §3.7)
├── editor_cli_test.go      L2 argv: --out/--continue/--dry-run, the bare form, --help
├── editor_warnings_test.go §3.4 the empty-`warnings` array
├── {layer,command,asset}_golden_test.go  L3/L4 the extracted verbs' `--json`
└── testdata/editor/*.json  L3/L4 goldens
test/e2e/editor_spec.lua      L5 (opt-in, real Simulator) — not written yet (§8 Q4)
```

Spec names are `*_spec.lua`; support modules are not (the `kwik test` discovery rule). `zz_` is not
needed here — the controller specs do not share a mutating build the way the animation suite does;
`editor_support.reset()` puts the fixture back instead.

---

## 5. Determinism rules

1. No network in L0–L4. Live is always a stub.
2. No Simulator in the default scan.
3. No wall-clock in assertions. The controller's reports carry the project's absolute paths (the CLI's
   `--json` does too), so the Lua comparisons are structural and the byte-level ones are the Go
   goldens, which normalize `<ROOT>`/`<REF>` first (§2.2).
4. File-tree assertions use `S.serialize` (full tree), never a single `read`.
5. JSON goldens use the Go encoder's sorted keys.
6. The reference fixture is read, never written; a spec that must write copies it first.
7. `KWIK_SAMPLE_BOOKS` absent ⇒ the fixture specs **skip with a reason**, not fail (existing rule:
   the layer/class specs skip without the reference checkout, and `matrix_spec.lua` skips the three
   rendered rows without the plugin template tree).

---

## 6. Definition of done (task A.5)

Status after A.6 — every box below is either ticked with the test that holds it, or open with the
reason.

- [x] Every `EDITOR.md` §4.7 catalog row has a happy and a failure test (except `quit`, which has
      no failure path).
      `matrix_spec.lua`'s `ROWS` is the table (one entry per row, `test_every_row_has_a_happy_result`
      / `test_every_row_has_a_diagnosed_failure`); the six live rows' happy half is the stub server
      in `test/go/editor_live_test.go` (§3.7), and their offline half is exit 4 with the hint. The
      three rows that render from the plugin template tree skip without it (§2.1).
- [x] Every `EDITOR.md` §4.2 invariant has a named test — §3.3 is the table of them.
- [x] Every `EDITOR.md` §9 correction has a regression test: the default URL is named by
      `editor_cli_test.go`'s `--help` and unreachable-server cases (C1); the four live failure
      surfaces are `editor_live_test.go`'s null / `{success=false}` / non-JSON / non-2xx / deferred
      cases (C3, §8); the codes are `editor_test.go`'s `TestEditorSessionExitCodes` and the
      per-row matrix (C12); the `id` echo is `editor_test.go`'s `wantIDs` (C14).
- [x] The `--json` goldens of the existing verbs are unchanged after the A.2 extraction
      (`test/go/{layer,command,asset}_golden_test.go` pass against the checked-in goldens).
- [x] `go test ./...` passes; `./kwik test` passes; both are network-free and Simulator-free
      (2026-10-01: `go test ./...` ok; `./kwik test` 487 passed, 0 failed, 3 skipped — the three
      pre-existing interaction skips).
- [ ] `test/e2e/editor_spec.lua` passes against a real project when explicitly run — **open**: the
      file does not exist yet. It is the L5 smoke gate (§3.9) and needs a Simulator, so it is
      deferred with the panel work (§8 Q4).
- [x] `test/internal/reference/health_spec.lua` is green (§2.4) and stays green. No editor spec reads
      `test/reference-books`; the fixture the matrix reads is the plugin template tree (§2.1), which
      is guarded the same way (skip with a reason).
- [x] `test/README.md` has the `editor/` section pointing at this document (and at the Go harnesses).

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
   (L0) and the byte-level ones in Go (L3). — **settled**: the Lua layer compares the controller's
   `data` with the verb's document on the same tree (`equality_spec.lua`, `cli_spec.lua`), so there
   are no Lua-side byte goldens to keep (§3.8).
2. **Stub transport**: reuse the Python HTTP stub pattern (`test/specs/interaction/dispatch_stub.lua`
   starts one) for a Lua-side live spec, or keep **all** live stubbing in Go (`editor_test.go`) and
   let L0 cover only offline? — **settled**: Go only. `./kwik test` never needs `python3`, and the
   Lua side asserts the offline half of a live row (exit 4 + the hint).
3. **Timing bound** for the no-timers invariant (§3.3): a fixed millisecond budget is host-
   dependent; propose "completes within the same process tick / no `os.clock` sleep observed"
   instead of a hard number. — **settled** as `invariants_spec.test_offline_dispatch_is_synchronous_and_never_sleeps`:
   it asserts both that this VM has no `timer` to defer through and that 20 offline dispatches stay
   under 0.5 s — an order of magnitude below `helper.lua`'s shortest 500 ms defer, so it is not a
   host-dependent micro-benchmark.
4. **L5 scope**: is a live smoke test in scope for A.5, or explicitly deferred with the panel work?
   — **still open**: deferred; `test/e2e/editor_spec.lua` does not exist (§6).
