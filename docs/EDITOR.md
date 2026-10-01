# kwik editor — Book/Page Navigation and Class/Action Editing Panel

**Status**: Design spec (2026-10-01)
**Depends on**: Current request/interact/screenshot HTTP infrastructure
**Scope**: CLI-driven editor UI for kwik books, pages, layers, classes, and actions

---

## Overview

`kwik editor` is a new command that opens the editor panel in the running Kwik
Simulator — a **Solar2D Lua UI drawn inside the Simulator, not a web page** — allowing users to:

1. **Navigate books and pages** — browse the project structure
2. **View and edit layers** — see all layers in a page, select them
3. **View and edit class properties** — click a layer to open the class property panel
4. **View and edit actions** — inspect and modify page commands and layer actions
5. **See live preview** — screenshot updates as the project changes

The editor's two halves talk over the **same HTTP surface** as `kwik interact` and
`kwik screenshot`: the Solar2D Lua panel calls the editor controller directly (it runs in the same
Simulator process), while an external CLI/headless client reaches it as `GET/POST /api/editor/*`.
The Simulator responds with JSON describing the current state.

---

## Architecture

### HTTP Request Model

The editor half uses the same controller functions the **HTTP GET/POST** routes expose on the kwik
server (running in the Simulator); the panel calls them directly, the headless CLI over HTTP:

```
GET  /api/editor/state              Get project structure (books/pages/layers)
GET  /api/editor/page/<book>/<page> Get page layers, classes, and properties
POST /api/editor/class/<book>/<page>/<layer>/<class>  Update a class property
POST /api/editor/action/<book>/<page>/<command>       Update an action
GET  /api/editor/screenshot         Capture current screen (reuses screenshot route)
```

Each endpoint returns **JSON describing what changed**, so the editor can show feedback and
re-render only affected regions.

### CLI Integration

The editor is launched via:

```bash
kwik editor                   # Open the editor panel in the running Simulator
kwik editor --url <base>      # Use a custom server URL (e.g., http://192.168.1.100:8080)
kwik editor --headless        # Run without the panel (machine-readable JSON I/O)
```

In **headless mode**, the editor reads commands from stdin and writes JSON responses to stdout,
so external tools (scripts, IDE plugins, test harnesses) can drive it programmatically.

---

## Endpoints

> **Reality check (2026-10-01).** The `/api/editor/*` paths below were written before the plugin's
> existing editor surface was inspected. The plugin **already** exposes the editor over HTTP as
> `/<book>`, `/<book>/<page>` and `/<book>/<page>/<layer>[/<class>]` (GET/POST/PUT/DELETE), built on
> the same objects the `Solar2D/Test/` suite drives — see **Appendix A**. Phase 6.A.1 should
> **extend/wrap those routes** (or add a thin `/api/editor/*` alias) rather than define a second,
> parallel model. Treat the JSON shapes below as intent, not a fixed contract.

### 1. GET /api/editor/state

**Response**: Project structure (books, pages, default book/page).

```json
{
  "books": [
    {"name": "animation", "pages": ["blink", "bounce", "fade", ...]},
    {"name": "layer", "pages": ["addCode", "addImage", "addShape", ...]}
  ],
  "currentBook": "animation",
  "currentPage": "blink"
}
```

### 2. GET /api/editor/page/<book>/<page>

**Response**: Page structure (layers, their classes, class properties).

```json
{
  "book": "animation",
  "page": "blink",
  "layers": [
    {
      "name": "bg",
      "classes": [],
      "x": 960, "y": 640, "width": 1920, "height": 1280,
      "visible": true, "alpha": 1.0
    },
    {
      "name": "rect_0",
      "classes": ["blink"],
      "x": 424, "y": 272.5, "width": 240, "height": 160,
      "visible": true, "alpha": 1.0,
      "properties": {
        "blink": {
          "duration": 250,
          "loop": 5,
          "easing": "outBack"
        }
      }
    }
  ],
  "commands": ["onTap", "onSwipe"]
}
```

