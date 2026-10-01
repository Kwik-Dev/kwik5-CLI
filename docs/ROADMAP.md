# Roadmap — implementation order for the pending work

A sequencing plan across the features that are specified but not built. Read `HANDOFF.md` first
for repo state; the per-feature detail lives in `HANDOFF-asset.md` (SPEC §23) and
`HANDOFF-recording.md` (design note; the contract is SPEC §25), and the newly written SPEC §24
(syntax help). Paths are relative to the repository root unless they start with `docs/`; this
document lives in `docs/`.

**Status: plan (2026-09-30).** Nothing here is started except where noted. Order is by
**dependency × risk**: read-only/validation work first (cheap, touches no generated files), then
the fixture-gated feature, then the plugin-dependent add-on, then structural scene work.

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
| 0.1 | **Repoint the action catalog** to `resources/template/commands/model.lua`; regression test (`animation.playRandom` accepted, `animation.playAll` rejected) | `lua/lib/action.lua`, `test/go/action_test.go` / spec | S (0.5d) | — |
| 0.2 | **§24 syntax help** — `help commands` / `command <c.v>` / `classes` / `class <n>`, `--json`; export `classes.defaults` | `lua/commands/help.lua`, `lua/lib/classes.lua`, `lua/cli.lua`, `test/internal/help/` | M (1–1.5d) | 0.1 (shared reader) |
| 0.3 | **done** — **Class ↔ actionCommand check** — `M.actions.onTap` must name a page command whose module and model exist; checked by `layer add` (exit 3, `--json` `warnings` for the empty case), reported by `layer get`, and enforced when `book new` / `page add` copy a class (unknown command = exit 3, module/model not written yet = warning) (committed on `feat/help-syntax`) | `lua/lib/classes.lua`, `lua/lib/binding.lua`, `lua/commands/layer.lua`, `lua/lib/scaffold.lua`, `test/internal/layer/action_spec.lua`, `test/internal/layer/copy_action_spec.lua` | S (0.5–1d) | 0.1 |

Why first: 0.1 is a **live silent bug** (`command add` rejects real verbs and accepts
`animation.playAll`, which renders an empty action); 0.2 is the point of SPEC §24 and is
read-only; 0.3 reuses the same catalog and catches the bug class that cost the last debugging
round.

## Phase 1 — finish the documented CRUD family (medium, plugin-independent)

| # | Task | Files | Effort |
|---|---|---|---|
| 1.1 | `page remove`, `book remove` (§20.3, all-or-nothing across scene + `index.lua`, no `.bak`) | `lua/commands/{page,book}.lua`, `lua/lib/scene.lua` | M (1–1.5d) |
| 1.2 | `book`/`page`/`layer rename` (§21, including the exporter/editor gaps it fixes) | `lua/commands/*`, rename helper | L (2–3d) |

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
| 2.U | Upstream: single-line template fixes #24–#26, `layerMod` #29 | — | S (1d, plugin) |

Key ordering fact: **2.1/2.2 do not need the upstream fixes** and give immediate value
(`check` green on the fixture). **2.3 cannot be trusted for `video_png`/`sprite`/`sync` until
#24–#26/#29 land** — do 2.U before 2.3, or ship 2.1/2.2 and gate 2.3.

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
| 3.1 | `recordingManager.lua` routes + capture loop | plugin | M (1–1.5d) |
| 3.2 | `kwik record` + ffmpeg assembly + exit codes | CLI | L (1.5–2d) |
| 3.3 | `kwik test test/e2e --record` + `--record-hold` | CLI | M (1d) |

Batch 3.1 with 2.U in one plugin session.

## Phase 4 — structural scene work (high value, touches core)

| # | Task | Files | Effort |
|---|---|---|---|
| 4.1 | **Nested layers** — scene model, `layer add --parent`, `layer get`/`diff` recursion, `target = "readMe/en"` | `lua/lib/scene.lua`, `lua/commands/layer.lua` | L (3–4d) |
| 4.2 | `layer get`/`diff` other-side class discovery + `--summary`; `command diff --against` | `lua/commands/{layer,command}.lua` | M (1.5d) |

