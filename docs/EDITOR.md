# kwik editor — the editor controller and `kwik editor`

**Status**: **Implemented** (ROADMAP Phase 6, landed 2026-10-03) — 6.A.1–A.6 and 6.B.1 are done;
6.B.2 was dropped. This document is kept as the design record. Originally written 2026-10-01,
revised after a source review of the first draft; the first draft
was written against a server model that does not exist and is superseded by this document; §9 lists
what was wrong and the evidence. **Appendix A** is the editor control surface taken from the
plugin's own `Solar2D/Test/` suite; **Appendix B** is the `helper.lua` critique that drives the
controller interface in §4.

**Scope**: ROADMAP Phase 6 — a first-class **editor controller** (the command layer for editor
operations), the `kwik editor` command, and a headless JSON protocol. The in-Simulator panel already
exists in the plugin (`kwik/editor/`, 216 Lua files) and is a client of the same contract, not part
of this repo. There is **no IDE-integration phase** (VS Code / Sublime / Nova were dropped).

**Depends on** (all already exist):
- offline project I/O — `lua/lib/scene.lua`, `lua/lib/layer.lua`, `lua/lib/classes.lua`,
  `lua/lib/binding.lua`, `lua/lib/asset.lua`, and the `kwik layer`/`command`/`asset` verbs
  (SPEC §19/§20/§23)
- the live endpoint — `POST /api/interaction/{dispatch,sequence}` and `GET /api/screenshot`
  (`kwik/server/controller/interactionManager.lua`, `kwik/server/index.lua:220`), which
  `kwik interact`/`kwik screenshot` already wrap (SPEC §22)
- the plugin's editor-table contract — `kwik/server/SPEC_interaction_endpoint.md` §9

---

## 1. Decisions

Each decision is a default this design commits to; the ones marked **sign-off** may change the
spec and are listed again in §10.