### 3. POST /api/editor/class/<book>/<page>/<layer>/<class>

**Request**: Updated class properties (from property panel).

```json
{
  "duration": 500,
  "loop": 2,
  "easing": "inQuad"
}
```

**Response**: Confirmation and any side effects.

```json
{
  "success": true,
  "updated": {"duration": 500, "loop": 2, "easing": "inQuad"},
  "errors": null,
  "screenshot": "<base64-png>"
}
```

### 4. POST /api/editor/action/<book>/<page>/<command>

**Request**: Updated action definition.

```json
{
  "module": "myModule",
  "model": "[{\"command\":\"animation.playRandom\",\"target\":\"rect_0\"}]"
}
```

**Response**: Confirmation.

```json
{
  "success": true,
  "updated": {...},
  "errors": null
}
```

### 5. GET /api/editor/screenshot

**Response**: PNG of the current screen (reuses existing `/api/screenshot`).

---

## CLI Commands

### kwik editor [--url <base>] [--headless] [--book <b>] [--page <p>]

**Flags**:
- `--url <base>`: Server base URL (default: `http://localhost:8080`)
- `--headless`: Machine-readable I/O (JSON on stdin/stdout, no panel)
- `--book <b>`: Start with this book (default: first book)
- `--page <p>`: Start with this page (default: first page)
- `--out <file>`: Write editor session log to file (headless only)
- `--json`: Print responses as JSON (headless only)

**Modes**:

1. **Editing mode (default)**:
   - Ask the running Simulator to show its editor panel (`<url>/editor?book=<b>&page=<p>`), or
     print the URL when the Simulator is not reachable
   - The panel is Solar2D Lua and calls the editor controller directly (the same functions the
     `/api/editor/*` routes expose)
   - CLI acts as a thin client (optional)

2. **Headless**:
   - Read command stream from stdin (one JSON object per line)
   - Commands: `{"action": "navigate", "book": "...", "page": "..."}`, etc.
   - Write JSON responses to stdout
   - Useful for: test automation, CI/CD, editor plugins

---

## User Workflows

### Workflow 1: View and Edit a Class

```bash
# Terminal 1: Start the Simulator with the project
kwik run myProject

# Terminal 2: Open the editor
kwik editor

# In the Simulator's editor panel: tap a layer → panel opens → edit duration/loop → save
# Behind the scenes:
#   GET  /api/editor/page/animation/blink          ← Page structure
#   POST /api/editor/class/animation/blink/rect_0/blink  ← Update class
#   GET  /api/editor/screenshot                    ← Preview
```

### Workflow 2: Edit an Action

```bash
kwik editor

# In the editor panel: navigate to Interaction → the "button" page → tap the layer with the
# action → edit the action module and command list → save
# Behind the scenes:
#   GET  /api/editor/page/interaction/button
#   POST /api/editor/action/interaction/button/onTap  ← Update action
```

### Workflow 3: Automated Editing (Headless)

```bash
# Script that changes a class property and captures the result
cat <<EOF | kwik editor --headless --json
{"action": "navigate", "book": "animation", "page": "blink"}
{"action": "editClass", "layer": "rect_0", "class": "blink", "properties": {"duration": 1000}}
{"action": "screenshot"}
{"action": "quit"}
EOF

# Output:
# {"success": true, "currentPage": {...}}
# {"success": true, "updated": {...}, "screenshot": "..."}
# {"png": "<base64>"}
# {}
```

---

## Implementation Roadmap

### Phase A — Core Infrastructure (foundation)

| Task | Effort | Files |
|------|--------|-------|
| A.1 | HTTP endpoints (`/api/editor/*`) on kwik server | M | plugin (kwik/server/) |
| A.2 | CLI command stub (`kwik editor --help`) | S | lua/commands/editor.lua |
| A.3 | Headless I/O (stdin/stdout JSON) | S | `lua/lib/editor_session.lua` (`lua/lib/editor.lua` is taken by `kwik run --editor`, SPEC §8.1) |
| A.4 | Test suite (endpoint contract, round-trip edits) | M | test/internal/editor/ |