Why late: it rewrites the scene reader that Phases 1–2 depend on. If the priority is
**endpoint-harness fidelity** rather than breadth, move 4.1 up to right after Phase 0 — it is the
only structural gap the harness still reports. Default: after 2.2, before 2.3, so asset `link`
builds on the final scene model.

## Phase 5 — polish (fillers, any time)

- `docs/ISSUES.md` **#3** — exit codes 4 and 5 are documented but never raised.
- `docs/ISSUES.md` **#4/#8** (`--json` for `new`/`doctor`/`update`), **#7** (`--yes`), **#8/#15**
  (`--force`/`--no-skins` for `update`) — the README "not implemented yet" list.
- `page add --layer` should report the import (`source = "exporter"`) like `layer add`.
- Give the test runner a deterministic order (sort lunatest suites; `zz_consistency_spec` becomes a
  guarantee, not a convention).
- `layer add --target <layer>` for a class that animates another layer; decide whether `--action`
  grows into a general `--property key=value`.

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
| `feat/record` | 3.0–3.3 | own stack; also needs the plugin branch below |
| `feat/nested-layers` | 4.1 + 4.2 | own stack; before `asset link` if harness fidelity leads |
| `chore/polish` | 5 | fillers, any time |

The plugin repo (`~/GitHub/kwik5-plugin`) mirrors it: one branch for the template fixes
(#24–#26, #29) and one for the recording server routes.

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

2.U plugin #24–#29 ──► 2.3 link/unlink ──► 2.4 sync/--asset ──► 2.5 tests
2.1 show ──► 2.2 list/check ──────────────┘        (2.1/2.2 need no plugin)

3.0 record spec (SPEC §25, done) ──► 3.1 plugin routes ──► 3.2 kwik record ──► 3.3 e2e --record
                          (parallel with Phase 2)

4.1 nested layers ──► 4.2 get/diff recursion + command diff
        (move before 2.3 if harness fidelity is the priority)
```

## Repo boundaries

Two repos, two branches:

- **`kwik5-CLI`** (this repo) — the Go host, the Lua CLI, the specs and the reference fixture.
  Every `kwik <command>` behaviour lives here.
- **`~/GitHub/kwik5-plugin`** (sibling repo) — the Solar2D plugin: the templates the CLI renders
  (`resources/template/…`) and the Simulator's HTTP server (`kwik/server/…`). The CLI never edits
  this repo; at runtime it reads the plugin installed *inside a project*
  (`<project>/Solar2D/lua_modules/kwiksher/…`).

Plugin-repo tasks: **2.U** (#24–#26, #29), **3.1** (recording routes), and the editor-side work in
`HANDOFF-asset.md` §6.2 — a separate branch, batched (Phase −1). The CLI-side tasks (2.1–2.5,
3.2–3.3) are here and depend on a plugin being *installed*, not on editing the plugin repo.

## Decisions needed

1. **Nested layers before or after asset `link`?** Before = no scene-model rework later; after =
   asset ships sooner. Default: after 2.2, before 2.3.
2. **Release the plugin fixes (#24–#26/#29) first, or keep the fixture's hand-workarounds and gate
   `link`?** The fixture is valid either way; gating is safer during a release freeze.
3. **Q19** (SPEC §20.5 — may the CLI rewrite an exported `<page>.lua`?) gates **1.1**
   (`page remove`) and all of **1.2** (rename); weigh it against the exporter/editor overwrite risk
   (SPEC §20.4).
4. **Q26** (SPEC §21.6 — which other component kinds name a layer?) gates **1.2** and **4.1**;
   enumerate the kinds before rename.

Resolved, no longer blocking: the `kwik record` route surface — `HANDOFF-recording.md` §10 is
answered in **SPEC §25.9** (flat frames, both `--seconds`/`--frames`, remote deferred, the e2e
output path, and `--stop` + a `status` route).

## Next action

**Phase 2 is done** — `list`/`show`/`check`, `link`/`unlink` (layer classes and the page-level
`--class audio`), `sync` (+`--prune`) and `--asset` on `layer add`/`set` are implemented on
`feat/asset`, with the golden fixture green. Next: **Phase 3** (`kwik record`, plugin routes already
at `a1b1485`) or **Phase 4** (nested layers, which rewrites `lua/lib/scene.lua`) — plus landing the
open PRs #16/#17 and pushing `feat/asset`.
