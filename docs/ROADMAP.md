# Roadmap — implementation order for the pending work

A sequencing plan across the features that are specified but not built. Read `HANDOFF.md` first
for repo state; the per-feature detail lives in `HANDOFF-asset.md` (SPEC §23) and
`HANDOFF-recording.md` (no spec yet), and the newly written SPEC §24 (syntax help). Paths are
relative to the repository root unless they start with `docs/`; this document lives in `docs/`.

**Status: plan (2026-09-30).** Nothing here is started except where noted. Order is by
**dependency × risk**: read-only/validation work first (cheap, touches no generated files), then
the fixture-gated feature, then the plugin-dependent add-on, then structural scene work.

---

## Phase −1 — settle the working tree

The plan assumes a clean base.

- `test/reference-books/` exists on disk (**105 files**) but git shows **12 staged deletions** for
  it. It is the acceptance gate for all of `kwik asset` — verify the index before Phase 2. Looks
  like a GitButler `gitbutler/workspace` quirk, not a real delete.
- SPEC §23 (asset), SPEC §24 (help) and the README updates are **uncommitted**. Commit the docs
  before the code that implements them, so each feature's spec lands with it.
- **No spec exists yet for `kwik record`** — only `HANDOFF-recording.md`. Per `HANDOFF.md`'s
  discipline (docs first), write SPEC §5/§22 lines + the `help.lua` line before its code.
- Upstream plugin work (#24–#26, #29, the recording routes) shares one release channel; batch it
  into **one** plugin branch, because re-tagging an asset under the same tag is a known pain
  (`ISSUES.md` #23).

## Phase 0 — correctness + the syntax-help surface (small, unblocks the agent use case)

| # | Task | Files | Effort | Depends on |
|---|---|---|---|---|
| 0.1 | **Repoint the action catalog** to `resources/template/commands/model.lua`; regression test (`animation.playRandom` accepted, `animation.playAll` rejected) | `lua/lib/action.lua`, `test/go/action_test.go` / spec | S (0.5d) | — |
| 0.2 | **§24 syntax help** — `help commands` / `command <c.v>` / `classes` / `class <n>`, `--json`; export `classes.defaults` | `lua/commands/help.lua`, `lua/lib/classes.lua`, `lua/cli.lua`, `test/internal/help/` | M (1–1.5d) | 0.1 (shared reader) |
| 0.3 | **Class ↔ actionCommand check** — `M.actions.onTap` must name a page command whose module and model exist; add to `layer add`/`get` + interaction spec | `lua/lib/classes.lua`, `lua/commands/layer.lua` | S (0.5–1d) | 0.1 |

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
| 2.1 | `lua/lib/asset.lua` (Lua-literal `model.lua` reader) + **`asset show`** | fixture | M (1–1.5d) |
| 2.2 | **`asset list`** (scan rules) + **`asset check`** (read-only report, exit 3) — first green run on `test/reference-books` | 2.1 | M (1.5–2d) |
| 2.3 | `model.lua` writer + **`asset link`/`unlink`** + scene attach | 2.2, upstream #24–#26/#29 | L (2d) |
| 2.4 | **`asset sync`** (+ `--prune`) and **`--asset`** on `layer add`/`set` | 2.3 | M (1.5d) |
| 2.5 | `test/internal/asset/` + golden `show --json` | 2.2–2.4 | M (1.5d) |
| 2.U | Upstream: single-line template fixes #24–#26, `layerMod` #29 | — | S (1d, plugin) |

Key ordering fact: **2.1/2.2 do not need the upstream fixes** and give immediate value
(`check` green on the fixture). **2.3 cannot be trusted for `video_png`/`sprite`/`sync` until
#24–#26/#29 land** — do 2.U before 2.3, or ship 2.1/2.2 and gate 2.3.

## Phase 3 — `kwik record` (medium; parallelizable with Phase 2)

Different files (plugin `kwik/server/` vs `lua/lib/asset.lua`), so this is a **parallel track**,
not a serial one.

| # | Task | Repo | Effort |
|---|---|---|---|
| 3.0 | SPEC §5/§22 + README + `help.lua` line (docs first) | CLI | S (0.5d) |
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

- `ISSUES #3` — exit codes 4 and 5 are documented but never raised.
- `--json` / `--yes` gaps in the README's "not implemented yet" list.
- `page add --layer` should report the import (`source = "exporter"`) like `layer add`.
- Give the test runner a deterministic order (sort lunatest suites; `zz_consistency_spec` becomes a
  guarantee, not a convention).
- `layer add --target <layer>` for a class that animates another layer; decide whether `--action`
  grows into a general `--property key=value`.
- Answer **Q19** (may the CLI rewrite an exported scene?) and **Q26** (which other component kinds
  name a layer).

## Dependency graph

```
0.1 catalog fix ──► 0.2 help §24
        └─────────► 0.3 class↔command check

1.1 page/book remove ──► 1.2 rename        (independent of plugin)

2.U plugin #24–#29 ──► 2.3 link/unlink ──► 2.4 sync/--asset ──► 2.5 tests
2.1 show ──► 2.2 list/check ──────────────┘        (2.1/2.2 need no plugin)

3.0 record spec ──► 3.1 plugin routes ──► 3.2 kwik record ──► 3.3 e2e --record
                          (parallel with Phase 2)

4.1 nested layers ──► 4.2 get/diff recursion + command diff
        (move before 2.3 if harness fidelity is the priority)
```

## Decisions needed

1. **Nested layers before or after asset `link`?** Before = no scene-model rework later; after =
   asset ships sooner. Default: after 2.2, before 2.3.
2. **Release the plugin fixes (#24–#26/#29) first, or keep the fixture's hand-workarounds and gate
   `link`?** The fixture is valid either way; gating is safer during a release freeze.
3. **Does `kwik record` need a `--stop`/status route** (`HANDOFF-recording.md` §10) — affects the
   route surface in 3.1.

## Next action

**0.1** (half a day, fixes a real bug), then **0.2** (the SPEC §24 help).