**Depends on**: kwik-plugin development (A.1 is in the plugin repo)

### Phase B — Simulator editor panel (Solar2D Lua; optional, for convenience)

| Task | Effort | Files |
|------|--------|-------|
| B.1 | Editor panel drawn in the Simulator (Solar2D Lua, the plugin's `kwik/editor/parts` — book/page/layer tables, class props, toolbar) | L | plugin (Simulator-side Lua) |
| B.2 | Panel interaction — navigation, property form binding, save (Lua) | L | plugin (Simulator-side Lua) |
| B.3 | Live preview — the panel redraws the stage on edit | M | plugin (Simulator-side Lua) |

**Status**: The panel **already exists** in the plugin (`kwik/editor/`, 216 Lua files) and is
driven today by the `Solar2D/Test/` lunatest suite (see **Appendix A: the editor control surface**).
Phase 6.B is exposing/extending that panel, not building it greenfield; Phase A (headless + routes)
is the near-term half.

---

## JSON Protocol (Headless Mode)

### Command Stream (stdin)

One JSON object per line. Each command is processed in order.

```json
{"action": "navigate", "book": "string", "page": "string"}
{"action": "editClass", "layer": "string", "class": "string", "properties": {...}}
{"action": "editAction", "command": "string", "module": "string", "model": "string"}
{"action": "screenshot"}
{"action": "quit"}
```

### Response Stream (stdout)

One JSON object per line. Responses are **not** matched to requests (streaming; use IDs if needed).

```json
{"action": "navigate", "success": true, "state": {...}}
{"action": "editClass", "success": true, "updated": {...}}
{"action": "screenshot", "png": "<base64-image>"}
{"action": "quit", "success": true}
```

---

## Error Handling

All endpoints return HTTP 200 with a `success: false` + `errors: [...]` response.
Exit codes:

- **0** — Success (all commands processed)
- **1** — Usage error (bad flag, missing --url)
- **3** — Project not found / page not found (exit 9 if not in project)
- **4** — Server unreachable (network error)
- **10** — Lua/JSON error (malformed response or command)

---

## Examples

### Example 1: Change animation duration

```bash
kwik editor --headless <<< \
'{"action": "navigate", "book": "animation", "page": "blink"}
{"action": "editClass", "layer": "rect_0", "class": "blink", "properties": {"duration": 1500}}
{"action": "screenshot"}'
```

### Example 2: Update an action's command list

```bash
kwik editor --headless <<< \
'{"action": "navigate", "book": "interaction", "page": "button"}
{"action": "editAction", "command": "onTap", "module": "App.interaction.commands.myAction", "model": "[{\"command\":\"animation.play\",\"target\":\"rect_0\"}]"}'
```

### Example 3: Script for CI/CD (test that edits persist)

```bash
#!/bin/bash
kwik run testProject &
SIMULATOR_PID=$!
sleep 2  # Wait for server to start

kwik editor --headless --out /tmp/editor.log <<EOF | jq .
{"action": "navigate", "book": "animation", "page": "blink"}
{"action": "editClass", "layer": "rect_0", "class": "blink", "properties": {"duration": 1000}}
{"action": "screenshot"}
EOF

# Verify change persisted
kwik layer get rect_0 --book animation --pages blink | jq .properties.blink.duration
# Expected: 1000

kill $SIMULATOR_PID
```

---

## Implementation Notes

### On the Plugin Side (kwik5-plugin)

The kwik server needs to add endpoints. Route structure:

```lua
-- kwik/server/controller/editorController.lua
local EditorController = {}

function EditorController:getState()
  return { books = {...}, currentBook = "...", currentPage = "..." }
end

function EditorController:getPage(book, page)
  -- Render page structure: layers, classes, properties
  return { book, page, layers = {...} }
end

function EditorController:editClass(book, page, layer, class, properties)
  -- Write properties to class file, render updated structure
  return { success = true, updated = {...} }
end

-- Similar for editAction, screenshot
```

These endpoints call existing CLI functions under the hood:
- `layer get` → list layers and classes
- `layer set` → update properties
- `command get / set` → read/update action definitions
- `screenshot` → capture screen

### On the CLI Side (kwik5-CLI)

```lua
-- lua/commands/editor.lua
function M.run(ctx)
  if not is_project(root) then
    return 9  -- Not a project
  end

  if args.bool(ctx, "headless") then
    return headless_loop(root, ctx)
  else
    return editing_mode(root, ctx)
  end
end

function headless_loop(root, ctx)
  -- Read stdin, parse JSON commands
  -- For each command, POST to server or call local functions
  -- Write JSON responses to stdout
end
```

---

## Compatibility with Existing Commands

The editor **reuses existing CLI commands** internally:

- `kwik editor` calls `kwik layer get/set` under the hood
- `kwik editor` calls `kwik command get/set` under the hood
- Edits from the editor are **identical** to CLI edits
- `kwik asset link/unlink` works the same via editor or CLI

This means:
- **No duplicate logic** — one source of truth
- **Full consistency** — all tools see the same file changes
- **Extensible** — new CLI commands automatically available in editor

---

## Success Metrics

✓ **Phase A complete when**:
- `kwik editor --headless` reads and processes JSON commands
- Round-trip edit (change property → verify in code) works
- All endpoints return proper JSON
- Test suite covers all happy paths + error cases

✓ **Phase B ready when**:
- The editor panel loads in the Simulator and shows the book/page structure
- Layer selection works
- Property panel updates live
- Screenshot auto-refreshes

---

## Questions for Design Review

1. **Editor panel priority**: Is the in-Simulator Solar2D Lua panel (Phase B) wanted soon, or is
   headless sufficient for the 
   current use case (CLI users, test automation)?

2. **Live Preview**: Should screenshot auto-refresh while editing, or only on demand?

3. **Persistence**: Should edits be auto-saved to disk, or require explicit "save" action?

4. **Undo/Redo**: Should the editor track history, or rely on git/manual revert?

5. **Multi-User**: If multiple clients edit the same project, how to handle conflicts?

6. **Read-Only Mode**: Should `kwik editor --read-only` be supported (preview only)?

---

## Appendix A — the editor control surface (from `Solar2D/Test/`)

This appendix answers "is there a function list?" — there was none; it is derived from the
plugin's own test suite and source, not invented. **The panel already exists** (`~/GitHub/kwik5-plugin/kwik/editor/`,
216 `.lua` files). It is built by `editor/index.lua`, and both of its consumers receive the **same
five objects**:

