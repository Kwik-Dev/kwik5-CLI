---
name: kwik-cli
description: "Drive the `kwik` CLI to create and maintain Kwik 5 / Solar2D projects headlessly: new project, book/page/layer/command CRUD, assets, fonts, PSD, running the Simulator, interaction dispatch, screenshots and recording. Use when building, scaffolding, editing or inspecting a kwik/Solar2D project from the terminal or an agent, or when a task says 'use kwik', 'add a page/layer', 'build a book', 'run the simulator', or 'make a Solar2D project'."
---

# kwik CLI

`kwik` turns a name into a runnable **Kwik 5 / Solar2D** project and keeps it updated.
It is a single static binary; every user-visible command, message and exit code is
implemented in Lua inside it. A kwik project is a **directory containing
`.kwik/project.json`** and is itself its own git repo.

## Setup

Install the released binary (macOS/Linux; no Go toolchain needed):

```bash
curl -fsSL https://raw.githubusercontent.com/kwiksher/kwik5-CLI/main/install.sh | sh
# pin a version / choose a directory:
KWIK_VERSION=0.1.0 KWIK_INSTALL_DIR=$HOME/.local/bin sh install.sh
```

From a checkout of this repo, build instead: `go build -o kwik ./cmd/kwik`
(Go 1.26.4+). Then smoke-test:

```bash
kwik version
kwik doctor --offline        # outside a project: warns, exit 0
```

Requirements: `git` and `curl` on PATH, and the Solar2D / Corona Simulator installed
for `run`/`screenshot`/`interact`/`record`.

## Mental model (read before acting)

- **A project is `.kwik/project.json`.** Most commands need one; without it they exit **9**.
  Exceptions: `new`, `doctor`, `help`, `request`, `test`, `version`, and `font list` /
  `font fetch --target`.
- **Layout:** `Solar2D/main.lua`, `Solar2D/App/<Book>/` (`index.lua`, `<page>.lua`,
  `components/<page>/{layers,page,…}`, `commands/<page>/`, `models/<page>/`,
  `assets/{images,audios,fonts,particles,sprites,videos,www}`).
- **Everything is scene + files.** `layer list` reports what a scene *names*; the actual
  layer bodies are files under `components/<page>/layers/`. `layer get` inspects files;
  `layer diff` compares against another project.
- **Additive by default.** `index.lua` is *merged*, never replaced. Generated layers
  **tile the page** (2×2 for the default `m`) unless `--x`/`--y` place one.
- **Global flags:** `--project <path>`, `--dry-run`, `--json`, `--yes` are cross-cutting —
  reuse them, never reinvent. `--json` output is deterministic.

## The common workflow

```bash
# 1. create a project (run outside the CLI repo, in a scratch dir)
kwik new MyBook --no-exporter          # ~1 min; drop --no-exporter to fetch the exporter
git -C MyBook status --porcelain       # MUST be empty (one clean commit)

# 2. a book and its first pages
kwik book new MyBook page1 page2       # default layer: bg
kwik page add MyBook page3

# 3. layers (a shape needs no asset, so it can always succeed)
kwik layer add star --book MyBook --pages page1
kwik layer add label --shape new_text --book MyBook --pages page1
kwik layer add logo --image --book MyBook --pages page1 --dummy-size l --dummy-color gray
kwik layer set star --book MyBook --pages page1 width=200 alpha=0.5
kwik layer set hat --class linear --book MyBook --pages page1 \
  duration=900 layerOptions.deltaX=40

# 4. run / inspect
kwik run MyBook                        # launch the Simulator (--editor for the book workflow)
kwik interact list --book MyBook --page page1
kwik interact send star --book MyBook --page page1 --class linear
kwik screenshot shot.png
kwik record clip.mp4 --seconds 5
```

`book`/`page`/`layer`/`command`/`asset` with no verb **list**. Aliases exist: `init`→`new`,
`sim`/`open`→`run`, `dispatch`/`mouse`→`interact`, `delete`/`rm`→`remove`, `mv`→`rename`.

## Command map