| # | Decision | Why |
|---|---|---|
| **D1** | **Offline-first.** `kwik editor` inspects and edits the project with **no Simulator**. Only `select`/`right-click`/`interact`/`screenshot` are live. | Every read/write already exists offline; `interact list` already "reads the project, not the server" (SPEC §22.2). Without this, the CI use case does not exist. |
| **D2** | **One contract, two implementations.** The controller interface (§4) is implemented in this repo (offline, `lua/lib/editor_controller.lua`) and in the plugin (live, injected editor objects). Same command names, args, returns, errors. | The CLI cannot call into the Simulator except over HTTP; the plugin cannot require CLI Lua. A shared *contract* is the only honest "one surface". |
| **D3** | **The CLI is the single writer of project source files in 6.A.** No new live write route is added; the panel keeps its own save path (plugin). | The only working write endpoint is `POST /api/layout` (SPEC_server §5.6); `POST …/<layer>/<class>` dies on an undefined `getTool` (§9, C4) and `DELETE` performs reads (§9, C5). Repairing the plugin write path is larger than Phase 6.A. |
| **D4** | **Canonical address is the scene path target** `{book, page, layer, class}`, where `layer` is `parent/child` (SPEC §26.3). The editor row's bare child name is an accepted *input alias* only. | Three spellings compete today (scene path, `obj.layer`, `currentLayer`); Appendix B.8. |
| **D5** | **Commands are `noun verb`**, closed and enumerable, mapped 1:1 onto existing CLI verbs. No second writer. | `layer set` in the editor and `kwik layer set` must be the same code (the first draft's unbacked claim). |
| **D6** | **Results return values; failures raise** `{kwikError=true, code, message, hint}` and map to SPEC §13 exit codes. Zero `print`; diagnostics travel in `warnings`. | The repo's existing failure convention (AGENTS.md); makes the layer assertable. |
| **D7** | **Headless protocol is JSON Lines with a mandatory `id` echo**: `{"id":N,"ok":bool,"cmd":…,"data":…,"warnings":[…],"error":{code,message,hint}}`. A line that cannot be parsed answers `{"id":null,"ok":false,…}`. Live bodies are passed through unchanged. | A command stream that cannot be correlated is not a protocol (first draft C14); pass-through avoids a third JSON dialect (G7). |
| **D8** | **Navigate reuses the interaction endpoint**: `select` = `POST /api/interaction/dispatch` with `channel="select"` (and `alt`/`control`/`rightClick`), the `EDITOR_TABLES` table, and the ordering preconditions in `SPEC_interaction_endpoint.md` §9. `kwik editor select` wraps `kwik interact send`. | It is already specified, implemented and test-covered (T12–T15); an `/api/editor/select` alias would be a second surface. |
| **D9** | **`screenshot` reports a file path**, never inlined base64. | The server buffers whole payloads (SPEC_server defect 13); `kwik screenshot` already writes a fixed path. |
| **D10** | **The panel calls the plugin controller module directly**, in-process. It does not HTTP to itself. | The working pattern: `doPost` calls `interactionManager.handlePost(...)` directly. |
| **D11** | **`kwik editor` live operations require `env.props.httpServer = true`** and fail with exit 4 + the existing hint when it is not. SPEC §22.8 **Q30** is resolved: `kwik run --http-server` sets it (SPEC §8). | The template ships `false`; `kwik interact`/`screenshot` already print this hint. |
| **D12** | **No live preview.** The panel does not re-render the scene; a scene/router update needs a Simulator reload. (Resolved 2026-10-02: a scene preview is not needed, and `showView` reuses the cached `context.Router` scene plus Lua's `package.loaded`, so an in-panel preview would be a no-op without a scene rebuild.) | A real preview needs the page's generated scene rebuilt and its Router entry replaced — more risk than the value; the Simulator is the preview. |
| **D13** | **`select` addresses a row in any editor table, including the action tables.** The address grows `action`, plus a **row selector** `index` for an action's commands (`--command` is withdrawn: an actionCommand has no name, only a position — §4.10), and `--class` as a row *filter* for `layerTable`. The verb stays `select`: it drives the row's own selection path, never a `showPropsTable`-style writer. `--asset` either gets a real route or is refused; it is not left to match `--layer` by name. | Selection is the only writer of `actionCommandPropsStore` (`action/controller/selectActionCommand.lua:86`), and the props table is its side effect. A direct `show` verb would be a second writer, and would let the CLI open a panel the UI cannot open. §4.10 |
| **D14** | **The action panel's `commandView` and `commandbox` are selectable row tables**, addressed with a required `--table` and a `--class` that names a **command** class, in one of two modes (`--new` for the create flow). `--index` is a `commandbox`-only row selector. A select here prepares editor state and never persists it. | Both surfaces are on screen in both flows and both hardcode `isNew = true`, so the mode has to be explicit (the `--command` lesson, §4.10). Persistence stays with Save, which keeps D3 intact. §4.11 |
| **D15** | **The three selector bars are selectable tables**, addressed with `--tab` (the tab's label, its store or its command) and `--table assetsSelector|componentSelector|pageSelector`. Selecting a tab runs what its own handler runs — `selector:onClick(true, store)` for a bar whose tabs open a store, the `editor.selector.<command>` event for one whose tabs dispatch. | A tab is not a row of the table it opens, so no `--asset`/`--class` spelling reaches it: `assetTable` is *empty* until a tab has been selected (`SPEC §9.0`), which made the table unaddressable from a cold page. The stimulus is synthesised because `row:tap` is attached by `selector:show()` only, so a closed bar would answer "no tap method" for a tab the reader can see. §4.12 |

---

## 2. Architecture and ownership

```
        ┌───────────────────────── kwik editor (CLI) ─────────────────────────┐
        │  lua/commands/editor.lua   argv, flags, exit codes, log.*           │
        │  lua/lib/editor_session.lua  headless JSONL loop, id echo, --out    │
        └───────────────┬─────────────────────────────────────────────────────┘
                        │ one call per command: {noun, verb, target, args, flags}
        ┌───────────────▼─────────────────────────────────────────────────────┐
        │  lua/lib/editor_controller.lua   the command layer (offline)        │
        │   • inspect/edit → lua/lib/{<noun>_ops.lua}  (extracted operation)  │
        │   • live → lua/lib/http.lua → the running Simulator                 │
        └───────────────┬──────────────────────────────┬──────────────────────┘
             project files (single writer)       HTTP 127.0.0.1:9090
                                                 │
        ┌────────────────────────────────────────▼────────────────────────────┐
        │  plugin: kwik/editor/controller/api.lua   the same contract, live    │
        │   injected ctx = {selectors, UI, bookTable, pageTable, layerTable}   │
        │   used by: the panel, runTest, and the HTTP routes                   │
        └──────────────────────────────────────────────────────────────────────┘
```

| Concern | Owner | Notes |
|---|---|---|
| argv/flags/exit codes/`log.*` | `lua/commands/editor.lua` | repo rule (AGENTS.md) |
| command validation, session state, response shaping, `id` echo, stop-on-error | `lua/lib/editor_session.lua` | pure Lua; unit-testable through `newLuaState` (`test/go/`) |
| command dispatch, addressing, results/errors | `lua/lib/editor_controller.lua` | **the deliverable** |
| offline read/write of scene/layers/classes/commands/assets | `lua/lib/<noun>_ops.lua`, extracted from `lua/commands/{layer,command,asset}.lua` | the verbs stay the single source of truth (§5) |
| live select/screenshot/interact | `lua/lib/http.lua` via the interaction + screenshot routes | already wrapped by `kwik interact`/`screenshot` |
| stdin loop | gopher-lua `io` | no new host primitive (SPEC §4.1 is sufficient) |
| panel + tables + save path | plugin `kwik/editor/` | unchanged by 6.A; see §10 Q2 |
| Go host | nothing | §4.1 is sufficient |

---

## 3. Why a controller at all (the `helper.lua` problem)

The only existing command layer is `Solar2D/Test/helper.lua`, and it is not a layer:

1. **Module-global context set by a separate `init`** (`helper.lua:5-31`). Production code calls it
   mid-session (`kwik/editor/index.lua:396`) and **nils `UI`/`selectors`**.
2. **A global leak**: `audioTable = props.audioTable` (`helper.lua:30`) is not a local, and is read
   as a global at `helper.lua:256`.
3. **A copy-paste bug**: `selectTimer` selects from `groupTable` (`helper.lua:299-301`).
4. **`selectBook` does not select** (`helper.lua:329-339`) — it only returns the row.
5. **Silent no-ops**: `_selectComponent`, `clickProp`, `setProp`, `clickButton` return nothing on a
   miss; a typo is a green test.
6. **Timing is part of the API**: `selectIcon` defers 500 ms and can raise a blocking alert;
   `clickIcon` defers 1000 ms and returns nothing.
7. **Matching is by display text** (`obj.text == name`) while the server matches `obj.layer` — the
   exact trap behind the empty-`props` defect.
8. **`print` is the only feedback**, with no level and no way to silence.

The full critique is Appendix B; the interface in §4 exists to make each of these impossible.

---

## 4. The editor controller (contract)

### 4.1 Entry point

Every operation is a plain **command table**, and every entry point funnels into one call:

```lua
local Editor = require("lib.editor_controller")
local ed = Editor.attach(ctx)          -- ctx = { project = root, live = { url, timeout } | nil }
local result = ed:dispatch{ noun = "layer", verb = "set",
                            target = { book = "B", page = "p", layer = "readMe/en" },
                            args = { width = 200 }, flags = { dryRun = true } }
```

`dispatch` returns a `result` or raises. Convenience methods (`ed:state()`, `ed:get(t)`,
`ed:set(t, args)`, `ed:select(t)`, …) are thin sugar over `dispatch`; the protocol and the CLI both
use `dispatch`, so there is one code path.

### 4.2 Invariants (the contract)

1. **Context is injected.** No module globals, no `init`-then-hope. `attach(ctx)` returns an
   independent instance; `ctx.project` is absolute.
2. **Structural addressing.** Targets are matched by `book`/`page`/`layer`/`class`, **never** by a
   rendered label. A display label may be accepted as an input alias and is normalized once (§4.3).
3. **A result or a raise.** No function returns `nil` to mean "not found". Misses raise
   `{kwikError=true, code, message, hint}`; `find` is the one *ask* and returns `value | nil, err`.
4. **No `print`.** Human output is the caller's job (`commands/editor.lua`). Diagnostics are
   returned as `warnings` — the shape `interactionManager` already uses.
5. **No fixed timers.** The two genuinely asynchronous live operations return an `await` handle
   (§4.6); offline operations are synchronous.
6. **Idempotent writes.** Re-running an identical `set`/`add`/`link` is a no-op with
   `changed = false` (the same rule `asset link` already uses).
7. **`--dry-run` is honoured everywhere** a write is planned: the result reports what would change
   and writes nothing.
8. **One writer.** Editing goes through the extracted `<noun>_ops` used by the CLI verbs (§5).

### 4.3 Addressing

```lua
target = { book = "B", page = "p", layer = "readMe/en", class = "button" }
```

- `layer` is the **scene path** (`parent/child`, SPEC §26.3) — canonical.
- Input aliases accepted and normalized: a bare child (`en`) resolves against the page's scene;
  the editor row label (`├ en`) is stripped. `currentLayer` from the endpoint is **never** used as
  an address (it is bare for a nested layer and full for its class — `SPEC_interaction_endpoint.md`
  §9.3).
- Any target field may be omitted to mean "the current selection" in a live session; offline, a
  missing `book`/`page` resolves the project default (`lib.scaffold.resolve_book`, `env.book/page`).

### 4.4 Results and errors

```lua
result = {
  ok = true, cmd = "layer.set",
  changed = true,                 -- false for a no-op / dry-run
  target = { ... },               -- the normalized target
  data = { ... },                 -- command-specific (see §4.7)
  warnings = { "…" },             -- never fatal
}
```

Failures raise the repo's structured error and the CLI maps it to SPEC §13:

| code | meaning here |
|---|---|
| 1 | usage: unknown noun/verb, missing argument, bad flag |
| 3 | conflict / miss: unknown book, page, layer, class, or command; file already exists without `--force` |
| 4 | live server unreachable, or a non-JSON / non-2xx live response |
| 9 | not a kwik project |
| 10 | a CLI bug (unexpected Lua error) — never used for a user error |

There is no code 5/6/7/8 in this command. A malformed *command* is 1; a malformed *response* is 4.

### 4.5 Async

Only the live adapter is asynchronous:

- `ed:select(target)` / `select-book` / `select-page` / `click` / `rightClick` → returns a handle
  that the caller passes to `ed:await(handle[, timeout])`.
- The live adapter must honour the interaction endpoint's ordering preconditions
  (`SPEC_interaction_endpoint.md` §9.6): a cold editor serves an empty table; `select` on a page
  needs a prior page switch.
- `--timeout <s>` bounds `await`; a timeout is exit 4 with the request's `warnings` in `hint`.

Offline operations never return a handle and never sleep.

### 4.6 The interface

```lua
-- lifecycle
Editor.attach(ctx)                 -> editor          -- ctx: {project, live?, timeout?}
ed:close()                         -> nil             -- releases the live session, if any

-- inspect (offline; data-returning)
ed:state()                         -> result          -- books, pages, current selection
ed:list(noun, target)              -> result          -- "book"|"page"|"layer"|"command"|"asset"
ed:get(target, opts)               -> result          -- one layer/class/asset, with files/actions/props

-- edit (offline; the CLI verbs)
ed:add(target, args)               -> result
ed:set(target, args)               -> result
ed:remove(target, args)            -> result

-- live (server required)
ed:select(target, opts)            -> handle          -- channel select|alt|control
ed:rightClick(target, opts)        -> handle
ed:interact(payload)               -> result          -- raw /api/interaction/dispatch passthrough
ed:screenshot(opts)                -> result          -- {path = ".kwik/logs/screenshot.png"}
ed:await(handle)                   -> result

-- escape hatch
ed:dispatch(cmd)                   -> result          -- {noun, verb, target, args, flags}
ed:find(target)                    -> result | nil, err  -- the one non-raising ask
ed:close()                         -> nil             -- releases the live session, if any
```

Notes: `get` resolves a layer, a class (the `--summary` values) or, for an asset, the **whole
`model.lua`** (`asset show`) — there is no per-asset reader in the CLI yet, so an asset address
selects the model, not one entry. `find` is the non-raising form of `get`: it returns
the dispatch result, or `nil` plus `{code, message}` when the layer/class/command is not there.
A missing address field on a row that needs one is a usage error (exit 1), never a nil
concatenation.

### 4.7 Command catalog (closed)

Each row maps to existing code; nothing here is a new writer. `offline` = no Simulator;
`live` = server required.

| `noun verb` | family | backing code |
|---|---|---|
| `state` | inspect | `lib/scene`, `lib/project`, `lib/scaffold` |
| `book list` / `page list` | inspect | `lib/scaffold` (`list_pages`, `books`) |
| `layer list` / `layer get` / `layer diff` | inspect | `lib/layer_ops.lua` |
| `class get` | inspect | `layer get --class` + `--summary` (`lib/layer_ops`) |
| `command list` / `command diff` | inspect | `lib/command_ops.lua` (the CLI has no `command get`; `command list` names them and `diff` compares the files) |
| `asset list` / `asset show` / `asset check` | inspect | `lib/asset` + the `asset show/check` reports |
| `layer add` / `layer set` / `layer remove` | edit | `lib/layer_ops.lua` |
| `class set` | edit | `layer set --class`'s `M.properties` writer |
| `command add` / `command set` / `command remove` | edit | `lib/command_ops.lua` |
| `asset link` / `asset unlink` / `asset sync` | edit | `lib/asset_ops.lua`, incl. `model.lua` |
| `select` / `select-book` / `select-page` | live | `POST /api/interaction/dispatch` (`SPEC_interaction_endpoint.md` §9); any editor table, incl. `actionTable`/`actionCommandTable` — D13, §4.10 |
| `right-click` | live | same, `channel="rightClick"` |
| `interact` | live | same, raw payload / sequence |
| `screenshot` | live | `GET /api/screenshot` |
| `quit` | protocol | `editor_session` only |

Deliberately **not** in the catalog: app/file dialogs, `openEditor`, shape drag/rotate/scale via
the UI, and anything that only exists as a rendered widget. Those stay panel-only (documented in
§10 Q3). D13 does not reopen this: selecting an action row is a *selection*, and the props table
that appears is the row's own side effect — the CLI never constructs or populates a widget itself.

### 4.8 `helper.lua` → controller mapping (the replacement)

| old helper | controller |
|---|---|
| `helper.init(props)` + globals | `Editor.attach(ctx)` — instance, no globals |
| `selectLayer(name[,class])` | `ed:select{layer=…, class=…}` (normalized path) |
| `selectBook(name)` (find only) | `ed:select-book(…)` (actually selects) |
| `selectPage(name)` | `ed:select-page(…)` |
| `select{Group,Timer,Variable,Audio,Asset,Component}` | `ed:select{layer=…, table="groupTable"|…}` |
| `selectActionCommand(class, name)` | `ed:select{command=name}` / `ed:get{command=…}` |
| `setProp(objs, name, value)` | `ed:set(target, {[key]=value})` — fires the real change path |
| `clickButton(ctx, name)` | the named verb (`ed:save()`, `ed:add(…)`, …), never a button label |
| `clickIcon(…, tool)` / `selectIcon` | `ed:select-tool{class=…}` (await) |
| `clickProp` / `clickObj` / `singelClick` | `ed:select` / `ed:rightClick` |
| `hasObj` / `getObj` / `getObjs` / `getEntries` / `getPage` | `ed:find(target)` / `ed:get(...)` |
| `await`-by-sleep (`timer.performWithDelay`) | `ed:await(handle)` |
| `print` diagnostics | `result.warnings` |

Rules the mapping enforces: **no `obj.text` matching**, **no silent miss**, **no `print`**,
**no bare sleep**, **no module state**. The mapping is the *design intent*; the `Test/helper.lua`
migration itself is **out of scope by decision** (see the note after the table).

The **shipped** plugin `api.lua` (A.1) implements the **selection rows only** — `select*`,
`selectBook`, `selectPage`, `rightClick`, `interact`, `sequence`, `get`/`find`, `screenshot`. The
write/`setProp`/`clickButton`/`clickIcon`/`selectTool` rows above have **no** api method: they write
or drive rendered widgets, which D3/§4.7 keep panel-only.

**Decision (2026-10-02): the `Solar2D/Test` suite and its `helper.lua` are preserved as-is.** Every
test case in `kwik5-sample-books/Solar2D/Test` keeps the original helper; the table above is *not* a
migration plan. `kwik editor`'s controller is a **separate, better path** to the same operations
(one engine, structural addressing, result-or-raise) — the Test suite continues to run on its own
path, and the plugin no longer depends on `test.helper` at runtime.

### 4.9 The two implementations

- **This repo** — `lua/lib/editor_controller.lua`, offline + HTTP live. Testable with
  `newLuaState` and the reference fixture (`test/reference-books`) exactly as
  `test/internal/asset/` does.
- **The plugin** — `kwik/editor/controller/api.lua`, the same contract over the injected editor
  objects. It is a plain module (`attach(ctx)` + methods), so it is testable inside the Simulator
  without the UI, the way `interactionManager`'s pure functions are. `runTest` and the panel adopt
  it; `helper.lua` is reduced to a thin adapter or deleted.

### 4.10 Selecting inside the editor tables (D13)

The live `select` verb takes the same `{book, page, layer, class}` address (§4.3) plus one new
address field, `action`, and one **row selector**, `index`, and resolves one **row** in the table
named by `--table`:

```lua
ed:select{ action = "autoPlay" }                      -- the action row (actionTable)
ed:select{ action = "autoPlay", index = 1 }           -- command 1 of that action -> props table
ed:select{ table = "layerTable", class = "canvas" }   -- layer row filtered by class
```

`action` is an addition, not an existing field: `address()` (`editor_controller.lua:358`) parses only
`{book, page, layer, class, command, asset}`, and the action row's own address is `target.action`
(`actionTableListener.lua:43`).

**There is no `--command` selector, and this is the whole point of the section.** An earlier draft
of D13 added one, on the assumption that an actionCommand row could be named. It cannot:

- the rows of `actionCommandTable` are built from the **currently selected action** —
  `actionCommandTable.lua:96-100` loops `fooValue.actions` and sets `obj.index = i`, where
  `fooValue` is what `selectAction` put in `actionCommandStore` (`controller/selectAction.lua:21`);
- the row's identity is therefore its **position**, and the controller is dispatched with
  `index = obj.index, commandClass = self.actions[obj.index]`
  (`actionCommandTableListener.lua:44-48`) — no name lookup anywhere;
- the string the row displays (`page.autoPlay`) is the *command class*, not an identifier: an action
  whose `actions` array holds six commands (`Replacement/video` in `kwik5-sample-actions`) can hold
  the same class more than once.

So the row is addressed `{action, index}`. `command` stays an address field for the **offline**
verbs that already use it (`command add|set|diff`); `select` does not take it.

Three rules, and only these three:

1. **The verb is always `select`.** There is no `show-props`, no `show-table`, no `open` verb. The
   actionCommandProps table is a side effect of selecting an actionCommand
   (`action/controller/selectActionCommand.lua:86` sets `actionCommandPropsStore`, whose listener
   renders `actionCommandPropsTable`); exposing the table directly would create a second writer
   and let the CLI reach a panel state the UI cannot.
2. **`--class` is a filter, not a second address.** `layer` still names the row when both are given.
   With `--class` alone the row must be unique on the page; an ambiguous match is refused with the
   candidate names, the same rule `layer_alias` already applies to nested layers (§10 Q4). Note that
   the server today treats class as a *drill-down* — `findRow` resolves the layer, then
   `findClassRow` (`interactionManager.lua:134`) walks `row.classEntries` for it — so class-alone
   is a CLI-side change, not a protocol one: resolve the unique row first, then send `{layer, class}`
   as it does now. The uniqueness check is a snapshot of the scene files on disk, so a class added in
   the panel and not yet saved defeats it; the endpoint still re-verifies both halves, so a stale read
   degrades to exit 3 — except when a *saved* sibling is selected while the user meant an unsaved one.
3. **The row's own method is called, not its event.** The plugin resolves the table and calls the
   row's selection handler — `actionTableListener:selectHandler` (`actionTableListener.lua:31`),
   `actionCommandTableListener` (`:44`) — never a synthesized `touch`/`mouse` event. This is the
   rule §4.2.2 already sets for labels, applied to rows.
4. **An actionCommand is a two-step resolution, in one request.** `actionCommandTable` is rebuilt
   from whatever action is selected, so `{action, index}` cannot be resolved in one lookup the way
   a layer name can: the endpoint has to run `editor.action.selectAction` (decode
   `App.<book>.commands.<page>.<action>`, publish it to `actionCommandStore`) and *then*
   `editor.action.selectActionCommand{index, commandClass}`. Both controllers exist and both are
   already dispatched from real listeners (`actionTableListener.lua:66-75`, `commandboxListener`,
   `actionCommandTableListener`); the endpoint composes them, it does not add a writer. A request
   carrying `index` against an action with fewer rows is a miss (exit 3), not a clamp.

**What works today, and what only looks like it does.** The live path is not uniformly built; the
matrix below is the state of `kwik editor select` at D13 time, and any row of it that changes is a
deliberate amendment, not an implementation detail. The rows marked **①** are the ones the CLI half
changed when it landed (`select_row` in `lua/lib/editor_controller.lua`, the table list in
`lua/lib/editor_tables.lua`):

| address | CLI parses | `select` accepts it | server resolves it | usable today |
|---|---|---|---|---|
| `--layer` | yes | yes — one of five address kinds, no longer the only one (①) | `findRow` → `findObj` / `matchRow` | yes |
| `--class` | yes | alone: resolved to the one `layerTable` row, refused with its candidates when ambiguous or absent (①); with `--layer`: that row's filter | `findClassRow` drill-down | yes (①) |
| `--asset` | yes | yes — sent as the row key **and** as `payload.asset` (①) | `matchRow` compares `row.asset.name` | yes (①) |
| `--action` | yes | resolves to `actionTable`, then **refused**: exit 4 + `kwik5-plugin#45` (①) | no | no — the #45 gap |
| `--action … --index N` | planned | resolves to `actionCommandTable`, then **refused**: exit 4 + `kwik5-plugin#45` | no — needs the two-step resolution (rule 4) | no — the #45 gap |
| `--command` | **withdrawn** — an actionCommand has no name; see above | — | — | — |
| `--table actionTable` | CLI believes it is legal | refused before the request (①) | **rejected**: not in the endpoint's list | no — the #45 gap |
| two addresses at once | — | usage error, unless `--table` names one of their tables (①) | — | — |

**The asset row is an accident, and must stop being one.** `assetTable` *is* whitelisted
(`interactionManager.lua:39`) and `matchRow` has asset-aware matching (`:120`, `row.asset and
(row.asset.name == layer or row.text == layer)`), so this happens to work:

```bash
kwik editor select --layer <asset-name> --table assetTable   # works, undocumented
```

It works because the asset name lands in `layer` and `matchRow` compares it against
`row.asset.name` — two independent decisions agreeing by coincidence. `address()` parsed `asset`
and `dispatch_body` never sent it, so `--asset` was dead weight. **Resolved 2026-12-09: `--asset`
got the real route** (the first of the two options): it resolves to `assetTable`, travels as the
row's key *and* as `payload.asset`, and the `--layer <asset-name> --table assetTable` spelling above
stays working as the same request written with the row key alone.

**Prerequisite, and it is a plugin change.** The live transport resolves its target table from a
closed list, `kwik/server/controller/interactionManager.lua:36-44`, which today holds
`layerTable`, `bookTable`, `pageTable`, `assetTable`, `variableTable`, `timerTable`, `groupTable` —
the action tables are absent, so `resolveTarget` answers `unknown table: actionTable`. Until that
list grows, D13's action rows are **specified but not runnable**, and `kwik editor select --action`
must fail loudly (exit 4, the D11 hint shape) rather than silently no-op. That `--command` was the
verb in this paragraph until §4.10 was corrected: the flag the implementation must refuse is
`--action` (and `--action --index`), because the command row is reached through its action. The same
list also had to
lose the drift against the CLI's own copy, which accepted `actionTable`, `commandbox` and
`actionCommandPropsTable`: it is one list now, `lua/lib/editor_tables.lua`, which records the seven
the plugin serves (`interactionManager.lua:36-44`) apart from the four D13 tables and is the only
table list the CLI has (`commands/interact` reads it too).

Two further plugin defects gate the result even once selection works, and both are tracked in
`kwik5-plugin` (#45, #43): `actionTable` is passed as a **nil global** at
`kwik/editor/index.lua:273` (Appendix C9), and a selected `actionCommand` can render an **empty**
props table when `selectActionCommand.lua:80` fails to map the stored `params` — which is the state
that produced the empty `page.autoPlay` panel this section exists to make reproducible.

### 4.11 The action panel's two editing surfaces (D14)

Besides the row tables in §4.10, the action panel has two surfaces that are **not** rows of an
action: `commandView` (the command-class palette) and `commandbox` (the per-class entry box). Both
are on screen in **two modes**, and `select` addresses an entry in either:

```bash
# mode 1 — an action is selected
kwik editor select --table commandView --class page.autoPlay
kwik editor select --table commandbox  --class page.autoPlay --index 1

# mode 2 — a new action is being built
kwik editor select --new --table commandView --class page.autoPlay
```

**Addressing.** `--table` is **required** for these two, and `--class` names the **command class**
(`page.autoPlay`), not the component class `layerTable`'s `--class` names in §4.10. The two share a
word and not a namespace, which is exactly why `--table` cannot be optional here: without it,
`--class button` would be ambiguous between "the layer whose class is `button`" and "the command
class `button`". `--index` (1-based) picks an entry inside that class in `commandbox`; it is
meaningless for `commandView`, whose rows **are** classes, and is refused there.

**Mode.** `--new` is the second mode, and it is not decoration: both surfaces' handlers hardcode
`isNew = true` (`commandboxListener.lua:63-92`, `controller/index.lua:48-60`), so a row tap means
*insert this class here*. A flagless `select` whose meaning flips between "reveal" (`actionTable`)
and "begin inserting" (`commandbox`) is the semantic drift that cost us the withdrawn `--command`
(§4.10). Without `--new`, the row is still selected — the flag records which flow the operator is
in, and lets a later change to either handler stop being a silent behaviour change.

**A miss, never a no-op.** `commandbox` builds rows only `if model`, and the existing-row branch
passes `nil` (`controller/selectActionCommand.lua:71`), so in mode 1 the box is on screen with an
**empty list**. An `--index` against it is exit 3, naming the class and the empty box — not a
successful request that did nothing.

**It never persists.** Selecting prepares editor state. The model reaches disk only when a human
presses **Save** (`actionCommand/save.lua`). This keeps D3 intact: the CLI may prepare an edit and
may never commit one. If a future change makes a `select` on these tables write, it violates D3
rather than extending D14.

| address | CLI parses | `select` accepts it | endpoint resolves it | usable today |
|---|---|---|---|---|
| `--table commandView --class C` | yes | yes | **no** — not in `EDITOR_TABLES`, no accessor | no — `kwik5-plugin#47` |
| `--table commandbox --class C --index N` | yes | yes | **no** — same | no — `kwik5-plugin#47` |
| either, without `--table` | `--class` alone is §4.10's layer filter | — | — | refused: ambiguous |
| `--index` with `commandView` | — | refused | — | usage error |

`commandbox` is recorded in `lua/lib/editor_tables.lua` as `by_design` today, with the hint *"select
the actionCommand row instead"*. D14 replaces that entry: it is a row table now, refused with
`kwik5-plugin#47` until the endpoint serves it. `actionCommandPropsTable` stays `by_design` — it is
the panel D14's selections eventually fill, not something you select.

### 4.12 The selector bars (D15)

Three bars switch which table a panel is showing, and none of their rows is an item:

| `--table` | bar (`harness.selectors`) | tabs |
|---|---|---|
| `assetsSelector` (default) | `assetsSelector` | Audio, Particles, Sprite, SyncText, Video |
| `componentSelector` | `componentSelector` | Layer, Audio, Group, Timer, Var, Joint |
| `pageSelector` | `projectPageSelector` | book, page, `main.lua` |

```bash
kwik editor select --tab Audio                        # the Asset View's Audio tab
kwik editor select --table componentSelector --tab Layer
kwik editor select --tab selectVideoAsset              # the tab's command works too
```

**Why `--tab` and not `--asset`.** The Asset View's tabs are how `assetTable` gets rows at all —
`SPEC_interaction_endpoint.md` §9.0 records it as *"empty unless assets are read for the page"* —
so before D15 a cold page had no way to fill the table it wanted to address.

**Addressing.** A tab answers to three names, tried in this order: its **label** (`Audio`, what a
reader sees), its **store** (`audios`, the nanostore it opens) and its **command**
(`selectVideoAsset`, the event it dispatches). A miss lists the bar's tabs, so a typo is a
diagnosis rather than a silent no-op. `--table` is optional and defaults to `assetsSelector`; it is
the only address that names more than one table, so any of the three bars is accepted beside it.

**What a select does.** For a bar whose tabs carry a `store` — all three do, except `empty` and
`main.lua` on the page bar — the endpoint calls `selector:show()` and then
`selector:onClick(true, store)`, which is the pair the widget's own handler calls. For a tab with
only a `command` it dispatches `editor.selector.<command>` with `show = true`. Nothing is written:
`changed` stays `false`, because a selection prepares editor state and Save persists it (D3).

The stimulus is synthesised rather than driven through the widget because `row:tap` is attached by
`selector:show()` and removed by `selector:hide()` (`selectorBase.lua`), so a bar nobody has opened
has no row method to call — the endpoint would answer *"row has neither a touch nor a tap method"*
for a tab the reader can see. `pickTab` returns the calls, not the widget, which is §4.10 rule 3's
requirement for a row with no method of its own.

**Precondition.** A bar's tabs exist once the editor panel has been created for the page
(`selectors:create`), exactly as `layerTable` has no rows before then. Until it is, the answer is
`assetsSelector has no tabs (the panel has not created it yet)` — exit 3, not a silent no-op.

---

## 5. Extract the operation cores (so "one writer" is true)

The first draft claimed editor edits equal CLI edits; that is impossible while the operations live
inside `M.run(ctx)` and only `print`. The design requires **extracting the data-returning core** of
each verb:

```
lua/commands/layer.lua    → lua/lib/layer_ops.lua     list/get/diff/add/set/remove
lua/commands/command.lua  → lua/lib/command_ops.lua   list/add/set/remove/diff
lua/commands/asset.lua    → lua/lib/asset_ops.lua     list/show/check/link/unlink/sync
```

- Each `*_ops` function takes **`(root, opts)`** and returns a **report table or raises**.
  `opts` carries the already-parsed values (including the target's `book`/`page`/`layer`/`class`);
  the ops never touch `lib.args` or a `ctx`, so the controller can call them from JSON without
  rebuilding argv. *(`layer_ops.lua`, `command_ops.lua` and `asset_ops.lua` are the implemented
  reference; A.2's three slices — 2026-10-01.)*
- `commands/<noun>.lua` becomes argv + presentation + exit codes, unchanged externally.
- `editor_controller` and the headless protocol call the same `*_ops`.
- Existing `--json` outputs are preserved **byte-for-byte**; the extraction is a refactor, and the
  Go golden tests (`test/go/{layer,command,asset}_golden_test.go`, `test/go/asset_test.go`, the
  `--json` specs) are the guardrail. Two deviations are accepted:
  1. **error precedence when two inputs are invalid** (e.g. a bad `--x` *and* an unknown book): the
     usage error now wins, so the exit code is 1 instead of 3. Every such path still fails non-zero
     and `--json` is untouched.
  2. **`asset link|unlink --dry-run --json`** no longer prints the `would write …` plan lines before
     the document; stdout is the JSON only. This matches the ISSUES #4/#8 convention that `--json`
     puts nothing but the document on stdout (the exit code and the document are unchanged).

---

## 6. `kwik editor`

```
kwik editor                       open the panel in the running Simulator (live; see D11)
kwik editor <noun> [<verb>] …     run one editor command offline (or live for select/screenshot)
kwik editor --headless            read a JSONL command stream from stdin, write JSONL to stdout
```

| flag | meaning |
|---|---|
| `--project <path>` | project root (default `.`); required for offline commands |
| `--url <base>` | server base for live commands; default `http://127.0.0.1:9090` (matching `interact`/`screenshot`) |
| `--headless` | JSONL session; implies `--json` output on stdout |
| `--book <b>` / `--page <p>` | initial selection / default target (both: the session selects them, then they are defaults) |
| `--out <file>` | tee the headless request+response log to a file |
| `--timeout <s>` | bound live `await` and HTTP requests |
| `--dry-run` | plan writes; nothing is written (`changed` still reported) |
| `--json` | machine-readable single-command output |

Bare `kwik editor` with no `--headless` and a reachable server shows the panel; without a server it
exits 4 with the `httpServer = true` hint. Offline commands never need the server.

---

## 7. Headless protocol

One JSON object per line on stdin, one per line on stdout. **`id` is mandatory and echoed.**

```jsonc
// request
{"id":1,"cmd":"state"}
{"id":2,"cmd":"layer.set","book":"B","page":"p","layer":"readMe/en","args":{"width":200},"dryRun":true}
{"id":3,"cmd":"select","layer":"rect_0","table":"layerTable"}
{"id":4,"cmd":"screenshot"}
{"id":5,"cmd":"quit"}

// response
{"id":1,"ok":true,"cmd":"state","data":{…},"warnings":[]}
{"id":2,"ok":true,"cmd":"layer.set","changed":false,"target":{…},"data":{…},"warnings":[]}
{"id":3,"ok":false,"cmd":"select","error":{"code":4,"message":"…","hint":"…"}}
{"id":null,"ok":false,"error":{"code":1,"message":"unparsable command","hint":"one JSON object per line"}}
```

- Unknown `cmd` → `code 1`. A miss/conflict → `3`. A live failure → `4`.
- `cmd` is `"<noun>[.<verb>]"` (`"state"`, `"layer.set"`, `"select"`, `"quit"`).
- `data` for a live command is the **endpoint body passed through** (plus a normalized `target`),
  so the protocol never invents a third dialect.
- Default is **stop-on-error**: the first `ok:false` ends the stream and the process exits with
  that code. `--continue` keeps reading and exits with the first error's code (or 0).
- `quit` always answers `{"id":N,"ok":true,"cmd":"quit"}` and exits 0, even mid-stream.

Exit codes: 0 all-ok; otherwise the code of the first failure (SPEC §13). An unparsable line is
exit 1 even under `--continue`.

---

## 8. Live transport

| need | route | notes |
|---|---|---|
| initialize a page (cold editor has empty tables) | `GET /<book>` then `GET /<book>/<page>` | `doGet.lua`; ordering precondition, `SPEC_interaction_endpoint.md` §9.6 |
| select / right-click / alt / control | `POST /api/interaction/dispatch` | `channel`, `table` ∈ `EDITOR_TABLES`, `layer`, `class`; the `editorState`/`appEvents`/`sceneEvents`/`warnings` response is passed through |
| sequence | `POST /api/interaction/sequence` | ordered list, same bodies |
| screenshot | `GET /api/screenshot` | PNG bytes → `kwik screenshot`'s fixed path |
| health probe | `GET /health` | map "endpoint absent" to exit 4 with a version hint |

Failure surfaces to handle (the first draft collapsed them into one false one):

1. **literal `null` body** — a route that returned nothing (`kwik/server/index.lua`), most often the
   page not initialized: treat as exit 3 with "initialize the page first".
2. **`{success=false,error=<string>}`** — the only error shape the server emits
   (`interactionManager`, `helper.handleApiLayoutPost`): map to exit 3 (or 1 for a bad request).
3. **non-JSON / non-2xx** — exit 4.
4. **deferred response** — `interactionManager` answers later from a `timer`; hold the socket and
   honour `--timeout`.

`screenshot` keeps the codes of the verb it mirrors (`kwik screenshot`): a non-PNG body is **3**
(the route answered, the capture failed) and an unreachable server is **4** — see `LIVE["screenshot"]`.

Not used by `kwik editor`: `POST /hprint` (unauthenticated `loadstring`), `POST /api/layout`, and
`POST /<book>/<page>/<layer>/<class>` (broken, §9 C4). The write verbs are offline (D3).

---

## 9. Corrections to the first draft (review evidence)

| # | First draft said | Reality (evidence) |
|---|---|---|
| C1 | default URL `http://localhost:8080` | the server binds **9090**; both existing clients use `http://127.0.0.1:9090` (`lua/commands/interact.lua:25`, `lua/commands/screenshot.lua:20`; `kwik/server/index.lua` `pegasus:new{port='9090'}`) |
| C2 | "ask the Simulator to show the panel at `<url>/editor?…`" | no `/editor` route; `GET /editor` is treated as a **book name** (`kwik/server/doGet.lua:63-66`). The panel is in-process (`kwik/editor/index.lua:375`) |
| C3 | "all endpoints return 200 with `success:false` + `errors:[…]`" | the router writes the literal `null` for a handler that returns nothing; the real shape is `{success=false,error=<string>}`; `errors:[…]` is invented |
| C4 | `POST …/<layer>/<class>` updates a class | it calls `harness.UI.editor:getTool(...)` (`kwik/server/doPost.lua:103`), **defined nowhere** (the editor has `getClassModule`, `kwik/editor/index.lua:86`); the request dies on a nil call |
| C5 | `DELETE …/<layer>` deletes | `doDelete.lua` is a stale copy of the read path (`SPEC_server.md` §8.9: "despite the name, it performs reads") |
| C6 | route list omitted `/api/interaction/*`, `/hprint`, statics | `POST /api/interaction/{dispatch,sequence}` is the editor-table surface; `/hprint` is unauthenticated `loadstring`; `GET /webEditor/*`, `/static/*`, `/saved/*` are served before routing |
| C7 | layer detail example with `x/y/width/height/props` | the route returns literal `null` until the page is initialized, and `props` is empty even then (page-prefix mismatch, `SPEC_server.md` §5.3.1) |
| C8 | "the Test suite is the executable specification" | one suite runs per Simulator run (`Test/index.lua:12-16`); many tests are `xtest_`-disabled; `GET /unittest` is fire-and-forget behind a 500 ms timer and returns `null` |
| C9 | "the same five objects" | the 5th (`actionTable`) is a nil global (`kwik/editor/index.lua:273`) three suites work around |
| C10 | "endpoints call existing CLI functions under the hood" | impossible: the Simulator cannot invoke the `kwik` binary; §5's extraction is what makes the equality real |
| C11 | Example 3 asserts `jq .properties.blink.duration` | `layer get --json` has no such field; property values appear only under `--summary` as textual `summaries[].summary.properties[]` |
| C12 | error table (3 = project/page, 1 = "missing --url", 10 = malformed response) | contradicts SPEC §13 and SPEC §22.4 (malformed response = 4; malformed command = 1) |
| C13 | both "extend the existing routes" and a new `editorController` | the new document commits to D8 + §5 |
| C14 | "responses are not matched to requests" | no `id` field was defined; D7 makes the echo mandatory |
| C15 | Appendix A.6 counts / A.5 inventory | counts are tree-wide (they include `xtest_` bodies and `SPEC_interaction_test.md`); A.5 omitted `kwik/editor/scripts/commands.lua`, the save path every editor write goes through (`toolLayerManager.lua:161`) |

---

## 10. Open questions (sign-off)

**All settled.** 6.A shipped on the defaults below (ROADMAP Phase 6, landed 2026-10-03); the
questions that remain gate **Phase 6.B** (the plugin panel) only.

| # | Question | Resolution |
|---|---|---|
| 1 | Live write route scope (D3) | **Offline writes only in 6.A.** Repairing the plugin's `POST …/<class>` path (`getTool` → `getClassModule`, the `propsTable` page prefix) is a separate plugin task; `lib/editor_controller.lua` writes project source itself |
| 2 | `model.lua` ownership during a live session | **The CLI is the writer** (D3). The plugin stops writing it: `env.props.assetModelWrite = false` in the reference book's `main.lua` documents the contract (`kwik/editor/asset/SPEC.md` §5.7). The panel-side arbitration is plugin work |
| 3 | `--book`/`--page`/`--out` semantics | **Confirmed**: `--book`/`--page` select at session start and are then the defaults; `--out` tees the request+response log (`lua/commands/editor.lua`) |
| 4 | Nested-layer alias | **Bare editor row name accepted** as an input alias (`en`), resolved to the scene path via `layer_alias`; an ambiguous alias is refused (D4) |
| 5 | `kwik editor` vs the existing verbs | **Confirmed**: `kwik editor` is a controller entry point, not a replacement; `interact`/`layer`/`command`/`asset` stay the documented verbs and `kwik editor` dispatches to their extracted `*_ops` cores |
| 6 | `GET /unittest` in scope? | **Out of scope for 6.A** — the headless protocol is the acceptance gate |
| 7 | SPEC §22.8 Q30 | **Resolved**: `kwik run --http-server` sets `env.props.httpServer = true` (SPEC §8) |

What is still open is the **plugin half**: the panel's `Test/helper.lua` migration (a separate,
better path, not a replacement — B.1 note) and whether `feat/editor-controller` is merged and
shipped at all.

---

## 11. Tasks (ROADMAP Phase 6)

The complete test contract is **`docs/EDITOR-TESTING.md`** (task A.6): layer map, fixtures, harness,
coverage matrix, determinism rules, and the definition of done.

| # | task | repo | notes |
|---|---|---|---|
| A.1 | **done** — `kwik/editor/controller/api.lua` (plugin branch `feat/editor-controller`): the §4 contract as an adapter over `interactionManager`'s exported `dispatch`/`sequence` (one engine); no new route, no `getTool` repair, no `Test/` edit. Panel adoption is B. | plugin | verified on the real Simulator |
| A.2 | **done** — `lua/lib/{layer,command,asset}_ops.lua` extraction; `commands/<noun>.lua` became wrappers (27 `--json` goldens pin the bytes) | kwik5-CLI | the "one writer" precondition; `--json` unchanged |
| A.3 | **done** — **Controller core (offline)** — `lua/lib/editor_controller.lua` (`attach`/`dispatch`, target normalization, the ops routing, the result/raise contract) + unit specs | kwik5-CLI | no HTTP, no argv |
| A.4 | **done** — **Live adapter** — `select`/`right-click`/`interact`/`screenshot`/`await` via `lib/http`; the four live failure surfaces mapped; stub-server tests | kwik5-CLI | |
| A.5 | **done** — **`kwik editor` + headless JSONL** — `lua/commands/editor.lua` + `lua/lib/editor_session.lua`; registered in `cli.lua`/`help.lua`/README | kwik5-CLI | |
| A.6 | **done** — **Test framework + complete test spec** — `docs/EDITOR-TESTING.md` implemented (harness + L0–L4 matrix, invariants, equality, protocol, live stub) | kwik5-CLI | no live Simulator; network-free |
| B.1 | **done (seam)** — one `api.lua` instance built in `didShow`, exposed via `editor.api`/`kwikGlobal.editorApi`/`props.api`/`harness.api`, released+closed on destroy (Simulator-verified). Panel selector commands untouched; `Test/helper.lua` migration is cross-repo and open. | plugin | verified on the real Simulator |
| B.2 | Live preview — **dropped by decision** (D12): no in-panel preview; a scene/router change needs a Simulator reload | plugin | — |

---

## Appendix A — the editor control surface (evidence from `Solar2D/Test/`)

The panel exists (`~/GitHub/kwik5-plugin/kwik/editor/`, 216 `.lua` files) and is built by
`kwik/editor/index.lua`. Both consumers receive the **same objects**:

```lua
{ selectors = ..., UI = ..., bookTable = ..., pageTable = ..., layerTable = ... }
-- runTest additionally passes actionTable (a nil global today — §9 C9)
```

- `editor/index.lua:runTest(UI)` → `require("Test.index").run(props)` — the `Solar2D/Test/` suite.
- `editor/index.lua:runServer(UI)` → `kwik/server/index.lua M.run(params)` — the HTTP server.

The server is a thin adapter over these objects; §4's contract normalizes what they express.

### A.1 Command registry — `kwik/editor/index.lua` `M.commands`

`selectApp`, `selectBook`, `selectPage`, `selectLayer`, `selectPageIcons`, `lockPage`,
`selectTool`, `selectAudio`, `selectGroup`, `selectTimer`, `selectVariable`, `selectJoint`
(dispatched as `editor.selector.<name>`). Stores: `bookStore`, `pageStore`, `layerStore`,
`layerClassFilterStore`, `layerJsonStore`, `propsStore`, `actionStore`, `actionCommandStore`,
`assetStore`, `labelStore`, `actionCommandPropsStore`, `groupLayersStore`.

### A.2 Selector widgets — `kwik/editor/parts/selectors.lua`

- **`projectPageSelector`** (`openProject`): `selectBook`→`bookTable`, `selectPage`→`pageTable`,
  `selectPageIcons`, `empty`.
- **`componentSelector`** (`toolLayer`; `selectLayerFilter` + `propsTable` + `propsButtons`):
  `selectLayer`→`layerTable` (filter), `selectAudio`→`audioTable`, `selectGroup`→`groupTable`,
  `selectTimer`→`timerTable`, `selectVariable`→`variableTable`, `selectJoint`→`jointTable`.
- **`assetsSelector`** (`toolAssets`): `selectAudioAsset`→`audios`, `selectPaticlesAsset`→`particles`,
  `selectSpriteAsset`→`sprites`, `selectSyncTextAsset`→`syncs`, `selectVideoAsset`→`videos`.

### A.3 Tool registry — `kwik/editor/model.lua`

| group | tools |
|---|---|
| `layer` | Properties, Lang, addCode |
| `replacement` | Counter, DynamicText, InputText, Map, Mask, Multiplier, Particles, Sprite, Sync, Text, Vector, Video, Web |
| `animation` | Linear, Blink, Bounce, Pulse, Rotation, Tremble, Switch, Filter, Path |
| `interaction` | Button, Canvas, Drag, Pinch, Parallax, Scroll, Spin, Shake, Swipe |
| `physics` | Physics, Body, Collision, Force, Joint |
| `shape` | new_rectangle, new_text, new_ellipse, new_image |
| `trash` | (none; `command = "delete"`) |

`pageTools`: audio, group, timer, variable. `bookTools`: book, properties. `assetTool`: asset.

### A.4 Top-level controllers — `kwik/editor/controller/`

`create`, `modify`, `delete`, `rename`, `copy`, `paste`, `save`, `cancel`, `preview`, `toggle`,
`hide`, `openEditor`, `index`; `selector/*` (A.1); `properties/*`
(`create`, `delete`, `save`, `cancel`, `copy`, `paste`, `preview`); `shape/*`
(`new_shape`, `new_rectangle`, `new_ellipse`, `new_text`, `move`, `rotate`, `scale`).

### A.5 Domain modules — `kwik/editor/<domain>/`

Each ships `index` + `model` + `controller/(save|cancel|…)` + its table/buttons:

- **action** — `index`, `controller/{create,delete,save,cancel,copy,paste,selectAction,selectActionCommand}`, `actionTable`, `actionCommandTable`, `commandbox`, `actionCommandPropsTable`, `buttons`, `selector`, `commandView`, `_model`.
- **asset** — `index`, `controller/{save,cancel}`, `assetTable`, `assetHelper`, `classProps`, `buttons`.
- **audio** — `index`, `controller/{save,cancel}`, `audioTable`, `classProps`, `buttons`.
- **animation** — `index`, `controller`, `model`, `pointA`, `pointB`, `pointABbox`, `popup`, `pathProps`, `filterProps`, `referencePoint`, `breadCrumbProps`.
- **group** — `index`, `controller/{add,remove,save,cancel,selectGroup,selectLayer}`, `groupTable`, `layersTable`, `layersbox`, `buttons`.
- **interaction** — `index`, `model`, `canvasbox`, `_actionbox`, `_controlbox`.
- **physics** — `index`, `controller/{index,save}`, `jointTable`, `selectbox`, `classProps`, `buttons`.
- **replacement** — `index`, `controller/{add,delete,save,cancel,preview,select}`, `listbox`, `listPropsTable`, `listButtons`, `textProps`, `audioProps`, `videobox`, `particles/*`.
- **timer** — `index`, `controller/{save,cancel}`, `timerTable`, `buttons`.
- **variable** — `index`, `controller/{save,cancel}`, `variableTable`, `classProps`, `buttons`.
- **shape** — `index`, `dragger`, `grid`, `popup`, `rectTool`.
- **layer/page/book/trash** — `index` + `model`.
- **picker** — `name`, `easing`, `filters`, `eyedropper`, `jsonSelector`, `referencePoint`, `gotoSceneEffect`, `gotoScenePageName`, `confirmation`, `checkbox_responsive`.
- **scripts/commands.lua** — the save path: temp dir → `backupFiles` → `copyFiles`/`publish`.
  **Every editor write goes through it** (`toolLayerManager.lua:161`); it is the file to read when
  reasoning about persistence.

### A.6 Test-helper operations — `Solar2D/Test/helper.lua`

`selectBook/Page/Component/Asset/Audio/Layer/Group/Timer/Variable/Action/ActionGroup/ActionCommand/Tool`,
`getPage`, `selectIcon`, `clickIcon`, `clickIconObj`, `clickAction`, `clickButton`,
`clickButtonInRow`, `clickProp`/`clickObj`, `setProp`, `clickAsset`, `selectEntries`, `getEntries`,
`getObjs`, `getObj`, `hasObj`, `singelClick`, `getFillColor`, `dragPointAndSave`,
`getLinearPointModules`, `assertLinearPointABxy`, `init`, `initSuite`, `extractProps`,
`defaultSuiteSetup`, `defaultSuiteSetupWithComponent`. (Counts in §9 C15 are tree-wide and include
`xtest_` bodies — they show *shape*, not coverage. All of these are replaced by §4.)

### A.7 The existing HTTP routes — `kwik/server/`

Default port **9090**; the server starts only with `env.props.httpServer = true`.

| method | path | handler |
|---|---|---|
| GET | `/health` | `{status="ok"}` |
| GET | `/<book>` | `harness.bookTable.commandHandler` → `pageStore` |
| GET | `/<book>/<page>` | `harness.pageTable.commandHandler` → `layerStore` |
| GET | `/<book>/<page>/<layer>[/<class>]` | `toolLayerManager.get` (returns `null` until initialized; §9 C7) |
| GET | `/unittest` | `editor.index:runTest()` (fire-and-forget) |
| GET | `/app`, `/components/custom` | `customManager.get` |
| GET | `/api/{health,config,layout,saved}` | `helper.handleApiGet` |
| GET | `/api/screenshot` | PNG (`display.captureScreen`) |
| GET | `/api/recording/*` | `recordingManager` |
| PUT | `/<book>`, `/<book>/<page>`, … | `scripts.createBook` / create paths (`toolLayerManager.put`) |
| POST | `/<book>/<page>/<layer>/<class>` | **broken** (`getTool`, §9 C4) |
| POST | `/api/layout` | `helper.handleApiLayoutPost` (the one working write path) |
| POST | `/api/interaction/{dispatch,sequence}` | `interactionManager` — the editor-table surface |
| POST | `/hprint` | unauthenticated `loadstring` (do not expose) |
| DELETE | `…` | reads, despite the name (§9 C5) |

### A.8 What the suite covers — `Solar2D/Test/index.lua`

Registered: `book/landscape`; `animation/{linear,filter,path_animation}`;
`asset/{audio,particles,sync,video}`; `interaction/{canvas,swipe,spin,shake,pinch,parallax}`;
`keyboard/page1`; `lingualSample/lingual_page2`;
`replacement/{counter,dynamicText,inputText,map,mask,multiplier,particles,sprite,sync,text,textinput,vector,video_png,video,web}`;
`page/{audio,group,timer,variable}`; `layer/{lang,properties}`.

Unregistered in `Test/book/`: `suite_assets`, `suite_controller`, `suite_controller_save`,
`suite_misc`, `suite_new_book_page_layer`, `suite_new_canvas`, `suite_new_layer_set`,
`suite_new_shape_transform`, `suite_open_vscode`, `suite_page_portrait`,
`suite_page_portrait_replacements`, `suite_selector`, `suite_settings`.

---

## Appendix B — `helper.lua` defects (why §4 looks the way it does)

1. **Module-global context** (`helper.lua:5-31`) mutated by `init`; production calls it mid-session
   (`kwik/editor/index.lua:396`) and nils `UI`/`selectors`.
2. **Global leak**: `audioTable` assigned without a local (`helper.lua:30`), read at `helper.lua:256`.
3. **Copy-paste bug**: `selectTimer` selects from `groupTable` (`helper.lua:299-301`).
4. **`selectBook` does not select** (`helper.lua:329-339`).
5. **Silent no-ops** in `_selectComponent`, `clickProp`, `setProp`, `clickButton`
   (`helper.lua:96-160, 245-262`); `setProp` writes `obj.field.text` with no nil check and bypasses
   the field's change path.
6. **`print` is the feedback channel** (`helper.lua:114, 213, …`); no level, no silence.
7. **Timing is API**: `selectIcon` 500 ms + blocking alert (`helper.lua:57-84`); `clickIcon`
   1000 ms (`helper.lua:39-49`).
8. **Text matching**: `obj.text == name` (`helper.lua:99, 111, 148, 172, 245`) vs the server's
   `obj.layer` — nested rows carry tree glyphs, so the two disagree.
9. **No `(value, err)`** except `hasObj`; failures cannot be asserted.

Each maps to a §4.2 invariant: injected context, structural addressing, result-or-raise, no `print`,
explicit `await`, one save verb.