```lua
{ selectors = ..., UI = ..., bookTable = ..., pageTable = ..., layerTable = ... }
-- Test.index.run also receives actionTable
```

* `editor/index.lua` `:runTest(UI)` → `require("Test.index").run(props)` — the `Solar2D/Test/`
  lunatest suite is the **executable specification** of the control surface.
* `editor/index.lua` `:runServer(UI)` → `kwik/server/index.lua` `M.run(params)` — the HTTP server
  is a thin adapter over the same objects.

Consequence for Phase 6.A: the endpoints should expose/route **these** operations
(`selectors`, the tables, the tool controllers), not a new abstraction.

### A.1 Editor command registry — `editor/index.lua` `M.commands`

Dispatched as `editor.selector.<name>` on `UI.scene.app`:

| command | selects | store |
|---|---|---|
| `selectApp` | project/app folder | `bookStore` |
| `selectBook` | book | `bookTable` / `bookStore` |
| `selectPage` | page | `pageTable` / `pageStore` |
| `selectLayer` | layer (with `selectLayerFilter`) | `layerTable` / `layerStore` |
| `selectPageIcons` | `main.lua` page icons | — |
| `lockPage` | page lock toggle | — |
| `selectTool` | a class tool (opens its editor) | tool controller |
| `selectAudio` | audio component | `audioTable` |
| `selectGroup` | group component | `groupTable` |
| `selectTimer` | timer component | `timerTable` |
| `selectVariable` | variable component | `variableTable` |
| `selectJoint` | physics joint | `jointTable` |

