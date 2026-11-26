# Roadmap — implementation order for the pending work

A sequencing plan across the features that were specified but not built. Read `HANDOFF.md` first
for repo state; the per-feature detail lives in `HANDOFF-asset.md` (SPEC §23) and
`HANDOFF-recording.md` (design note; the contract is SPEC §25), and the newly written SPEC §24
(syntax help); **`EDITOR.md` is the design for `kwik editor` (Phase 6)**. Paths are relative to
the repository root unless they start with `docs/`; this document lives in `docs/`.

**Status: complete through Phase 9 (refreshed 2026-11-24).**
Phases −1 through 7 are **done and landed on `main`**
(the Phase 2–7 stack merged at `acd5d70`; PRs #16/#17 before it). This document is kept as the
implementation-order record — the per-phase tables below are the historical plan, with each row's
`done` marker as it landed. Read `HANDOFF.md` §7–§8 for what is actually left (upstream/plugin
work and deferred Simulator checks, not CLI code).

---

## Phase −1 — settle the working tree

Done in the docs/layout session (2026-09-30); the workspace is clean.

- The docs move (`docs/` holds `HANDOFF*`, `ROADMAP`, `ISSUES`), the Go-test move (`test/go/`,
  package `gotest`) and SPEC §24 are **committed** on `feat/class-generation-and-e2e`
  (`5e71528` add, `8a3c6ce` remove, `5ddfe48` spec).
- `test/reference-books/` is committed (`0e2e4f3`, **104 tracked files**; the extra on-disk
  `.kwik/logs/simulator.log` is ignored). Source of truth is `but status` / `git log` — not a
  stale handoff paragraph.
- **`kwik record` now has a spec** — **SPEC §25** (2026-09-30), which answers
  `HANDOFF-recording.md` §10. That handoff stays the design note; SPEC §25 is the contract.
- Upstream plugin work (#24–#26, #29, the recording routes) shares one release channel; batch it
  into **one** plugin branch, because re-tagging an asset under the same tag is a known pain
  (`ISSUES.md` #23).

## Phase 0 — correctness + the syntax-help surface (small, unblocks the agent use case)

| # | Task | Files | Effort | Depends on |
|---|---|---|---|---|
| 0.1 | **done** — **Repoint the action catalog** to `resources/template/commands/model.lua`; regression test (`animation.playRandom` accepted, `animation.playAll` rejected) | `lua/lib/action.lua`, `test/go/action_test.go` / spec | S (0.5d) | — |
| 0.2 | **done** — **§24 syntax help** — `help commands` / `command <c.v>` / `classes` / `class <n>`, `--json`; export `classes.defaults` | `lua/commands/help.lua`, `lua/lib/classes.lua`, `lua/cli.lua`, `test/internal/help/` | M (1–1.5d) | 0.1 (shared reader) |
| 0.3 | **done** — **Class ↔ actionCommand check** — `M.actions.onTap` must name a page command whose module and model exist; checked by `layer add` (exit 3, `--json` `warnings` for the empty case), reported by `layer get`, and enforced when `book new` / `page add` copy a class (unknown command = exit 3, module/model not written yet = warning) (committed on `feat/help-syntax`) | `lua/lib/classes.lua`, `lua/lib/binding.lua`, `lua/commands/layer.lua`, `lua/lib/scaffold.lua`, `test/internal/layer/action_spec.lua`, `test/internal/layer/copy_action_spec.lua` | S (0.5–1d) | 0.1 |

Why first: 0.1 is a **live silent bug** (`command add` rejects real verbs and accepts
`animation.playAll`, which renders an empty action); 0.2 is the point of SPEC §24 and is
read-only; 0.3 reuses the same catalog and catches the bug class that cost the last debugging
round.

## Phase 1 — finish the documented CRUD family (medium, plugin-independent)

| # | Task | Files | Effort |
|---|---|---|---|
| 1.1 | **done** — `page remove`, `book remove` (§20.3, all-or-nothing across scene + `index.lua`, no `.bak`; Q19 answered: the exporter regenerates the scene/index, so a remove says so in its output) | `lua/commands/{page,book}.lua`, `lua/lib/scaffold.lua` | M (1–1.5d) |
| 1.2 | **done** — `book`/`page`/`layer rename` (§21, including the exporter/editor gaps it fixes: `models/<page>`, the shared-asset `<page>/<layer>` reference, `<layer>_properties.lua`, the word-boundary rule, name validation, no `.bak`; Q26 answered — groups and joints name a layer, timers and variables do not) | `lua/commands/*`, `lua/lib/rename.lua` | L (2–3d) |

Why here: both are already specced and README-documented, neither touches the plugin, and 1.1 is a
working template for 1.2's all-or-nothing rule.

## Phase 2 — the asset library (large; staged so read-only ships first)

| # | Task | Depends on | Effort |
|---|---|---|---|
| 2.1 | **done** — `lua/lib/asset.lua` (Lua-literal `model.lua` reader) + **`asset show`** | fixture | M (1–1.5d) |
| 2.2 | **done** — **`asset list`** (scan rules) + **`asset check`** (read-only report, exit 3) — first green run on `test/reference-books` | 2.1 | M (1.5–2d) |
| 2.3 | `model.lua` writer + **`asset link`/`unlink`** + scene attach — **done** for the layer classes (video, video_png, particles, sprite, web, sync) **and** the page-level `--class audio` component | 2.2, upstream #24–#26/#29 | L (2d) |
| 2.4 | **`asset sync`** (+ `--prune`) and **`--asset`** on `layer add`/`set` — **done** | 2.3 | M (1.5d) |
| 2.5 | `test/internal/asset/` + golden `show --json` — **done** (`show`/`list`/`check`/`link`/`unlink`/`sync`/`layer --asset`/`audio`) | 2.2–2.4 | M (1.5d) |
| 2.6 | **done** — public spec suites for every sample book/page the CLI can express: the bespoke `animation`/`interaction`/`layer` recipes plus generated `test/specs/<book>/<page>_spec.lua` for `asset`/`book`/`keyboard`/`lingualSample`/`page`/`particles`/`physics`/`replacement`/`shape`/`snowMan` (shared `test/specs/support/reference_support.lua`) | 2.1–2.5, `test/README.md` patterns | M (1–2d) |
| 2.U | **done** — #24/#27/#30–#32 plugin-side + the re-uploaded asset; #25/#26 generator-side (`fix/class-render`); #29 pinned by the generator and released | — | — |

Key ordering fact: **2.1/2.2 do not need the upstream fixes** and give immediate value
(`check` green on the fixture). **#24–#26 are done** — #25/#26 generator-side in this repo
(`fix/class-render`) and #24 plugin-side (`263cedf`) — so 2.3's `video_png`/`sprite`/`sync` classes
now parse. **#29 (`layerMod`) remains open** and is excluded while `Application.lua` carries
unrelated edits, so only 2.3's `video_png` layer name is still gated on it.

Landed with 2.1–2.2 (`feat/asset`): `lua/lib/asset.lua`, `lua/commands/asset.lua`, the registration
in `lua/cli.lua`/`help.lua`/`README.md`, `test/internal/asset/` (`show`/`list`/`check` specs) and the
golden `test/go/asset_test.go` + `test/go/testdata/asset_model.expected.json`. 2.5's `link`/`sync`
specs remain.

## Phase 3 — `kwik record` (medium; parallelizable with Phase 2)

Different files (plugin `kwik/server/` vs `lua/lib/asset.lua`), so this is a **parallel track**,
not a serial one.

| # | Task | Repo | Effort |
|---|---|---|---|
| 3.0 | **done** — SPEC §25 (contract + resolved §10), the §5 line and the README section; the `help.lua` line lands with 3.2 | CLI | — |
| 3.1 | **done** — `recordingManager.lua` routes + capture loop (plugin, `~/GitHub/kwik5-plugin` @ `a1b1485`) | plugin | M (1–1.5d) |
| 3.2 | **done** — `kwik record` + ffmpeg assembly + exit codes (`lua/commands/recording.lua`) | CLI | L (1.5–2d) |
| 3.3 | **done** — `kwik test test/e2e --record` + `--record-fps`/`--record-hold` (`lua/commands/test.lua`, `test/e2e/e2e_support.lua`) | CLI | M (1d) |

Batch 3.1 with 2.U in one plugin session.

## Phase 4 — structural scene work (high value, touches core)

| # | Task | Files | Effort |
|---|---|---|---|
| 4.1 | **done** — **Nested layers** — the scene model (`children` in `lib.scene`), `layer add --parent`, path addressing (`parent/child`) for set/get/diff/remove, `target = "readMe/en"`, and the reproduction of the reference `interaction/button` nesting in its spec | `lua/lib/scene.lua`, `lua/commands/layer.lua`, `test/specs/interaction/` | L (3–4d) |
| 4.2 | **done** — **`layer get`/`diff` other-side class discovery + `--summary`** (each side's own scene, the union compared; a semantic property/action comparison) and **`command diff <name> --against <project>`** (module + model line diff) | `lua/commands/{layer,command}.lua`, `lua/lib/diff.lua`, `lua/lib/asset.lua`, `test/internal/{layer,command}/` | M (1.5d) |

Why late: it rewrites the scene reader that Phases 1–2 depend on. Done after 2.x, and the endpoint
harness's nested `readMe/{en,ja,pt,sp}` cases now build from scratch (SPEC.md §26).

## Phase 5 — polish (fillers, any time)

- `docs/ISSUES.md` **#3** — **done**: `release.diagnose_install_failure` returns the code and
  `new`/`update` raise 4 (API unreachable) and 5 (release has no plugin asset).
- `docs/ISSUES.md` **#4/#8** — **done**: `new --json` is now clean, `doctor` and `update` gained
  `--json`, and `--yes` (#7) / `--force` / `--no-skins` (#8/#15) all landed (the native installer,
  Phase 7.3–7.4).
- **done** — `page add --layer` reports the import (`source = "exporter"`) like `layer add`.
- **done** — the test runner sorts lunatest suites (`test/lunatest.lua`), so the order is
  deterministic and `zz_consistency_spec` is guaranteed last, not by convention.
- **Open (optional)** — `layer add --target <layer>` for a class that animates another layer;
  decide whether `--action` grows into a general `--property key=value`. Today the target is set
  through `--actions '[{"command":…,"params":{"target":…}}]'`, so this is convenience only.

## Phase 6 — `kwik editor` (the editor controller; CLI is the near-term half)

The design is **`docs/EDITOR.md`** (2026-10-01, revised after a source review). The deliverable is a
first-class **editor controller**: a closed `noun verb` command layer (inspect/edit offline, live
select/screenshot), exposed as `kwik editor` and a headless JSONL protocol. It is **offline-first**
(no Simulator needed to read or write the project) and reuses the existing verbs as the single
writer via extracted `lua/lib/<noun>_ops.lua` cores. Live navigation reuses the already-specified
`POST /api/interaction/dispatch` (`channel="select"`, `EDITOR_TABLES`), documented in the plugin's
`kwik/server/SPEC_interaction_endpoint.md` §9; `kwik interact` already wraps it.

The in-Simulator panel **already exists** in the plugin (`kwik/editor/`, 216 Lua files), driven today
by `Solar2D/Test/helper.lua` — which is unpolished (globals, `print`, text matching, silent no-ops,
fixed timers; `docs/EDITOR.md` Appendix B). Phase 6.B replaces that command layer with the same
controller contract over the injected editor objects. **IDE integration (the former Phase C) was
dropped.**

| # | Task | Repo | Effort | Depends on |
|---|---|---|---|---|
| A.1 | **done** — `kwik/editor/controller/api.lua` (plugin `feat/editor-controller`): the §4 contract as an adapter over `interactionManager`'s exported engine (no second engine, no new route); `GET /health` already exists. Real-Simulator smoke passed | `~/GitHub/kwik5-plugin` | M | — |
| A.2 | **done** — extracted `lua/lib/{layer,command,asset}_ops.lua` from `commands/{layer,command,asset}.lua`; the commands became argv+presentation wrappers; `--json` byte-identical (27 goldens) | `kwik5-CLI` | L | — |
| A.3 | **done** — **Controller core (offline)** — `lua/lib/editor_controller.lua`: `attach`/`dispatch`, target normalization, `state`/`list`/`get`/`add`/`set`/`remove` routed to the `*_ops`, the result/raise contract; unit specs | `kwik5-CLI` | M | A.2 |
| A.4 | **done** — **Live adapter** — `select`/`right-click`/`interact`/`screenshot`/`await` in the controller, via `lib/http` (interaction + screenshot routes), with the four failure surfaces mapped; stub-server tests | `kwik5-CLI` | M | A.3 |
| A.5 | **done** — **`kwik editor` + headless JSONL** — `lua/commands/editor.lua` (flags, exit codes, single-command form) + `lua/lib/editor_session.lua` (JSONL, mandatory `id` echo, stop-on-error, `--out`); registered in `cli.lua`/`help.lua`/README | `kwik5-CLI` | M | A.3–A.4 |
| A.6 | **done** — **Editor test framework + complete test spec** — implemented `docs/EDITOR-TESTING.md`: `test/internal/editor/editor_support.lua`, the L0–L4 matrix (per-command coverage, invariants, equality, protocol, live stub) | `kwik5-CLI` | M | A.5 |
| B.1 | **done (seam)** — the editor builds one `controller/api.lua` in `didShow` and exposes it as `editor.api` / `kwikGlobal.editorApi` / `props.api` / `harness.api`, released+closed on destroy; real-Simulator reload test passed. The plugin is also **decoupled from `test.helper`** (`6be1b66`). Panel selector commands are a different layer and stay. **The `Solar2D/Test` suite and its `helper.lua` are preserved as-is by decision** — `kwik editor`'s controller is a separate, better path, not a replacement | plugin | L | A.1 |
| B.2 | Live preview — **dropped by decision** (D12): no in-panel preview; a scene/router update needs a Simulator reload | plugin | — | — |

Key ordering fact: **A.2–A.6 need no plugin release** — the offline controller and protocol are
unit-testable with `newLuaState` and a stub server (the `kwik interact` pattern in
`test/go/interact_test.go`). A.1 is plugin-side and gates only the live half (B).

## Phase 7 — utility commands (port the three template scripts)

The design is **`docs/UTILITIES.md`**; the contract is **SPEC §27** (which also records the D-E
revision and the amended §17 non-goals). Three commands replace scripts a created project currently
carries by hand: `kwik font` (from `fetch_google_fonts.sh`), `kwik install` (from `update_kwik.sh`),
`kwik psd` (from `create_layered_psd.py`). The font script's URLs are **404 today (verified)**, the
installer's B1–B6 defects are documented, and the PSD tool needs a Python toolchain the thin host
should not absorb — hence a catalog, a native installer, and a bundled wrapper. **Resolved
2026-10-01:** D-E approved (native install, with a user-approval prompt + `--yes`); the font names
stay the script's exact filenames with a pinned static source; `kwik psd new` runs a CLI-bundled
script; `kwik install` is exposed.

| # | Task | Repo | Effort | Depends on |
|---|---|---|---|---|
|---|---|---|---|---|
| 7.1 | **done** — **Font catalog + `kwik font`** — `lua/lib/fonts.lua` with the script's exact filenames (`Roboto-Regular.ttf`, …) + pinned static source/sha256, `list`/`fetch`, target resolution, idempotent downloads, `doctor` check (includes the pinned-source spike) | `kwik5-CLI` | M | — |
| 7.2 | **done** — **`kwik.archive.extract`** host primitive — Go `archive/tar` + `compress/gzip`, `{strip}`, path-escape guard; `host/archive_test.go` | `kwik5-CLI` | S | — |
| 7.3 | **done** — `lua/lib/install.lua` + `kwik install`: approval prompt + `--yes`; release resolution with digest + newest-with-asset fallback (walks `/releases`); digest-verified download; extract+swap the plugin tree (all-or-nothing); `lua_modules` copy (merged, not pruned); skins; `--tag/--plugin/--no-skins/--no-modules/--force/--dry-run/--json`; `plugin.digest` in the manifest. `new`/`update` untouched (7.4) | `kwik5-CLI` | L | 7.2 |
| 7.4 | **done** — `kwik new`'s module step and `kwik update` call `lib.install` natively (no prompt for `new`; `update` asks unless `--yes`); `update` gained `--tag/--force/--no-skins`; `doctor` warns on a digest change. The `--installer script` fallback was later removed (Q5) | `kwik5-CLI` | M | 7.3 |
| 7.5 | **done** — native `check` (YAML subset, schema, canvas from `build.settings`/`--size`, bounds/out-of-bounds → exit 3) + `new` running the **CLI-bundled** `share/create_layered_psd.py` via `python3` (`--script` overrides); `share/` embed + `kwik.resource.read`; `doctor` checks the interpreter + packages (warn) | `kwik5-CLI` | M | — |
| 7.6 | **done** — tests landed with each slice: `host/archive_test.go`, `kwik.fs.sha256` host tests, `kwik.resource.read` test, `test/go/{font,install,resource}_test.go` (stub release API + httptest font server + in-test `.tgz`), `test/internal/{font,install,psd}/` (24+ offline specs; the `psd new` python test is guarded). Full suite green + a live `psd new` and `font fetch` run | `kwik5-CLI` | M | 7.1–7.5 |
| 7.U | **Upstream (optional)** — retire the B1/B2 workarounds in `update_kwik.sh`/`.bat` once the native installer lands; done — the scripts are gone, which is what let the CLI drop `--installer` | `$TPL` | S | 7.4 |

Order: **7.1 and 7.2 are independent** (land in parallel); 7.3 → 7.4 is the installer chain; 7.5 is
independent; 7.6 last. All CLI-side except the optional 7.U. Branch: `feat/utilities`.

## Branch plan (GitButler)

Virtual branches should follow **coherent, mergeable change slices**, not CLI command names. A
command is a good boundary only when it is genuinely self-contained (`kwik asset`, `kwik record`);
shared code (`lua/lib/scene.lua`, `lua/lib/classes.lua`, `lua/lib/action.lua`) and the repo-wide
test suite (`kwik test` scans every spec, and `zz_consistency_spec` re-checks the whole book)
couple the nouns, so a branch per command would just stack at the lib layer and buy no isolation.

| Branch | ROADMAP tasks | Stacking / notes |
|---|---|---|
| `fix/action-catalog` | 0.1 | **independent**, land first; correctness fix |
| `feat/help-syntax` | 0.2 + 0.3 | stacks on the fix (shares the catalog reader) |
| `feat/crud-completion` | 1.1 + 1.2 | one stack; remove then rename share the scene editor |
| `feat/asset` | 2.1–2.5 | own stack; fixture-gated |
| `feat/record` | 3.0–3.3 | own stack; the plugin routes (3.1) are already at `a1b1485` |
| `feat/nested-layers` | 4.1 + 4.2 | own stack; **4.1 done** (the nesting is additive, so no scene-model rework is left for 4.2) |
| `chore/polish` | 5 | fillers, any time |
| `feat/editor` | 6.A.2–A.5 | own stack; the plugin `controller/api.lua` (6.A.1) is a separate plugin branch, like 2.U/3.1 |
| `feat/utilities` | 7.1–7.6 | own stack; CLI-only (the optional 7.U is a template branch) |

The plugin repo (`~/GitHub/kwik5-plugin`) mirrors it: one branch for the template fixes
(#24–#26, #29), one for the recording server routes, and one for the editor controller
(`controller/api.lua`, 6.A.1).

Rules:

- **One stack per dependency chain, one branch per reviewable slice.** Stack only where files or
  tests are shared; independent features get their own stack.
- **Keep the spec/doc commits on the branch of the code they describe** (the §24 pattern). Docs
  land with the feature, not separately.
- **Land `feat/class-generation-and-e2e` first.** It holds all the code today (27 commits), so any
  new branch is forced to stack on it; pushing/landing it makes `fix/action-catalog` genuinely
  independent.
- **Do not retroactively shatter the 27 commits** unless a reviewer asks: the stack interleaves
  `docs`/`feat`/`test`, and a rename committed as one change has produced GitButler bookkeeping
  that only a delete-only + add-only pair keeps consistent.
- **Keep few applied stacks** (2–3). With more than one applied stack, `but commit` needs an
  explicit `-b`, and uncommitted changes are auto-assigned by last-touched file. `but pull`
  rebases *every* applied branch, so a long-lived forest multiplies conflict surface — land slices
  promptly.

Commands: `but commit -b <branch>` (creates it), `but move <child> --above <parent>` to stack,
`but move <branch> --unstack` to tear off, `but pr new <branch>` (stack top: `but pr new <top> -t`).

## Dependency graph

```
0.1 catalog fix ──► 0.2 help §24
        └─────────► 0.3 class↔command check

1.1 page/book remove ──► 1.2 rename        (independent of plugin)

#24/#25/#26 fixed ───► 2.3 link/unlink ──► 2.4 sync/--asset ──► 2.5 tests
#29 (plugin, open) ──┘                    (2.1/2.2 need no plugin)
2.1 show ──► 2.2 list/check ──────────────┘

3.0 record spec (SPEC §25, done) ──► 3.1 plugin routes ──► 3.2 kwik record ──► 3.3 e2e --record
                          (parallel with Phase 2)

4.1 nested layers ──► 4.2 get/diff recursion + command diff
        (move before 2.3 if harness fidelity is the priority)

6.A.2 extract ops ──► 6.A.3 editor controller + command ──► 6.A.4 headless JSONL ──► 6.A.5 tests
        (the CLI half (A.2–A.5) is offline + stub-testable, no plugin release needed)
6.A.1 plugin controller/api.lua ──► 6.B.1 panel adopts it (6.B.2 live preview dropped, D12)
        (depends on the §22 HTTP infra: kwik interact/screenshot, and SPEC_interaction_endpoint.md §9)

7.1 font catalog ──► kwik font            (independent)
7.2 archive.extract ──► 7.3 kwik install ──► 7.4 new/update wiring ──► 7.U template cleanup
7.5 kwik psd (check native, new wraps python)   (independent; D-K)
7.1–7.5 ──► 7.6 tests
```

## Repo boundaries

Two repos, two branches:

- **`kwik5-CLI`** (this repo) — the Go host, the Lua CLI, the specs and the reference fixture.
  Every `kwik <command>` behaviour lives here.
- **`~/GitHub/kwik5-plugin`** (sibling repo) — the Solar2D plugin: the templates the CLI renders
  (`resources/template/…`) and the Simulator's HTTP server (`kwik/server/…`). The CLI never edits
  this repo; at runtime it reads the plugin installed *inside a project*
  (`<project>/Solar2D/lua_modules/kwiksher/…`).

Plugin-repo tasks: **2.U** (#24–#26, #29), **3.1** (recording routes), **6.A.1** (the editor
`controller/api.lua`), **7.U** (the optional `update_kwik` retirement in the template repo), and the
Kwik editor's asset-panel work in `HANDOFF-asset.md` §6.2 (the in-Simulator editor, not
`kwik editor`) — a separate branch, batched (Phase −1). The CLI-side tasks (2.1–2.5, 3.2–3.3,
6.A.2–A.5, 7.1–7.6) are here and depend on a plugin being *installed*, not on editing the plugin
repo.

## Decisions needed

1. **Nested layers before or after asset `link`?** Resolved: after 2.x. **4.1 is done** (SPEC.md
   §26); the nesting is additive, so the asset/library commands kept working.
2. **Release the plugin fixes (#24–#26/#29) first, or keep the fixture's hand-workarounds and gate
   `link`?** The fixture is valid either way; gating is safer during a release freeze.
3. **Q19** (SPEC §20.5 — may the CLI rewrite an exported `<page>.lua`?) gates **1.1**
   (`page remove`) and all of **1.2** (rename); weigh it against the exporter/editor overwrite risk
   (SPEC §20.4).
4. **Q26** (SPEC §21.6 — which other component kinds name a layer?) gates **1.2** and **4.1**;
   enumerate the kinds before rename. — **answered for 1.2**: groups (`members`) and joints
   (`bodyA`/`bodyB`) do, timers and variables do not, and a command names a layer's
   `<layer>_<class>` animation key; the file-level evidence is in SPEC §21.6.

`kwik editor` (`docs/EDITOR.md` §10) has its own sign-off list; the ones that affect 6.A itself are
the live-write scope (D3) and `model.lua` ownership while a Simulator serves. The panel questions
gate **Phase 6.B** only:

5. **Editor panel priority** — is the in-Simulator Solar2D Lua panel (Phase B) wanted soon, or is
   headless enough for CLI/CI users? Default: Phase A first, B deferred.
6. **Live preview** — resolved 2026-10-02: **no in-panel preview**; a scene/router update needs a
   Simulator reload (D12). The panel seam (B.1) is done; B.2 is dropped.
7. **Persistence** — auto-save every edit to disk, or an explicit "save" action?
8. **Undo/redo** — track history in the editor, or rely on git/manual revert?
9. **Multi-user** — how are concurrent edits to the same project reconciled?
10. **Read-only mode** — should `kwik editor --read-only` (preview only) be supported?

Resolved, no longer blocking: the `kwik record` route surface — `HANDOFF-recording.md` §10 is
answered in **SPEC §25.9** (flat frames, both `--seconds`/`--frames`, remote deferred, the e2e
output path, and `--stop` + a `status` route).

## Phase 8 — `kwik icon` (medium; independent of the plugin and the Simulator)

**Done (2026-10-04)**: SPEC §29 is the contract, `docs/ICONS.md` the detail. Ports (and completes)
the template's `Photoshop/icon/` sample set — the last asset family the CLI did not produce — from
one source image, with the PSD as an editable source of truth. Verified on
`~/workspace/kwik/biscuit-comes-home` (Biscuit's artwork, generated and installed into `Solar2D/`).

| # | Task | Files | Effort | Depends on |
|---|---|---|---|---|
| 8.1 | **done** — **catalog + plan + manifest** — `list`, `--dry-run`, and native `check` go green here, no Python yet | `lua/lib/icons.lua`, `lua/commands/icon.lua`, `lua/cli.lua` | M (0.5–1d) | — |
| 8.2 | **done** — **`kwik.image.info` gains `alpha`** so the App Store opacity rule is native | `host/imageinfo.go`, `test/go/image_test.go` | S (0.25d) | — |
| 8.3 | **done** — **`share/create_icons.py`** — `new`/`render`/`inspect`: the reserved-layer master writer, LANCZOS + area-premultiplied resize, masks per output, `.ico` via Pillow, `.icns` via `iconutil` | `share/create_icons.py` | L (1d) | 8.1 |
| 8.4 | **done** — **`new`/`render` wiring** — python3 invocation via `kwik.resource.read`, post-generation native verification, `--no-psd`/`--psd-only` | `lua/commands/icon.lua`, `lua/commands/doctor.lua`, `lua/commands/help.lua`, `README.md` | M (0.5d) | 8.2, 8.3 |
| 8.5 | **done** — **`install`** — the `Solar2D/` copy table, byte compare + `--force`, the `values.xml` colour patch | `lua/lib/icon_install.lua` | M (0.5d) | 8.1 |
| 8.6 | **done** — **tests** — catalog invariants, offline specs (`list`/`--dry-run`/`check`/`install`), and a Python-gated real-generation round trip incl. `inspect` on the master | `test/go/icons_test.go`, `test/internal/icon/` | M (0.5–1d) | 8.1–8.5 |

Why last and why separate: it needs no plugin, no Simulator and no network, so it landed while the
plugin release and the editor-controller decisions (below) are still open. Q35–Q40 in
`docs/ICONS.md` §8 are answered; all but Q37 (adopting a foreign PSD's layer names) are implemented.

## Phase 9 — the optional toolchain (`kwik setup`, doctor's probes)

**Done (2026-11-24)**: SPEC §30 is the contract; the site-facing wording is
`kwik5-siteground/docs/guides/01-install.md` and the rules are `media-requirements.md` REX.3c /
REX.3a. `doctor` reports the four tools beside the command each gates (read-only), and `setup` asks
about each one it did not find.

| # | Task | Files | Effort | Depends on |
| 9.1 | **done** — **catalog + probes** — ffmpeg (`-encoders` for theora, RVC.3b), ffprobe, python3 + packages (`~/.kwik/venv` preferred), iconutil (darwin); `shell.which_path` | `lua/lib/toolchain.lua`, `lua/lib/shell.lua` | M | — |
| 9.2 | **done** — **`doctor`** — one row per tool in the existing python3/iconutil block, plus `tools[]` in `--json`; missing/wrong is a warn | `lua/commands/doctor.lua` | S | 9.1 |
| 9.3 | **done** — **`kwik setup`** — per-tool questions, `install` only where no privileges are needed, printed block where root is required, `--tools=install\|print\|skip`, `--print-install`, `KWIK_NO_DOWNLOADS=1` | `lua/commands/setup.lua`, `lua/cli.lua`, `lua/commands/help.lua` | M | 9.1 |
| 9.4 | **done** — **docs** — README section, SPEC §30, `docs/UTILITIES.md` §7, HANDOFF/ROADMAP | `README.md`, `SPEC.md`, `docs/` | S | 9.3 |
| 9.5 | **done** — **tests** — injected probes per platform, the pinned block text, the exec-vs-print plans, the command surface | `test/go/toolchain_test.go`, `test/internal/setup/` | M | 9.1–9.3 |

Independent of the plugin and the Simulator, like Phase 8 — which is why it landed next.

## Next action

**Nothing CLI-side.** Phases 0–9 are done and landed (see the status note at the top of this
document): §19–§21 CRUD, §22 `interact`/`request`/`screenshot`, §23 `asset`, §24 syntax help,
**Nothing CLI-side.** Phases 0–9 are done and landed (see the status note at the top of
this document): §19–§21 CRUD, §22 `interact`/`request`/`screenshot`, §23 `asset`, §24 syntax help,
§25 `record`, §26 nested layers, §27 `font`/`install`/`psd`, and `kwik editor` (6.A.2–A.6 + B.1).
The one spec'd but unbuilt CLI flag is **`asset … --copy`** (SPEC §23.3, Q34). The optional
`layer add --target` filler in Phase 5 is also open, but it is convenience only.

What remains is **not** CLI code:

1. **Cut a plugin release** — ISSUES **#1**: the template's release workflow still does not build
   `kwik5-plugin.tgz` (releases are hand-uploaded; #23 makes a re-uploaded asset invisible to an
   old digest).
2. **The editor controller's plugin half** — `~/GitHub/kwik5-plugin` `feat/editor-controller`
   (`6be1b66`, `controller/api.lua` + the panel seam) is unmerged and absent from the released
   tarball. Decide whether to land and ship it. The panel's `Test/helper.lua` migration stays open
   by decision (the controller is a separate, better path, not a replacement).
3. **The asset-panel plugin spec** — `kwik5-plugin/kwik/editor/asset/SPEC.md` §5.2/§5.7/§4.2–4.3/
   §6.4/§7.1–7.2 (merge-not-regenerate, `assetModelWrite = false`, trash-on-unlink, `check`,
   `sync`) is specified, not implemented (`HANDOFF-asset.md` §6.2).
4. **Deferred real-Simulator checks** (HANDOFF §8.3) — the interaction-endpoint harness on the
   nested `button` page (T3/T4/T7/T14) and a full `kwik test test/e2e --record`.
5. **Upstream template housekeeping** — ISSUES #17–#20.

See `HANDOFF.md` §7–§8 for the authoritative current list.