| Command | What it does |
|---|---|
| `new <name>` | create a project from the template; `--force` merges without overwriting |
| `update [path]` / `install [path]` | re-install / install plugin modules + Simulator skins |
| `run [path]` | launch `Solar2D/main.lua`; `--editor`, `--console`, `--follow`, `--solar2d <path>` |
| `book [list\|new\|rename\|remove]` | manage books (`book new` takes pages) |
| `page [list\|add\|rename\|remove]` | manage pages; `page add --layer <f>[@<class>]` is repeatable |
| `layer [list\|add\|set\|get\|diff\|rename\|remove]` | layer CRUD; nested via `--parent` (address `parent/child`) |
| `command [list\|add\|set\|remove\|diff]` | page command actions (`--from` module, `--actions` JSON, `--empty`) |
| `asset [list\|show\|check\|link\|unlink\|sync]` | `assets/model.lua` links; `check` exits 3 on problems |
| `interact [list\|send\|sequence]` | dispatch synthetic events to the running Simulator's HTTP endpoint |
| `request <method> <url>` | one HTTP request, prints the response |
| `screenshot [path]` / `record [path]` | PNG snapshot / ffmpeg recording of the running Simulator |
| `font [list\|fetch]` / `psd [new\|check]` | pinned Google fonts (sha256) / layered PSD from YAML |
| `editor [<noun> <verb>]` | editor controller; `--headless` for a JSONL session |
| `test [file]` | run lunatest specs under `test/specs/` + `test/internal/` |
| `doctor` | environment + project + release-channel check (`--offline`, `--json`) |
| `version` / `help [topic]` | versions / usage, or `commands` \| `command <class.verb>` \| `classes` \| `class <name>` |

Run `kwik help commands` (optionally `--json`) for every `class.verb` with parameter defaults,
and `kwik help class <name>` for the Lua table `layer add --class` writes.

## Exit codes (use the right one)

| 0 ok | 1 usage | 2 doctor failure | 3 conflict / exists | 4 network | 5 no plugin asset |
| 6 git missing/failed | 7 Simulator not found | 8 module install failed | 9 not a kwik project | 10 CLI bug |

A command prints the failure, the reason, and the exact next command. `--force` merges
without overwriting, or (for `remove`) deletes. Non-zero does not always mean "broken":
`asset check` returns 3 to report inconsistencies and `doctor` returns 2 when it finds a problem.

## Recipe: add a layer with a class + action binding

```bash
kwik layer add en --parent readMe --book MyBook --pages button --class button
kwik layer add btn --shape new_rectangle --book MyBook --pages button \
  --class button --action onTap=actWitch
# a binding must resolve: actWitch in --command, plus commands/<page>/actWitch.lua
# and models/<page>/commands/actWitch.json — otherwise exit 3, no half-built page.
```

## Flags worth knowing

- `layer add`: `--shape new_rectangle|new_ellipse|new_text`, `--image`, `--size ss|s|m|l|ll|WxH`,
  `--x/--y/--rotation`, `--color <name|#rrggbb[aa]>`, `--dummy-size`/`--dummy-color`/`--no-dummy`,
  `--parent`, `--class`, `--action k=v`, `--asset <file>`.
- `layer set`: `key=value…` (typed: `200` number, `true` bool, `"3"` forced string),
  `--props-file <path>` (JSON object or `key=value` lines), `--unset <key>`, `--class <name>`.
- `page add` / `book new`: `--pages a,b`, repeatable `--layer <file>[@<class>]`, `--class`,
  `--command a,b`, `--replace from=to`/`--no-replace`, `--force-index`.
- Simulator resolution: `--solar2d <path>` → `KWIK_SOLAR2D_PATH` → path in the manifest →
  platform default. `kwik doctor` prints every candidate when none is found.

## Gotchas

- **`--lua-dir <dir>` runs the Lua from disk instead of the embedded copy** — development
  only. After changing `lua/`, rebuild (`go build -o kwik ./cmd/kwik`) or pass `--lua-dir`.
- **`page add`/`book new` lay down code only** — no PSDs, images, audio or video. Assets are
  yours (or the agent's) to copy in (`asset link`, or place the file under `assets/`).
- **`--json` + `--dry-run` are safe** for previewing every mutation; prefer them before a
  destructive `remove`.
- **A generated dummy image is magenta on purpose** — an unreplaced placeholder is obvious.
- **Don't run `kwik new` inside an existing kwik project**; create into a scratch dir.
- Two independent test suites exist (`go test ./...` for the host/Lua-lib contract, and
  `kwik test` for the headless specs). If you change this repo's Lua, run both.

## Reference docs in the repo

`README.md` (full usage), `SPEC.md` (authoritative decisions, §13 error taxonomy),
`docs/HANDOFF.md` (current state), `docs/ISSUES.md`, `docs/ROADMAP.md`, `test/README.md`.