### A.2 Selector widgets — `editor/parts/selectors.lua`

Three `selectorBase.new(...)` instances, each option carrying `{label, command, store, filter}`:

* **`projectPageSelector`** (icon `openProject`): `selectBook`→`bookTable`,
  `selectPage`→`pageTable`, `selectPageIcons`, `empty`.
* **`componentSelector`** (icon `toolLayer`; uses `selectLayerFilter` + `propsTable` +
  `propsButtons`): `selectLayer`→`layerTable` (filter), `selectAudio`→`audioTable`,
  `selectGroup`→`groupTable`, `selectTimer`→`timerTable`, `selectVariable`→`variableTable`,
  `selectJoint`→`jointTable`.
* **`assetsSelector`** (icon `toolAssets`): `selectAudioAsset`→`audios`,
  `selectPaticlesAsset`→`particles`, `selectSpriteAsset`→`sprites`, `selectSyncTextAsset`→`syncs`,
  `selectVideoAsset`→`videos`.

### A.3 Tool registry — `editor/model.lua`

`layerTools` (each group → its tool buttons; `classMap` maps the lowercase class name to the tool):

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

### A.4 Top-level controllers — `editor/controller/`

`create`, `modify`, `delete`, `rename`, `copy`, `paste`, `save`, `cancel`, `preview`, `toggle`,
`hide`, `openEditor`; `controller/selector/*` (the A.1 commands); `controller/properties/*`
(`create`, `delete`, `save`, `cancel`, `copy`, `paste`, `preview`); `controller/shape/*`
(`new_shape`, `new_rectangle`, `new_ellipse`, `new_text`, `move`, `rotate`, `scale`).

### A.5 Domain controllers — `editor/<domain>/`

Each domain ships an `index` + `model` + `controller/(save|cancel|…)` + its table/buttons:

* **action** — `index`, `controller/{create,delete,save,cancel,copy,paste,selectAction,selectActionCommand}`, `actionTable`, `actionCommandTable`, `commandbox`, `actionCommandPropsTable`, `buttons`, `selector`, `commandView`.
* **asset** — `index`, `controller/{save,cancel}`, `assetTable`, `assetHelper`, `classProps`, `buttons`.
* **audio** — `index`, `controller/{save,cancel}`, `audioTable`, `classProps`, `buttons`.
* **animation** — `index`, `controller`, `model`, `pointA`, `pointB`, `pointABbox`, `popup`, `pathProps`, `filterProps`, `referencePoint`, `breadCrumbProps`.
* **group** — `index`, `controller/{add,remove,save,cancel,selectGroup,selectLayer}`, `groupTable`, `layersTable`, `layersbox`, `buttons`.
* **interaction** — `index`, `model`, `canvasbox`, `_actionbox`, `_controlbox`.
* **physics** — `index`, `controller/{index,save}`, `jointTable`, `selectbox`, `classProps`, `buttons`.
* **replacement** — `index`, `controller/{add,delete,save,cancel,preview,select}`, `listbox`, `listPropsTable`, `listButtons`, `textProps`, `audioProps`, `videobox`, `particles/*`.
* **timer** — `index`, `controller/{save,cancel}`, `timerTable`, `buttons`.
* **variable** — `index`, `controller/{save,cancel}`, `variableTable`, `classProps`, `buttons`.
* **shape** — `index`, `dragger`, `grid`, `popup`, `rectTool`.
* **layer** / **page** / **book** / **trash** — `index` + `model`.
* **picker** — `name`, `easing`, `filters`, `eyedropper`, `jsonSelector`, `referencePoint`, `gotoSceneEffect`, `gotoScenePageName`, `confirmation`, `checkbox_responsive`.

### A.6 Test-helper operations — `Solar2D/Test/helper.lua`

The suite drives the panel through these functions (counts from the current `Test/` tree):

| kind | functions |
|---|---|
| **select / navigate** | `selectBook`, `selectPage`, `getPage`, `selectComponent`, `selectComponentIcon`, `selectAsset`, `selectAssetIcon`, `selectAudio`, `selectLayer`, `selectGroup`, `selectTimer`, `selectVariable`, `selectAction`, `selectActionGroup`, `selectActionCommand`, `selectTool`, `selectIcon`, `clickIcon`, `clickIconObj`, `clickAction` (suites also dispatch `editor.selector.selectApp` directly) |
| **edit** | `clickButton`, `clickButtonInRow`, `clickProp`/`clickObj`, `setProp`, `clickAsset`, `selectEntries`, `getEntries`, `getObjs`, `getObj`, `hasObj`, `singelClick`, `getFillColor`, `dragPointAndSave`, `getLinearPointModules`, `assertLinearPointABxy` |
| **suite plumbing** | `init`, `initSuite`, `extractProps`, `defaultSuiteSetup`, `defaultSuiteSetupWithComponent`, `base`, `extend` |

Most-used: `selectLayer` (121), `selectIcon` (43), `clickButton` (31), `clickProp` (25), `setProp` (22),
`selectBook` (15), `clickIcon` (12), `clickAction` (11), `selectAction` (10).

### A.7 The existing HTTP routes (the server's adapter) — `kwik/server/`

Default port **9090** (`server/index.lua`, `pegasus:new{port='9090'}`); the server only starts when
`env.props.httpServer = true`.

| method | path | handler |
|---|---|---|
| GET | `/health` | `{status="ok"}` |
| GET | `/<book>` | select book, return `pageStore` |
| GET | `/<book>/<page>` | select page, return `layerStore` |
| GET | `/<book>/<page>/<layer>[/<class>]` | `toolLayerManager.get` |
| GET | `/unittest` | `editor.index:runTest()` |
| GET | `/app`, `/components/custom` | `customManager.get` |
| GET | `/api/{health,config,layout,saved}` | `helper.handleApiGet` (custom-component/web-editor) |
| GET | `/api/screenshot` | PNG (`display.captureScreen`) |
| GET | `/api/recording/{start,stop,status}` | `recordingManager` |
| PUT | `/<book>` | `scripts.createBook` |
| POST | `/<book>/<page>/<layer>/<class>` | modify/create a class via the tool controller |
| POST | `/api/layout` | `helper.handleApiLayoutPost` |
| POST | `/api/interaction/{dispatch,sequence}` | `interactionManager` |
| DELETE | `/<book>/<page>/<layer>…`, `/api/recording` | delete layer/class, recording reset |

### A.8 What the suite covers — `Solar2D/Test/index.lua`

Registered (`set(book, page)` in `Test/index.lua`): `book/landscape`;
`animation/{linear,filter,path_animation}`; `asset/{audio,particles,sync,video}`;
`interaction/{canvas,swipe,spin,shake,pinch,parallax}`; `keyboard/page1`;
`lingualSample/lingual_page2`;
`replacement/{counter,dynamicText,inputText,map,mask,multiplier,particles,sprite,sync,text,textinput,vector,video_png,video,web}`;
`page/{audio,group,timer,variable}`; `layer/{lang,properties}`.

Commented-out / unregistered in `Test/book/`: `suite_assets`, `suite_controller`,
`suite_controller_save`, `suite_misc`, `suite_new_book_page_layer`, `suite_new_canvas`,
`suite_new_layer_set`, `suite_new_shape_transform`, `suite_open_vscode`, `suite_page_portrait`,
`suite_page_portrait_replacements`, `suite_selector`, `suite_settings`.

---

## References

- Current: `kwik interact` (SPEC_interaction_endpoint.md)
- Current: `kwik screenshot` (commands/screenshot.lua)
- Current: `kwik request` (commands/request.lua)
- Proposed: `kwik editor` (this document)
- Future: kwik5-plugin editorController routes
