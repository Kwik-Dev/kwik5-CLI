# kwik5-CLI

`kwik` creates and runs Kwik 5 Solar2D projects. It turns a name into a working,
runnable project with the Kwik modules installed, then keeps it updated:

- clone `Kwik-Dev/kwik5-project-template` (`develop`, `--depth 1`) into a folder you name
- strip what a user's project doesn't need (`.github/`, `img/`, `UXP/kwik-exporter/`)
- install the Kwik modules with the CLI's own native installer (`kwik install`)
- download the Photoshop exporter `.ccx` into `UXP/` for you to double-click
- write `.kwik/project.json`, then create a single clean initial commit
- launch `Solar2D/main.lua` in the Solar2D Simulator

The CLI is a small Go binary that hosts **gopher-lua** and embeds all command logic as Lua
scripts. Go provides only a syscall surface (`exec`, `fs`, `http.download`, Simulator
discovery, JSON); subcommands, options, messages and exit codes are Lua. Design and
rationale: **[SPEC.md](SPEC.md)**.

## Requirements

- macOS (Windows/Linux are not supported yet — SPEC.md §12)
- Go 1.26+ (build only)
- `git` and `curl` on PATH
- Solar2D / Corona Simulator installed
  (default: `/Applications/Corona/Corona Simulator.app/Contents/MacOS/Corona Simulator`)
- Network access: `new` and `update` download the plugin release (~13 MB) and the
  exporter is ~25 MB
- Optional: `ffmpeg`/`ffprobe` (`kwik record`, `ogv`, the asset report) and `python3` +
  `psd-tools pillow pyyaml numpy` (`kwik psd new`, `kwik icon`). Nothing here is needed to build,
  render or run a book — `kwik setup` detects them and offers to install only what needs no
  privileges.

## Build

```bash
cd kwik5-CLI
go build -o kwik ./cmd/kwik

K=$PWD/kwik    # shorthand used throughout this document
```

## Install

A released binary, without a Go toolchain:

```bash
curl -fsSL https://raw.githubusercontent.com/Kwik-Dev/kwik5-CLI/main/install.sh | sh
# or pin a version / choose the directory:
KWIK_VERSION=0.1.0 KWIK_INSTALL_DIR=$HOME/.local/bin sh install.sh
```

`install.sh` detects the host (`uname`) and downloads
`kwik_<version>_<os>_<arch>.tar.gz` from GitHub Releases. Releases are built by
GoReleaser on a `v*` tag (`.github/workflows/release.yml`); CI builds, vets and runs both
test suites on every push and PR (`.github/workflows/ci.yml`).

## Commands

| Command | What it does |
|---|---|
| `kwik new <name>` | create a project from the template; `--force` merges into an existing directory without overwriting |
| `kwik update [path]` | re-install/update modules (and optionally the exporter) |
| `kwik install [path]` | install/refresh the plugin modules and the Simulator skins from a verified release; asks first (`--yes`), and `--tag`/`--plugin`/`--no-modules`/`--no-skins` (SPEC.md §27.2) |
| `kwik run [path]` | launch `Solar2D/main.lua` in the Simulator, logging its output; `--editor` adds the book-development workflow |
| `kwik book` / `kwik book new` | list the project's books / create one, with its first pages |
| `kwik layer` / `kwik layer add` | list a page's layers / add one (a shape by default, or an image) |
| `kwik layer set` / `kwik layer remove` | set layer or class properties / remove a layer, or one class |
| `kwik layer get` / `kwik layer diff` | show a layer's files, or a semantic `--summary` of its class / diff them against another project (line diff or `--summary`) |
| `kwik command` / `kwik command add` | list a page's command actions / add one (rendered from an action list, or imported) |
| `kwik command set` / `kwik command remove` | edit a command's action list / remove a command action from pages |
| `kwik command diff` | diff a command's module and model against another project |
| `kwik asset` / `kwik asset show` | list a book's asset files, linked and unreferenced / print `assets/model.lua`: entries, paths, links |
| `kwik asset check` | report broken/dangling/unlinked/stale/duplicate entries across `model.lua`, the code and the files (exit 3, writes nothing) |
| `kwik asset link` / `kwik asset unlink` | bind a file to a layer's class and update `assets/model.lua` / drop the link (**SPEC.md §23**) |
| `kwik asset sync` | reconcile `assets/model.lua` with the code and the files (`--prune` drops what nothing references) (**SPEC.md §23**) |
| `kwik page` / `kwik page add` | list a book's pages / add pages, with a layer and classes |
| `kwik book remove` / `kwik page remove` | detach a book from `main.lua` (`--force` deletes it) / delete pages, their files and their `index.lua` entries |
| `kwik book rename` / `kwik page rename` | rename a book / a page, following the files and the references that name it |
| `kwik layer rename` | rename a layer: its files, `_properties`, its class siblings, its assets and the references that name it |
| `kwik interact` / `kwik interact send` | list the layer objects an event can target / dispatch a synthetic event to the interaction endpoint |
| `kwik request <method> <url>` | send one HTTP request and print the response (the generic verb `interact` uses) |
| `kwik screenshot [path]` | save a PNG of the running Simulator's screen (for UI inspection) |
| `kwik editor` | drive the editor controller: one `noun [verb]` command, or `--headless` for a JSONL session (**docs/EDITOR.md**) |
| `kwik record [path]` | record the running Simulator to a video file (SPEC.md §25) |
| `kwik font [list]` / `kwik font fetch` | list the pinned Google fonts / download them into the project, sha256-verified (SPEC.md §27.3) |
| `kwik psd [new]` / `kwik psd check` | build a layered PSD from a YAML scene spec with the bundled Python tool / validate the spec and report out-of-bounds layers (**SPEC.md §27.4**) |
| `kwik icon [list\|new\|render\|check\|install]` | build `icon.psd` + every iOS/Android/launch/splash/desktop icon from one source image, re-cut them after editing the PSD, validate sizes and the iOS no-alpha rule, and copy them into `Solar2D/` (**SPEC.md §29**) |
| `kwik test [file]` | run the lunatest specs in `test/specs/` (recipes) and `test/internal/` |
| `kwik setup [--tools=install\|print\|skip]` | ask about the optional tools it did not find — install only where that needs no privileges, print the block where it would need root, or skip (**SPEC.md §30**) |
| `kwik doctor [path]` | check the environment, the project and the release channel (read-only; names every optional tool beside the command it gates) |
| `kwik version` | print CLI/host/project versions |
| `kwik help [topic]` | usage, or the action/class syntax reference (**SPEC.md §24**) |

Aliases: `init` → `new`, `sim`/`open` → `run`, `dispatch`/`mouse` → `interact`; `delete`/`rm` →
`remove` and `mv` → `rename` on `page`, `book` and `layer`.

`kwik asset`'s `list`, `show`, `check`, `link`, `unlink` and `sync` (including the page-level
`link --class audio`), and the `--asset` shortcut on `layer add`/`layer set`, are implemented
(**SPEC.md §23**).

Most commands require a project created by `kwik new` (a directory containing
`.kwik/project.json`), otherwise they exit 9; the exceptions are `new`, `doctor`, `setup`, `help`,
`request`, `test` and `version`, plus `editor`'s live forms (bare and a live command; an offline
`editor` row still needs a project).

### Flags

```
new     --dir <path>   --branch <ref>   --template <url>   --git <reinit|keep|none>
        --no-modules   --no-exporter    --force            --dry-run   --json
update  --exporter   --dry-run   --json   --tag <tag>   --force   --no-skins   --yes
install [path]   --tag <tag>   --plugin <file.tgz>   --no-modules   --no-skins   --yes
        --force   --dry-run   --json
run     --solar2d <path>   --console   --follow   --log-file <path>
        --editor   --scale <1x|2x>   --skin <name>   --singleton
        --refresh <on|off>   --open-log   --no-activate   --http-server
test    --dir <path>   --lunatest <path>   --verbose   --json
        --record   --record-fps <n>   --record-hold <s>
doctor  --solar2d <path>   --offline   --json
setup   --tools <install|print|skip>   --print-install   --json
book    --project <path>   --json
book new  --pages <a,b>   --layer <f>   --src <f>   --class <a,b>   --no-layer
          --replace <from>=<to>   --no-replace   --force   --force-index
          --select   --dry-run   --json   --project <path>
page    --project <path>
page add  --pages <a,b>   --layer <f>   --src <f>   --class <a,b>   --no-layer
          --replace <from>=<to>   --no-replace   --force   --force-index
          --select   --dry-run   --json   --project <path>
page remove  <page>…   --book <b>   --dry-run   --json   --project <path>
book remove  <book>    --force   --dry-run   --json   --project <path>
book rename  <book> <newName>   --force   --dry-run   --json   --project <path>
page rename  <page> <newName>   --book <b>   --force   --dry-run   --json   --project <path>
layer rename <layer> <newName> --pages <a,b>   --book <b>   --force   --dry-run   --json
             --project <path>
layer     --book <b>   --pages <a,b>   --json   --project <path>
layer add  --shape <new_rectangle|new_ellipse|new_text>   --image   --type <png|jpg>
           --parent <parent>
           --size <ss|s|m|l|ll|WxH>   --x <n>   --y <n>   --rotation <deg>
           --dummy-size <same>   --color <name|#rrggbb[aa]>
           --dummy-color <name|#rrggbb[aa]>   --action <key>=<value>   --asset <file>
           --no-dummy   --force   --book <b>   --pages <a,b>   --dry-run   --json   --project <path>
layer set  <layer> key=value…   --props-file <path>   --unset <key>…   --class <name>
           --asset <file>   --book <b>   --pages <a,b>   --dry-run   --json   --project <path>
layer get  <layer>   --class <name>   --summary   --content   --json
           --book <b>   --pages <a,b>   --project <path>
layer diff <layer>   --against <project>   --class <name>   --summary   --json
           --book <b>   --pages <a,b>   --project <path>
layer remove <layer>   --class <name>   --images
           --book <b>   --pages <a,b>   --dry-run   --json   --project <path>
command    --book <b>   --pages <a,b>   --json   --project <path>
command add <name>   --from <module.lua> | --actions <json> | --actions-file <path> | --empty
           --force   --book <b>   --pages <a,b>   --dry-run   --json   --project <path>
command set <name>   --from <module.lua> | --actions <json> | --actions-file <path> | --empty
           --book <b>   --pages <a,b>   --dry-run   --json   --project <path>
command remove <name>   --book <b>   --pages <a,b>   --dry-run   --json   --project <path>
command diff <name>   --against <project>   --pages <a,b>   --json   --project <path>
asset     [<book>] [<folder>]   --page <p>   --linked   --orphans   --folder <name>
           --json   --project <path>
asset show [<book>] [<folder>]   --folder <name>   --json   --project <path>
asset check [<book>]   --json   --project <path>
asset link <asset> [<layer>]   --class <c>   --book <b>   --pages <a,b>   --page <p>
           --type <short|long|sync>   --copy (planned)   --no-attach   --force   --dry-run   --json
asset unlink <asset> [<layer>]   --class <c>   --book <b>   --pages <a,b>   --page <p>
           --force   --dry-run   --json   --project <path>
asset sync [<book>]   --prune   --dry-run   --json   --project <path>
interact  [list]   --book <b>   --page <p>   --json   --project <path>
interact send <layer>   --book <b>   --page <p>   --class <c>   --table <t>
           --channel <n>   --num-taps <n>   --phase <p>   --x <n>   --y <n>
           --delta-x <n>   --delta-y <n>   --direction <d>   --id <n>
           --no-target   --settle-ms <n>   --url <base>   --path <p>   --timeout <s>
           --dry-run   --expect-events <e>   --expect-no-events   --json
interact sequence   --file <events.json> | --events '<json>'   (send flags)   --json
request   <method> <url>   --json-body <j> | --body <b> | --file <f>
           --header <h>   --timeout <s>   --fail   --json
screenshot [path]   --out <file>   --url <base>   --book <b>   --page <p>
           --timeout <s>   --json   --project <path>
record    [path]   --out <file>   --url <base>   --book <b>   --page <p>
           --fps <n>   --seconds <s> | --frames <n>   --keep-frames   --timeout <s>
           --force   --stop   --json   --project <path>
font      [list]   --json
font fetch   --font <name>   --target <dir>   --book <b>   --force   --dry-run   --json   --project <path>
psd       [new] <config.yaml>   --out <scene.psd>   --layers-dir <dir>   --size WxH
           --script <path>   --dry-run   --json   --project <path>
psd check <config.yaml>   --size WxH   --json   --project <path>
editor    [<noun> [<verb>] [<name>] [key=value…]]   --project <path>   --url <base>   --timeout <s>
           --book <b>   --page <p>   --layer/--class/--command/--asset <name>
           --dry-run   --json   --headless   --continue   --out <file>
version --json
help      [topic]   bare `kwik help` is the usage page; the §24 topics are commands,
           command <class.verb>, classes, class <name>
```

### Locating the Simulator

In order: `--solar2d <path>` → `KWIK_SOLAR2D_PATH` → the path remembered in the manifest →
the platform default. `doctor` prints every candidate it looked for when it finds nothing.

## Smoke test (~1 min, no side effects)

```bash
$K version ; echo "exit=$?"
$K help
$K doctor ; echo "exit=$?"          # outside a project: warns, exit 0
$K doctor --offline                 # same, skipping the GitHub check
$K setup --tools=print              # the optional tools' install blocks, exit 0
```

`doctor` should report `git is available`, your Simulator path, then
`warn . is not a kwik project`, and finish with `no problems found` / `exit=0`.

## Create a project (~1 min with `--no-exporter`, ~4 min without)

Run this **outside** the repo, in a scratch directory:

```bash
mkdir -p ./kwik-test && cd ./kwik-test
$K new MyBook --no-exporter ; echo "exit=$?"
```

Expected:

```
==> creating ./MyBook from https://github.com/Kwik-Dev/kwik5-project-template.git@develop
Cloning into './MyBook'...
 ok cloned ./MyBook (<sha>)                    <- 49c3676e or newer
 ok removed .github, img, UXP/kwik-exporter, .git
==> installing modules (downloads the latest plugin release)
Installation complete. Plugin version: 20260518-1743
 ok modules installed
 ok wrote .kwik/project.json
 ok initialised a fresh git repository
 ok project ./MyBook is ready
exit=0
```

Then check what it produced:

```bash
ls MyBook/                                       # .github, img, UXP/kwik-exporter are gone
cat MyBook/.kwik/project.json                    # template ref+commit, plugin tag
git -C MyBook status --porcelain                 # MUST be empty
git -C MyBook log --oneline                      # exactly one commit
ls MyBook/Solar2D/lua_modules/ | wc -l           # 40
ls -l MyBook/Solar2D/lua_modules/kwiksher/kwik.lua
```

`--git keep` keeps the template's history instead of creating a fresh initial commit. Its only
remote (`origin`, pointing at the template) is renamed to `template`, so a `git push` from the
new project can never target the template; add your own with `git remote add origin <url>`.

### Creating into a directory that already has files (`--force`)

Without `--force` a non-empty target is refused (exit 3). With it, the template is **merged**
in instead of cloned over, so nothing already there is touched:

```bash
mkdir -p ~/kwik-test/existing/img && echo mine > ~/kwik-test/existing/README.md
$K new Proj --dir ~/kwik-test/existing --force --no-exporter

# ==> merging the template into ... (existing files are kept)
#  ok added 11 missing top-level entries from 49c3676e
#     kept existing: README.md, img
#  ok removed .github
```

What is guaranteed:

- an existing top-level entry is **never overwritten, merged into or deleted** — your
  `README.md` and your `img/mine.png` survive, and an existing `img/` is not stripped (it is
  yours, not the template's)
- `.github/`, `img/` and `UXP/kwik-exporter/` are stripped only when the merge just added them
- an existing git repository is left alone: no commit is created in it, and its history is
  untouched — you commit the new files yourself
- if there is no repository yet, one is created and the initial commit covers everything

It cannot *replace* a file, including a stale template script — see [docs/ISSUES.md](docs/ISSUES.md) #22.

## Create a book and its pages

`kwik book` and `kwik page` port `Scripts/create_book.command` and
`Scripts/create_book_class.command`, without the shell scripts and without their
platform divergence. They lay down **code only**: no PSDs, images, audio or
video. Assets are yours (or a coding agent's) to copy in.

```bash
$K book                            # list the project's books
$K book MyBook                     # …with its pages, flagging any mismatch with index.lua
$K book new MyBook page1 page2     # a book skeleton + two pages (default layer: bg)
$K page MyBook                     # list one book's pages
$K page add MyBook page3           # add a page to an existing book
$K page add MyBook page4 --layer layers/rect_0.lua --class particles
```

`book new` creates the same book-level skeleton the Kwik editor's own
`create_book` does (`assets/audios/{long,short,sync/{en,jp}}`, `assets/fonts`,
`assets/images`, `assets/particles`, `assets/sprites`, `assets/thumbnails`,
`assets/videos`, `assets/www`, `commands/`, `components/`, `models/`). Each page
gets `components/<page>/{audios/{long,short,sync},groups,layers,page,timers,variables,joints}`,
`assets/images/<page>/`, `commands/<page>/`, `models/<page>/`, `<page>.lua`, and
the default `components/<page>/layers/bg.lua`.

`index.lua` is always **merged**, never replaced: new pages are appended in order
and existing ones are left alone. A hand-written `index.lua` the parser cannot
read is refused (exit 3) rather than guessed at; `--force-index` regenerates it
destructively.

### Book and page options

```
book new   <book> [<page>…]     page add   [<book>] [<page>…]
  --pages <a,b>   --layer <file.lua>[@<class>,…]   --src <same>
  --class <a,b>   --no-layer   --command <a,b>      --replace <from>=<to>
  --no-replace    --force      --force-index        --select
  --dry-run       --json       --project <path>
```

- **`--layer` is repeatable**, so one page can be created with all its layers in
  a single pass; the scene lists them in the order given:

  ```bash
  kwik page add animation blink \
    --layer ref/blink/layers/bg.lua \
    --layer ref/blink/layers/rect_0.lua@blink \
    --layer ref/blink/layers/ellipse_0.lua
  # layers = { { bg={} }, { rect_0 = { class= { "blink" } } }, { ellipse_0={} } }
  ```

  `@class,class` attaches classes to that layer. A bare `--class` (the scripts'
  spelling) attaches to the last `--layer`, which is what makes the single-layer
  `--layer x.lua --class button` form work unchanged.
- **`--layer`** is resolved absolute, else against the project root, else against
  `Solar2D/` (the scripts' working directory); the one that matched is printed.
  It is copied to `components/<page>/layers/<layer>.lua`, and the scene names it.
- **`--class`** is repeatable and comma-separated. For each name `c`, the sibling
  `<file-dir>/<layer>_c.lua` must exist; a missing sibling is exit 3 naming the
  exact path, never a half-built page.
- **`--command`** is repeatable and comma-separated; it fills the scene's
  `commands` list (it does not create the command module, which is code you or
  an agent writes). A **copied class's `M.actions` is checked** against that list before
  anything is written: an action naming a command the page does not list is exit 3, and one
  whose module and model `kwik command add` has not written yet is a warning (SPEC.md §19.9).
- Inside a class file the scripts' hardcoded rewrite is applied by default:
  `emitter_gemini.lua` → `<page>.json`. `--replace from=to` adds or overrides
  entries (`{page}` expands to the page name), and `--no-replace` disables it.
- **`--no-layer`** writes a bare skeleton with `layers = { }`.
- **`--select`** also points the Simulator at what was made by updating `env.book`
  (and `env.page`) in `Solar2D/main.lua`. It is opt-in because it edits a tracked
  file, and it is idempotent.
- **`--force`** overwrites an existing page's files. It never touches `index.lua`
  or `assets/model.lua`, and without it an existing page is reported and skipped.

**Book resolution** when no book is named: `--book` → `env.book` in
`Solar2D/main.lua` → the only directory under `Solar2D/App/` → exit 3 listing the
candidates.

### Removing a book or a page

```bash
$K page remove page2 page3 --book MyBook        # files + their index.lua entries
$K page remove page2 --book MyBook --dry-run     # the plan, writing nothing
$K book remove MyBook                            # detach: re-points main.lua, deletes nothing
$K book remove MyBook --force                    # detach and delete App/MyBook
```

`page remove` deletes `<page>.lua`, `components/<page>/`, `commands/<page>/`,
`models/<page>/` and `assets/images/<page>/`, and removes the page's name from
`index.lua`. It is **all-or-nothing**: the new `index.lua` is computed before
anything is deleted, so an unreadable `index.lua` (exit 3) or a page that is
neither on disk nor in `index.lua` (exit 3, naming the pages that exist) leaves
the book untouched. A page named only in `index.lua`, or only on disk, is handled
where it exists. No `.bak` file is written — git is the undo.

`book remove` mirrors the editor's own `delete_book`, which deletes nothing:
without `--force` it re-points `Solar2D/main.lua` at another book's first page (or
at the no-book state, `env.book = ""`, when it is the only book) and prints the
directory. `--force` deletes `App/<book>` and refuses (exit 3) when it is the last
book. `page delete` / `page rm` are aliases for `page remove`, and `book delete` /
`book rm` for `book remove`.

**Both say so in their output:** the exporter regenerates `<page>.lua`,
`components/<page>/layers/` and `index.lua` from the PSDs, so a page or book it
still exports comes back on the next export (SPEC.md §20.4, §20.5 Q19). What is
**not** export-owned — `commands/<page>/`, `models/<page>/`,
`assets/images/<page>/` — stays removed.

### Renaming a book, a page or a layer

```bash
$K book  rename MyBook ArtBook                  # App/MyBook -> App/ArtBook, env.book follows
$K page  rename page1 cover --book ArtBook      # the five paths, index.lua, env.page, references
$K layer rename hat cap --book ArtBook --pages page2   # files, _properties, assets, references
$K layer rename hat cap --book ArtBook --pages page2 --force   # accept the reported references
```

A rename is worth more than `mv` because it knows every reference, and the whole
plan is worked out and validated **before** anything moves:

- **Book** — `App/<book>` → `App/<newName>`, plus `env.book` in `Solar2D/main.lua`
  when it names that book (a book is loaded as `require("App." .. env.book …)`, so
  that is the only reference).
- **Page** — `assets/images/<page>`, `commands/<page>`, `components/<page>`,
  `models/<page>` and `<page>.lua`; the scene name in `index.lua` (edited in
  place); `env.page` when it selects that page; and every `<page>/<layer>`
  reference in the book — the shared-asset `name` the plugin derives `imagePath`
  from, the page's own layer files included.
- **Layer** — `layers/<layer>.lua`, its `_properties.lua` override, every
  `<layer>_<class>.lua` sibling, the scene key, the image with its `@2x`/`@4x`
  variants and the `path` class's `<layer>_Path_open.json`; then inside the
  layer's own files `M.properties.name`, `M.properties.target` and `imagePath`,
  and in the book a group's `members`, a joint's `bodyA`/`bodyB` and a command's
  `<layer>_<class>` animation key.

Every reference is found with the editor's **word boundary** rule (SPEC.md §21.1),
never a blind substring replace, and every hit is **reported** with its file and
line. A reference the command did not expect — a bare layer name in a group or a
joint — needs `--force`; without it the command prints the plan and exits 3, having
written nothing. A longer name that merely contains the layer's name
(`gp_hat_snowmn`, `hat_pivot`) is reported and **left alone**: renaming a group or
  a joint is a different operation (SPEC.md §21.6 Q26).

An **existing destination is always refused**, exit 3, with or without `--force`
(`App/<newName>`, `<newName>.lua`, `layers/<newName>.lua`, …), and so is a name that
is empty, contains `/`, `.` or whitespace, or is the old name itself. No `.bak`
file is written — git is the undo. `--dry-run` prints the whole plan (every move,
every rewrite, every hit) and writes nothing.

## Layer CRUD

`kwik layer` creates, lists, changes and removes layers. A layer draws one of two
things, and only one of them needs pixels:

| kind | runtime | needs an asset? |
|---|---|---|
| **shape** (default) | `components.kwik.layer_shape`, or `display.newText` for text | no — a vector |
| **image** | `components.kwik.layer_image` | `assets/images/<page>/<layer>.{png,jpg}` |

```bash
$K layer --book MyBook                                   # list a page's layers, in scene order
$K layer add star --book MyBook --pages page1 page2       # a rectangle, 960x640, tiled
$K layer add label --shape new_text --book MyBook --pages page1
$K layer add logo --image --book MyBook --pages page1 \
        --dummy-size l --dummy-color gray                 # no asset? a placeholder is generated
$K layer set star --book MyBook --pages page1 width=200 alpha=0.5
$K layer set hat --class linear --book MyBook --pages page1 duration=900 layerOptions.deltaX=40
$K layer set hat --class linear --book MyBook --pages page1 --props-file props.json
$K layer set star --book MyBook --pages page1 --unset alpha
$K layer remove star --book MyBook --pages page1
$K layer remove logo --images --book MyBook --pages page1
$K layer add en --parent readMe --book MyBook --pages button --class button   # a nested layer
$K layer get readMe/en --book MyBook --pages button      # a nested layer is addressed `parent/child`
$K layer remove readMe --book MyBook --pages button      # …and removing the parent takes the subtree
$K layer get star --book MyBook --pages page1            # path, size and digest of each file
$K layer get star --book MyBook --pages page1 --content  # …and the file itself
$K layer diff star --book MyBook --pages page1 --against <reference>   # line diff, built vs reference
```

- **`layer add` creates a shape by default** — a shape needs no asset, so it can always
  succeed. `--shape new_rectangle|new_ellipse|new_text` picks it; `--image` makes an image
  layer instead. `--size ss|s|m|l|ll|<WxH>` sets the geometry (`ss` is a fixed 64×64 swatch;
  `s`/`m`/`l`/`ll` are fractions of the canvas, 1920×1280 in landscape) and
  `--color <name|#rrggbb>` the fill. Generated layers **tile the
  page** (2×2 for the default `m`), so they do not stack; `--x`/`--y`/`--rotation` place one
  explicitly instead.
- **`--parent` nests a layer** under an existing top-level layer (SPEC.md §26). `kwik layer add
  en --parent readMe` writes `components/<page>/layers/readMe/en.lua` (and its class under the
  same directory, plus the parent's `index.lua` stub) and inserts the child into the parent's
  scene entry. The layer's address — and its class's `properties.target` — is `readMe/en`, so
  `set`/`get`/`diff`/`remove` all take that path (`parent/child`); `kwik layer remove readMe`
  takes the whole subtree with it.
- **From scratch is the default; importing an exporter's file is opt-in.** `--layer
  <file.lua>[@<class>,…]` copies an existing layer file and its class siblings, the same
  semantics as `page add --layer`. That is the only way the CLI ever reads an
  exporter-generated layer (`-- $weight=…`) — it never scans for them. `--json` reports
  `"source": "generated" | "exporter" | "file"`, and a run warns when the imported file is
  exporter-owned, because the next export rewrites it (`SPEC.md` §19.8.1). It is how the
  animation specs add the reference's exported layers to a page that already exists.
- **An image layer reuses what is there**: `assets/images/<page>/<layer>.png`, `.jpg` or
  `.jpeg` is used as it is. If there is none, a flat dummy is **generated** at 1x/2x/4x —
  `--dummy-size` (default `m`) and `--dummy-color` (default `magenta`, so an unreplaced dummy
  is obvious). `--no-dummy` refuses (exit 3) instead of placing a placeholder.
- **A `path` class gets its curve generated.** The runtime reads `path.filename` while building
  the layer and fails without it, so `kwik layer add --class path` writes
  `assets/images/<page>/<layer>_Path_open.json` (a small four-point curve around the layer)
  when the exporter's own curve is not there, and points the class at it — the same idea as a
  dummy image. An existing file is left alone.
- **`--class c` generates the class from the plugin's defaults**, and `--action <key>=<value>`
  (repeatable) binds one entry of its `M.actions` table. The plugin's `button` default leaves
  `onTap = ""`, so a generated button dispatches a *nameless* scene event; `--action
  onTap=actWitch` writes the action name the runtime relays to `UI.scene`.
- **A binding that does not resolve is refused** (exit 3): `--action onTap=actWitch` needs
  `actWitch` in the page's `commands` list *and* its `commands/<page>/actWitch.lua` +
  `models/<page>/commands/actWitch.json`; an empty `M.actions` value is only a warning, and
  only when the page has commands. `--json` carries those warnings as each page's `warnings`
  array (SPEC.md §19.9).
- **`layer set` writes the durable override**, `<layer>_properties.lua`, creating it when the
  page only has the generated layer. With `--class <name>` it writes the class file's
  `M.properties`, and `layerOptions.<key>` addresses `M.layerOptions`. Values are typed —
  `200` a number, `true` a boolean, `star` a string, `"3"` a forced string — and `--unset`
  writes `nil`.
- **`--props-file <path>` (alias `--props`) reads the properties from a file** instead of the
  argument list, for a long or reused set. Two forms: a **JSON object** with nested keys
  flattened by dots, or `key=value` **lines** with `#` comments and blanks ignored. An
  explicit `key=value` argument (or `--unset`) still wins over the same key from the file.

  ```jsonc
  // props.json
  { "duration": 900, "loop": 2, "layerOptions": { "deltaX": 40 } }
  ```

  ```properties
  # props.txt
  duration=900
  loop=2
  layerOptions.deltaX=40
  ```
- **`layer remove` deletes the code and the scene entry**; the image is **kept** unless
  `--images` is given, because an asset may be shared or expensive to regenerate. With
  `--class` only that class goes, and the layer stays.
- **`layer get` and `layer diff` look at the files, not the scene.** `kwik layer list`
  reports only which layers and classes a page *names*; a class file that is empty, or
  generated from a template that no longer renders what the runtime needs, looks identical
  there. `layer get <layer>` prints each file's path, size and a DJB2 digest (`--class c`,
  `--content`, `--json`), and `layer diff <layer> --against <project>` compares the layer's
  code, `_properties` and class files between two projects and prints a unified line diff for
  each one that differs. `diff` exits 0 either way; the summary says how many differ.
- **`--summary` compares meaning, not bytes.** `layer get --summary` prints the class's
  `M.properties` and `M.actions` read textually; `layer diff --summary` compares those maps, so a
  reformatted file with the same values is `identical` and each difference is `only here`,
  `only against` or `changed`. Both read **each project's own scene** for its class list and
  compare the union, so a class only the reference declares (or only this project does) is still
  reported rather than invisible.
- Every verb takes `--dry-run` and `--json`. `set` and `remove` need `--pages`; `add`
  defaults to every page in the book.
- A scene the CLI cannot read (`layers = { … }` missing) is **refused** (exit 3) rather than
  rewritten, and `remove` is all-or-nothing across pages.

### Nested layers (advanced)

A layer can live **inside** another one — the editor/exporter groups a set of translations this way
(the reference `interaction/button` page has `readMe` holding `en`, `ja`, `pt`, `sp`) — and the
runtime addresses the child by its **full path**, `readMe/en`. `kwik layer` reads, creates and edits
those layers; everywhere else a nested layer is just a layer named `parent/child`.

```bash
# one container per translated object, one child per language
$K layer add readMe --book MyBook --pages page1                 # the parent, a normal layer
$K layer add en --parent readMe --book MyBook --pages page1 --class text
$K layer add ja --parent readMe --book MyBook --pages page1 --class text
$K layer add pt --parent readMe --book MyBook --pages page1 --class text
$K layer add sp --parent readMe --book MyBook --pages page1 --class text

$K layer --book MyBook --pages page1                     # readMe, then readMe/en, readMe/ja, …
$K layer set readMe/en --class text --book MyBook --pages page1 fontSize=48
$K layer get readMe/en --book MyBook --pages page1 --content
$K layer diff readMe/en --against <reference> --book MyBook --pages page1 --summary
$K layer remove readMe/en --book MyBook --pages page1    # one child
$K layer remove readMe --book MyBook --pages page1       # the parent and every child
```

Everything lands beside the parent, named after the **basename**, and the child's class carries
`target = "readMe/en"`:

```
components/page1/layers/readMe/en.lua
components/page1/layers/readMe/en_text.lua
components/page1/layers/readMe/index.lua          the directory's module stub
assets/images/page1/readMe/en.png                  an image child's asset
```

Two rules to know:

- the parent must be a **top-level** layer, and must exist before its children; a child cannot be a
  parent (`--parent` takes a top-level name), so the CLI creates one level of nesting.
- a parent that holds children has **no class of its own** — a class clause and a child list are two
  different scene shapes. Put the class on the child (`--class …`), not on the container; the CLI
  refuses a class on a layer that holds children.

#### Nested layers in a group

A group is a separate scene entry — `components/<page>/groups/<group>.lua` — whose `members` list
names layers; the reference `page/group` has `members = { "ellipse_0", "rect_0" }`. `kwik layer`
does not manage that list (there is no `kwik group` verb), so a member is added by editing the file,
and a nested layer is named by its **path**:

```lua
local props = {
  name = "group0",
  -- a nested layer is its full path, the same address `layer get` uses
  members = { "readMe/en", "readMe/ja" },
  -- …
}
return require("components.kwik.page_group").set(props)
```

The editor's group panel writes the same list. (The CLI can generate a layer that *carries* the
`group` class — `kwik layer add myGroup --class group` — but it does not fill `members`.)

#### Multi-lingual books

A translated object is one parent per language set and one child per language, as above. The CLI
builds and edits the children; the **language switch** itself — the exporter/editor's
`father_lang.lua` (`class = "layer"`, which shows one child and hides the others) — is not a CLI
class: `kwik layer add … --class lang` is refused (`lang`, like `textinput`/`properties`, is not in
the generator's class catalog). The usual split is:

- the CLI creates the container and the language children, and attaches a supported content class
  to each child (`--class sync` for a synchronized sentence, `--class text`, `--class button`, …);
- the switch class comes from the editor/exporter — or is imported verbatim with `--layer
  <file.lua>` if you need to reproduce an exported one.

The `interaction/button` recipe is the canonical example: `test/specs/interaction/button_spec.lua`
builds the reference's `readMe/{en,ja,pt,sp}` from scratch with `layer add --parent`, and checks each
child's class carries `target = "readMe/en"` and the reference geometry.

### Command actions

A page's `commands` list names **ActionCommands** — the editor's `kwik/editor/action` shape
`{ name, actions = [ { command = "<class>.<verb>", params = { … } } ] }`, e.g. `animation.play`,
`audio.play`, `page.gotoPage`. Each name maps to `commands/<page>/<name>.lua` plus
`models/<page>/commands/<name>.json` (SPEC.md §19.10).

`book new` / `page add --command <name>[,<name>…]` record the names in the scene. `kwik command`
manages them afterwards:

```bash
$K command --book MyBook --pages page1               # list, with a module/model check
$K command add nextPage --book MyBook --pages page1 \
   --actions-file next.json                          # render from an action list
$K command add actEn --book MyBook --pages page1 \
   --from commands/page1/actEn.lua                   # or import a module verbatim
$K command set actEn --book MyBook --pages page1 \
   --actions '[{"command":"animation.play","params":{"target":"star"}}]'  # edit its actions
$K command remove nextPage --book MyBook --pages page1
$K command diff actEn --book MyBook --against <reference>   # module + model vs another project
```

- **`--actions <json>` / `--actions-file <path>`** renders `commands/<page>/<name>.lua` from the
  plugin's `actionX.lua` template and writes the model JSON. Every `<class>.<verb>` is checked
  against `M.commands` in the plugin's `resources/template/commands/model.lua` (the catalog the
  editor's action builder and the `actionX.lua` renderer agree on); an unknown one is exit 3
  listing what exists.
  The JSON is the bare action list or the editor's `{ name, actions }` object.
- **`--from <file.lua>`** is the opt-in import (like `layer --layer`): the module is copied
  byte-for-byte and its `ActionCommand.model` becomes the model JSON.
- **`--empty`** writes a command with no actions, for a hand-written `:execute`.
- **`command set`** re-renders the module and model from the new action list and leaves the scene
  entry alone — the editor's edit path. `add` is all-or-nothing across `--pages` and refuses
  (exit 3) unless `--force` when the command is already there; the list is a set.
- **`command diff <name> --against <project>`** prints a unified line diff for the command's
  module and its model between two projects, like `layer diff`. It reads both projects' files
  directly (so a command only one side has is still reported), takes `--pages` and `--json`, and
  exits 0 either way; the summary says how many files differ.

### Syntax help (`kwik help`)

The purpose is that an AI coding agent or a user can learn the **exact** syntax of a class's Lua
table or of a command action (JSON or Lua) without reading the plugin's source — the contract is
**[SPEC.md](SPEC.md) §24**. The plugin already ships both, so the CLI surfaces them rather than
inventing a second copy:

| What | Where it comes from |
| --- | --- |
| Action syntax | `M.commands` in `resources/template/commands/model.lua` — `{ class = { verb = { param = default } } }` |
| Class syntax | `components/pageX/<group>/defaults/<class>.lua` — the same table `layer add --class` renders |

Usage:

```bash
$K help                        # the usage page (project-free)
$K help commands               # every class.verb with its parameter defaults
$K help command animation.play # one action: params, defaults, the JSON form
$K help classes                # every class the plugin ships, with its group
$K help class linear           # the Lua table a `layer add --class linear` writes
```

`commands`/`command` read the same catalog `command add --actions` validates against, so help and
validation cannot disagree; `class` reuses `lib/classes.lua`, so what help prints is what the CLI
generates. `--json` is the machine form for agents. `commands/model.lua` is deliberately the
source of truth rather than the rendering template `actionX.lua` (a Mustache renderer with no
defaults) or the editor's unrelated `editor/action/_model.lua`.

## Asset library (`kwik asset`)

> **`list`, `show`, `check`, `link`, `unlink`, `sync` and the `--asset` shortcut on
> `layer add`/`layer set` are implemented, including the page-level `link --class audio` form.**
> `check` never writes and exits 3 when it finds anything; `sync` repairs.

A book's **asset library** is `Solar2D/App/<book>/assets/` — `audios/{short,long,sync}`, `videos`,
`particles`, `sprites`, `www`, `images/<page>`, … — plus `Solar2D/App/<book>/assets/model.lua`,
the map of which page and layer uses which file. A class that plays or displays an asset names it
in its own properties (`url`, `filename`); `model.lua` records the link in the other direction.
The CLI's `kwik asset` is the console version of the editor's asset panel: it scans the folder,
and sets a chosen file on a layer.

```bash
$K asset --book MyBook                          # every asset file, grouped by folder
$K asset videos --book MyBook                   # just one folder
$K asset --book MyBook --linked                 # …and what each file is used by (page/layer)
$K asset --book MyBook --orphans                # only the files nothing references

$K asset show --book MyBook                      # what model.lua records: name, path, links
$K asset check --book MyBook                     # broken / dangling / unlinked / stale / duplicate

# choose a video from the table and set it on a layer — the console asset panel
$K asset link kwikplanet.mp4 rect_0 --class video --book MyBook --pages video
$K asset link Thunder.wav --class audio --type short --page page1 --book MyBook

$K asset unlink kwikplanet.mp4 rect_0 --class video --book MyBook --page video
$K asset sync --book MyBook                      # reconcile model.lua with the code + files
$K asset sync --book MyBook --prune              # …and drop entries nothing references
```

- **`asset` (bare) lists the files, not the model.** The scan is the editor's own: it skips
  `*.lua`, `*.json`, `*@2x*`, `*@4x*` and dotfiles, and splits `audios/` into short/long/sync.
  `particles/` is the exception — there the `.lua` emitter is the asset. It reads no Lua, so it
  works even before `model.lua` exists.
- **`<asset>` may be a bare filename, a path under `assets/` (`videos/kwikplanet.mp4`), or an
  absolute path.** A bare name that matches more than one file is refused (exit 3) and lists the
  candidates; add the folder or the full path to disambiguate. `--copy` (planned) copies a file
  from outside `assets/` in, which will be the one place this command writes a media file.
- **`asset link` does what the editor does**: it writes the class file (generated from the
  plugin's defaults when it is new, edited in place when it exists), attaches the class in the
  scene, and records the page/layer link in `<book>/assets/model.lua` — removing the layer from
  any other entry of the same kind, because a layer plays one asset per class.
- **Where each class records its asset** (verified against the sample books): `video` →
  `properties.url = "videos/<name>.mp4"`; `particles` → `properties.filename = "particles/<emitter>.json"`
  (or `.lua`), the emitter, not the texture; `sprite` → `properties.filename = "sprites/<name>.png"`
  (the texture, with its `sheetInfo` `.lua` beside it); `web` → `properties.url = "pages/app/index.html"`
  (resolved under `assets/www/`, subpaths allowed); `sync` →
  `audioProps.filename = "sync/<sub>/<name>.mp3"` and `textProps.sentenceDir = "sync/<sub>/<name>"`;
  `video_png` → a folder of numbered frames, recorded as
  `{ name = "my_png_seq", path = "videos/my_png_seq" }` with `properties.url` = the folder.
  **Audio** is a page component, not a layer: it is `components/<page>/audios/<type>/<name>.lua`
  plus the name in the scene's `components.audios.<type>` list, so it takes `--page` and
  `--type short|long|sync` instead of a layer, and the model link is `{ page = … }` with no
  `layers`. A `sync` language folder is preserved in `properties.folder` (`sync/en`).
- **The easy path is `--asset` on `layer add`/`layer set`**, which links in the same pass it
  creates or edits the class:

  ```bash
  $K layer add rect_0 --class video --asset kwikplanet.mp4  --book MyBook --pages video
  $K layer set rect_0 --class video --asset logo_393645.mp4 --book MyBook --pages video
  ```

  `layer add` writes the class with the asset already in it; `layer set` re-points an existing
  one ("choose a different video for this layer"). Both update `model.lua`, and produce exactly
  what `kwik asset link` would. `--asset` needs `--class`, is exit 1 with `--image`/`--shape`/`--layer`
  (where it cannot mean anything), and when the named class does not reference an asset it warns
  and is ignored.
- **`asset check` reports without writing.** It flags `broken` (an entry's file is gone),
  `dangling` (a link to a page/layer that no longer exists), `unlinked` (a class names an asset
  `model.lua` does not have), `stale` (nothing references the entry/link) and `duplicate`
  (two entries with one key, or a layer in two entries of a section). Exit 3 when anything is
  found — the consistency check the editor never had.
- **The model writer is textual at the section granularity.** `link`/`unlink`/`sync` re-render only
  the section they edit and splice it back, so every other section survives byte-for-byte and entry
  order is kept; a field the writer does not model is carried over. A `model.lua` that does not
  parse is exit 3 with the line to fix, like `index.lua`.
- **`asset sync` repairs `model.lua`** after a hand edit, an export or a merge: it reads the
  scenes and class files, adds the entries/links that are missing (`missing`), reports entries
  whose file is gone (`broken`, exit 3) or that nothing references (`stale`), and — only with
  `--prune` — drops those. Without `--prune` it adds only and prints what it would drop. It merges
  the file textually, like `index.lua`, and (re)fills the `images`/`fonts`/`thumbnails` sections as
  plain file lists (`links = {}`), which are never link-checked.
- **One writer at a time.** The Kwik editor re-renders `model.lua` whole from a template that
  carries only `videos` (SPEC.md §23.1.2), so it must be told to leave the file alone while the
  CLI owns it: `env.props.assetModelWrite = false` in `Solar2D/main.lua`. Until that flag ships,
  `kwik asset check` warns rather than pretending the sections survive.
- **Nothing is deleted.** `unlink` only removes the reference; a media file may be shared or
  expensive to regenerate, so `asset` has no delete verb.
- Every verb takes `--json`; `link`/`unlink`/`sync` also take `--dry-run` and are all-or-nothing
  across the selected pages and `model.lua`. `check` never writes and is the report that exits 3
  on any finding; `sync` exits 3 only while a `broken` entry remains (i.e. unless `--prune`).

## Interaction dispatch (`kwik interact`)

The Kwik Simulator's server exposes an interaction endpoint that receives an event for a named
scene layer and synthesizes the matching pointer/touch event onto it, so the layer's button, drag,
swipe, … fires exactly as it would from real input
(`Solar2D/lua_modules/kwiksher/kwik/server/SPEC_interaction_endpoint.md`). `kwik interact` lists
the layer objects a project has and dispatches one event at them.

`interact list` reads the **local project** (the same scenes `kwik layer` reads), so it works while
the endpoint is under construction:

```bash
$K interact list --book interaction --page button
$K interact list --json
```

`interact send` builds the endpoint's request body and POSTs it to
`<base>/api/interaction/dispatch`:

```bash
# tap the kwkwitch button on the reference interaction/button page
$K interact send kwkwitch --book interaction --page button

# channel is tap by default; touch/swipe/accelerometer/release/select/alt/control/rightClick are the rest
$K interact send ellipse_0 --book interaction --page drag --channel touch --phase began --x 960 --y 640
$K interact send readMe/en --channel release
$K interact send kwkwitch --table layerTable --channel select

# print the request body and send nothing (endpoint still under construction)
$K interact send kwkwitch --dry-run --json

# ordered list for drag/swipe, from a file or a literal
$K interact sequence --file drag.json        # {"events":[…],"stepMs":50}
```

- `--url <base>` (default `http://127.0.0.1:9090`) points at a live Simulator or a stub; a URL
  that already names a route is used as it stands. `--path` overrides the route.
- `--page` defaults to the page in the same book that declares the layer, which is what `list`
  is for.
- `--no-target` sends the event with no `event.target`; the endpoint injects the layer by default
  because the interaction classes read their properties through it.
- `--expect-events` fails (exit 3) when the dispatch fired nothing — the endpoint's
  silent-failure mode has no other symptom. `--expect-no-events` is the inverse. A nameless scene
  event (`sceneEvents = [""]`, a class bound to an empty action) is not evidence in either
  direction.
- A `success: false` body is exit 3; an unreachable endpoint is exit 4 (SPEC.md §13).

The command needs the Simulator's HTTP server: `env.props.httpServer = true` in `Solar2D/main.lua`
(`kwik run --http-server` sets it), started with the refresh watcher off. Without it, `--url` at a
stub is the way to exercise the CLI.

### Generic request (`kwik request`)

`kwik request` is the raw HTTP verb behind `interact`, useful for `/hprint` and other routes:

```bash
$K request POST http://127.0.0.1:9090/hprint --json-body '"hello"'
$K request GET  http://127.0.0.1:9090/app --json
$K request POST http://127.0.0.1:9090/api/interaction/dispatch \
   --json-body '{"layer":"kwkwitch","channel":"tap"}' --json
```

- `--json-body <json>` parses and re-encodes the body and sets `Content-Type: application/json`;
  `--body <text>` sends it verbatim; `--file <path>` reads it (`.json` is treated as JSON).
- `--header <name:value>` is repeatable. `--timeout <seconds>`. `--fail` exits 3 on a non-2xx.
- `--json` prints `{status, ok, headers, body}`; otherwise the body is printed.

**Testing without the endpoint.** The Go unit tests (`go test ./...`) start a stub HTTP server with
`httptest`, point `interact send --url <stub>` at it, and assert the method, path, `Content-Type`
and JSON body the CLI sent, plus the exit codes for a failed dispatch, a silent dispatch and an
unreachable one. See `test/go/interact_test.go` and `host/http_test.go`. `./kwik test` also runs
`test/specs/interaction/dispatch_spec.lua`, which drives the **reference** `interaction/button`
page (`kwkwitch`, `readMe/en`) through a Python stub endpoint and follows the endpoint spec's
T1–T11 cases; it skips without the sample-books checkout or `python3`, and it never needs a live
Simulator.

### Screenshot (`kwik screenshot`)

Save what the Simulator is showing, for UI inspection (by a human or an AI):

```bash
$K screenshot test/sample-books --book interaction --page button
# -> .kwik/logs/screenshot.png

$K screenshot test/sample-books --out /tmp/button.png --json
```

The capture happens **inside** the Simulator — its server's `GET /api/screenshot` does
`display.captureScreen` — so it needs no Screen Recording permission, no window id, and returns
exactly the stage pixels (no window chrome). `--book`/`--page` select and render the page first,
because a cold Simulator shows the previous page. Exit 3 when the server does not return a PNG,
exit 4 when it is unreachable. The route lives in the plugin (`kwik/server/index.lua`).

### Simulator recording (`kwik record`)

> Implemented (ROADMAP 3.2–3.3). The contract is **[SPEC.md](SPEC.md) §25**; the design background
> is [`docs/HANDOFF-recording.md`](docs/HANDOFF-recording.md).

Record the Simulator to a video so an animation or interaction can be reviewed (and analyzed by
an AI) afterwards. Like `screenshot`, the capture happens **inside** the Simulator — its server
captures a frame on a timer for `GET /api/recording/{start,stop,status}` — and the CLI reads the
PNGs and assembles them with `ffmpeg`. No Screen Recording permission, no window chrome, exact
stage pixels.

```bash
$K record test/sample-books --book animation --page blink --fps 15 --seconds 3 --out /tmp/blink.mp4
$K record --stop                         # stop and report a hand-run recording (no assembly)
$K record --book animation --page blink --frames 60 --keep-frames --json
```

- `--seconds <s>` (default 5) or `--frames <n>`; `--frames` wins. `maxFrames` is capped at 1800.
  `--fps` defaults to 15 (60 will drop frames — `captureScreen` is synchronous).
- Default `--out` is `<project>/.kwik/logs/recording.mp4`; an `.mov` output keeps H.264 in mov.
  Missing `ffmpeg` is exit 3 with the frames kept (the directory is named).
- `--json` prints `{path, frames, fps, requestedFps, seconds, bytes, frames_dir}`; the effective
  `fps` and `frames` are reported, so dropped frames are visible but not a failure.
- The frames are deleted after a successful assembly unless `--keep-frames`. Exit 3 when the
  server or `ffmpeg` fails, exit 4 when the server is unreachable.
- **`kwik test test/e2e --record`** records every e2e page: `--record` (with `--record-fps`, default
  15, and `--record-hold`, default 2 s) makes `test/e2e/e2e_support.lua` record each page around its
  `kwik run` and write `<project>/.kwik/logs/record/<page>.mp4`. The e2e result is unchanged; a
  failed recording is a warning, not a page failure.

## Icons (`kwik icon`)

One square source image becomes the layered Photoshop master **and** the whole
icon set: 10 iOS icons + `Contents.json`, Android `< 26` legacy and `>= 26`
adaptive (foreground pre-scaled into the 66/108 safe zone, `ic_launcher.xml`,
`values.xml`), 3 iOS launch images, the 1536 splash, 8 desktop PNGs + the
`iconutil` iconset + `.icns` + `.ico`, and (opt-in) the store trio.

```bash
kwik icon list                                     # the target matrix, offline
kwik icon new art/app-icon.png --out Photoshop/icon # masters + every image
kwik icon render Photoshop/icon                    # re-cut after a Photoshop edit
kwik icon check Photoshop/icon                     # sizes + the iOS no-alpha rule (exit 3)
kwik icon install Photoshop/icon                   # copy into Solar2D/
```

The PSD is the source of truth: reserved layer names `background`, `icon`
(required), `foreground` (Android ≥ 26) and `splash`; `_`-prefixed or hidden
layers are guides the renderer ignores. Edit `icon.psd` in Photoshop, run
`render`, and every image follows. `new` writes `Photoshop/icon/icons.json` (the
frozen plan), which is what `render`/`check`/`install` read.

`new` places the artwork with `--fit contain` and `--padding 10` by default
(letterboxing is the most common icon mistake); `--fit cover` fills the square,
`--background <#rrggbb|none|<image>>` sets the plate, `--mask rounded|squircle|circle`
rounds the desktop/legacy-Android icons only (iOS and the adaptive foreground are
masked by the OS), and iOS icons are flattened opaque unless `--no-ios-opaque`.
`new`/`render`/`install` take `--dry-run`, `--json` and `--force`; `check` is
native (no Python) and exits **3** on any finding.

Requires `python3` with `pip3 install pillow numpy psd-tools` — the same
toolchain `kwik psd` needs (`kwik doctor` checks it), plus `iconutil` for `.icns`
on macOS. Without Pillow, `kwik icon list` and `kwik icon check` still work.

## The optional toolchain (`kwik doctor`, `kwik setup`)

Four tools sit outside a book build and none of them is a prerequisite — but each is needed by
*some* command, so both commands name them instead of letting a command fail later:

| tool | what it gates | without it |
| --- | --- | --- |
| **ffmpeg** | `kwik record`, `ogv` output | `record` exits 3 with the frames kept; `ogv` refuses |
| **ffprobe** | durations in the `kwik asset` HTML report | the report omits durations, with a warning |
| **python3** + `psd-tools pillow pyyaml numpy` | `kwik psd new`, `kwik icon` | both exit 8 with the pip line to run |
| **iconutil** (macOS only) | the `.icns` half of `kwik icon` | the iconset is kept and the `.icns` is skipped |

**`kwik doctor` reports, `kwik setup` asks.** Doctor is read-only and prints each tool beside the
command it gates:

```bash
$K doctor
  ...
 ok ffprobe 6.1.1 is available (durations in the kwik asset report)
warn ffmpeg 6.1.1 at /opt/homebrew/bin/ffmpeg has no theora encoder: ogv output is unavailable
    stock Homebrew ffmpeg no longer ships libtheora; install ffmpeg-full (RVC.3b)
    `kwik record` still works; only `ogv` needs theora
```

An `ffmpeg` without a theora encoder is **not** "ffmpeg ✓": `ffmpeg -encoders` decides whether `ogv`
is available, so the row says what is wrong and why. `--json` carries the same facts twice — a
`checks[]` row per tool, and a `tools[]` array with `status` (`ok`/`missing`/`wrong`), `reason`
(`no-theora`, `no-packages`, `no-run`), `path`, `version` and, for Python, `source`
(`venv`/`path`). A missing tool is a **warn**, never a failure: it does not make `doctor` exit 2.

```bash
$K setup --tools=print      # every block, nothing run, exit 0
$K setup --tools=skip       # nothing installed; says what degrades
$K setup                    # asks about each tool it did not find
```

Setup asks one question per tool and runs nothing until you answer:

```
  ffmpeg is not installed — `kwik record` and `ogv` output need it.

  ▸ 1  install it now    brew install ffmpeg-full          (no sudo)
    2  print the command, I'll run it
    3  skip — record and ogv stay unavailable; everything else works
```

- **`install it now` exists only where the install needs no privileges** — Homebrew, `winget`, and
  Python into `~/.kwik/venv`. Where it would need root (`apt`, `dnf`, `pacman`) there is no menu
  entry that runs it: the block is printed and the run stops.

  ```
  ffmpeg is not installed, and installing it here needs root.
  Run this, then `kwik doctor` will see it:

      sudo apt install ffmpeg
  ```

  `kwik` never asks for your password, never pipes a script to a shell, and never retries the check
  on its own.
- **Python goes into `~/.kwik/venv`**, never the system interpreter
  (`python3 -m venv ~/.kwik/venv && ~/.kwik/venv/bin/pip install psd-tools pillow pyyaml numpy`).
  `kwik doctor` prefers that venv over `PATH` and says which one it used.
- **`skip` is always enough.** Nothing here is needed to build, render or run a book; a skipped
  tool only narrows what the CLI can do.
- **`--print-install`** prints the same blocks (`--tools=print`), so what you paste is what is
  tested. `KWIK_NO_DOWNLOADS=1` means `skip`.
- One question per install, not per tool: `ffprobe` ships with `ffmpeg`, so an install that covers
  both is asked once.

Exit codes: **0** done (including "everything skipped"), **1** usage — or `--tools=install` on a
machine whose installs all need root, which prints the block instead of running it — and **8** when
an install step failed (the failing step is printed and the tool stays missing).

> `kwik setup` currently asks about this toolchain only. The local backend half of setup
> (Guaardvark / ComfyUI, model weights) is specified but not built; see SPEC.md §30.4.

## Run, inspect, update

```bash
$K doctor MyBook ; echo "exit=$?"        # all ok, exit 0
$K update MyBook --dry-run               # would install the newest plugin release, exit 0
$K update MyBook                         # idempotent: "modules are up to date (20260518-1743)"
$K update MyBook --exporter              # also refresh the .ccx
$K run MyBook ; echo "exit=$?"
```

`kwik run` returns as soon as the Simulator is started, and writes the Simulator's output
to a fixed path inside the project:

```
<project>/.kwik/logs/simulator.log
```

Inside the Simulator the Kwik editor should load, and its **Skins** menu should list
`KwikEditorLandscape`, `KwikEditorLandscape2x`, `KwikEditorPortrait` and
`KwikEditorPortrait2x`.

Three modes, because different callers need different things:

| Mode | Output goes to | Returns |
|---|---|---|
| default | `.kwik/logs/simulator.log` | immediately |
| `--follow` | the terminal **and** the same log (tee'd) | when the Simulator exits |
| `--console` | the Simulator's own GUI console window | immediately |

So a coding agent can launch a project and then read the log — the path is fixed, so it
never has to be discovered or parsed out of output:

```bash
$K run MyBook
cat MyBook/.kwik/logs/simulator.log
```

A human can watch it live:

```bash
$K run MyBook --follow      # streams to the terminal; Ctrl-C detaches
# or
$K run MyBook && tail -f MyBook/.kwik/logs/simulator.log
```

`--follow` keeps working after Ctrl-C: only the CLI detaches, the Simulator keeps running.
Note that `--console` sends output to the Simulator's window, so the log stays nearly empty
in that mode. The log is rewritten on every run (not appended), and `.kwik/logs/` is added
to the project's `.gitignore` so a run never dirties `git status`.

The log file exists the moment `run` returns, but the child's first output lands a moment
later — an agent should read it after a short pause, or poll for content rather than assume
an empty file means failure.

### Editor mode (`--editor`)

Book development needs more than a bare launch, and
`kwik5-sample-books/Scripts/startSolar2D.command` already encodes that workflow, so
`--editor` reproduces it instead of inventing a second one:

```bash
$K run MyBook --editor --scale 2x      # KwikEditorLandscape2x, main.lua scale set to 2
$K run MyBook --editor --singleton     # stop running Simulators first
$K run MyBook --editor --refresh off   # disable relaunch-on-resource-change
$K run MyBook --editor --follow        # the foreground variant, streamed + logged
$K run MyBook --editor --open-log      # open the log in VS Code when it starts
```

| What it does | Flag |
|---|---|
| `defaults write …relaunchSimulatorOptionForResourceChangeNotification -int 1\|2` | `--refresh on` (default) / `--refresh off` |
| `-scale 1x`/`2x` → skin `KwikEditorLandscape` / `KwikEditorLandscape2x` | `--scale` (default `1x`) |
| patches the first `scale = N` in `Solar2D/main.lua` | implied by `--scale` |
| `pgrep` + `kill` running Simulators | `--singleton` |
| launches with `-skin <skin>` | implied |
| `osascript` brings the Simulator forward | on by default, `--no-activate` to skip |
| `code "$LOG"` | `--open-log` (opt-in) |

Three things to know before using it:

- **It edits `Solar2D/main.lua`**, a tracked file, whenever the scale differs — so
  `git status` will show it. It is idempotent: same scale, no write.
- **`--refresh` writes a machine-wide macOS default**, not a project setting.
- **`--singleton` kills Simulator processes** on this machine (only ones whose command line
  matches the Simulator binary).

`--scale` implies `--editor`. `--skin` also works on its own, so a bare run can take a skin
without the rest of the workflow. The log path stays `.kwik/logs/simulator.log` rather than
the script's `tmp.log`; pass `--log-file tmp.log` if a tool expects that name.

### Enabling the HTTP server (`--http-server`)

The live commands — `kwik interact`, `kwik screenshot`, and `kwik editor`'s live rows — need
the Simulator's HTTP server, which the template ships off. `--http-server` flips the first
`httpServer = <bool>` in `Solar2D/main.lua` (the template's editor branch) to `true` before
launch:

```bash
$K run MyBook --http-server          # then interact/screenshot work without a hand edit
$K run MyBook --editor --http-server # composes with the editor workflow
```

It is a project edit, so it happens only when asked, is idempotent (a second run writes
nothing), and refuses a `main.lua` with no `httpServer = <bool>` assignment (exit 3) rather
than launching with a silently unreachable endpoint.

## Exit codes

| Code | Meaning |
|---|---|
| 0 | success |
| 1 | usage error / unknown command |
| 2 | `doctor` found a failure |
| 3 | target exists / conflict (`--force` merges into it without overwriting) |
| 4 | network / GitHub API failure |
| 5 | release has no usable plugin asset |
| 6 | `git` missing or clone failed |
| 7 | Simulator not found |
| 8 | module install failed |
| 9 | not a kwik project (no manifest) |
| 10 | internal error (a CLI bug — please report it) |

`doctor` exits **2** only for a real failure (git, the Simulator, the project, the release): a
missing optional tool is a warn. `setup` exits **1** when you asked it to install and the only
install needs root (it printed the block instead).

Every failure prints the cause and the next command:

```bash
$K new MyBook       ; echo "exit=$?"   # 3  target not empty
$K new T2 --dry-run ; echo "exit=$?"   # 0  prints the plan, touches nothing
$K new Bad --branch nope ; echo "exit=$?"   # 6  clone fails
$K new              ; echo "exit=$?"   # 1  no name
$K bogus            ; echo "exit=$?"   # 1  unknown command
$K run /tmp         ; echo "exit=$?"   # 9  not a kwik project
$K update /tmp      ; echo "exit=$?"   # 9
$K version --json
$K doctor MyBook --solar2d /nonexistent ; echo "exit=$?"   # 2
```

Worth trying on purpose — a broken template script is *diagnosed* rather than reported as a
network error:

```bash
$K new Broken --template https://github.com/Kwik-Dev/kwik5-project-template.git \
              --branch 20260513-1931
```

## Automated tests

```bash
go test ./...                           # expect: ok / ok
go test ./... -v                        # 94 cases (including subtests)
go test -run TestCopyTree -v ./host     # a single group
go vet ./...

# lunatest specs (the library the Solar2D projects bundle), run by the CLI itself
./kwik test
./kwik test test/specs/animation_spec.lua --verbose
```

`go test` coverage: the host syscall surface (`fs.copy_tree` merge semantics, `exec` exit
codes, `cwd`, env-override precedence, `spawn`, JSON encoding rules, Simulator/skins
discovery) and the Lua contracts (`lib/args` parsing, the manifest round trip, the exit-9
structured failure, `cli.main` dispatch and exit codes, `PreloadLua` from `--lua-dir`, and
`lib/scaffold`: index parsing/merging, scene rendering, the class-sibling rule, multi-layer
pages, the no-overwrite and dry-run rules).

The `test/specs/` recipes and the `test/internal/` tests are lunatest specs run headlessly by
`kwik test`. They drive the CLI's own dispatch (`cli.main`) and reproduce
`kwik5-sample-books/Solar2D/App/animation` and `…/interaction` end to end — see
[test/README.md](test/README.md).

## Development

The Lua scripts are embedded in the binary, so iterate on them without rebuilding:

```bash
$K --lua-dir lua version      # runs lua/ from disk instead of the embedded copy

# prove it: edit a message, rerun, no build step
sed -i '' 's/print("kwik " .. version)/print("DEV kwik " .. version)/' lua/commands/version.lua
$K --lua-dir lua version
git checkout lua/commands/version.lua
```

Go changes still need `go build ./cmd/kwik`. `--lua-dir` validates its argument:
`--lua-dir /nope` fails with a clear message and exit 10.

Layout:

```
cmd/kwik/main.go   Go host: VM, embed, preload, exit code
host/              exec.go fs.go http.go platform.go json.go host.go
preload.go         embeds lua/ and registers the modules
lua/cli.lua        dispatch + exit-code contract
lua/lib/           args log shell project sim release
lua/commands/      new update run doctor version help
test/go/           Go unit/contract tests (embed, scaffold, interact, …)
SPEC.md            locked decisions, verified background, open questions
```

## Notes and rough edges

- **`new` installs natively.** Module installation runs `kwik install` (the CLI's own installer:
a pinned/digest-verified release, `Solar2D/lua_modules`, the 4 global skin files, and the
recorded `plugin.digest`). There is no script installer any more — the template's `update_kwik.sh`
/ `.bat` were retired and passing `--installer` is a usage error. The skins go to
`~/Library/Application Support/Corona/Simulator/Skins`.
- **The `.ccx` and the run log are gitignored.** `kwik new` appends `UXP/*.ccx` (the ~25 MiB
exporter bundle) and `.kwik/logs/` to the project's `.gitignore` before the initial commit, so
neither lands in git and `kwik update --exporter` / `kwik run` never dirty the tree. The
**manifest stays tracked**: `kwik update` reporting `.kwik/project.json` as modified is accurate,
since it records the plugin tag and digest.
- **The plugin tarball is published manually.** `kwik5-project-template`'s release workflow
  does not build or upload it, so a future release can omit it; `doctor` and the failure
  diagnosis both catch that case.
- **Platform support** (SPEC §12): macOS is the primary, verified target. Windows is covered by
  the native installer (`kwik.archive.extract`), but has not been exercised on the ground. Linux is
  unsupported.
- **`kwik run` launches the Simulator detached.** The launch path is verified with a
  stand-in command (`--solar2d /bin/echo`): the log captures the exact argv, `--follow`
  streams and tees, and the tree stays clean. What has *not* been observed is the Simulator
  actually rendering a project.

## History

The template's `update_kwik.sh` / `.bat` searched release metadata for `plugin-kwik.tgz`,
but the asset has been named `kwik5-plugin.tgz` since release `20260325-2036`, so the
installer could not work. That is fixed in `kwik5-project-template` commit `49c3676`, which
`kwik new` now requires. Details in SPEC.md §3.
## Licence

MIT — see [`LICENSE`](LICENSE). The `kwik` CLI, the runtime plugin, the project template, the
exporter and the sample books are all free and open source; the paid product is Kwik Cloud, the
GPU compute you cannot run yourself.

Third-party code that ships inside the binary is attributed with its own header or licence file:
`share/scripts/*` (bundled Python helpers), `test/lunatest.lua` (BSD, Adrian Vokes) and
`share/scripts/btree_templates/lustache.lua` (MIT, Olivier Laviale).

## The cloud beta

Kwik Cloud is metered GPU time, and it is in beta. A seat is 100 sandbox credits that cost nothing —
test card `4242 4242 4242 4242`, Polar's sandbox, so no card is charged and nothing you make there
exists in production. Ask with the [**Beta access** issue
form](https://github.com/Kwik-Dev/kwik5-CLI/issues/new?template=beta_access.yml).

## Documentation

The manual is [`Kwik-Dev/kwik5-document`](https://github.com/Kwik-Dev/kwik5-document) — install,
first book, cloud, local backend, media specs, troubleshooting. `SPEC.md` in this repository is the
contract the code answers to: CLI surface, exit codes, the manifest, the script and release model.

## Build and test

```bash
make check          # build + go vet + go test ./... + ./kwik test (the Lua specs)
make build          # → ./kwik
```

Go 1.26 or newer. The Lua half runs on the embedded `gopher-lua`, so no Lua install is needed; the
bundled Python under `share/scripts/` runs against the CLI's own venv (`~/.kwik/venv`), never the
system interpreter (D19).

## Install

```bash
curl -fsSL https://raw.githubusercontent.com/Kwik-Dev/kwik5-CLI/main/install.sh | sh
# or, with a Go toolchain
go install github.com/Kwik-Dev/kwik5-CLI/cmd/kwik@latest
```

## Contributing

See [`CONTRIBUTING.md`](CONTRIBUTING.md) and [`CODE_OF_CONDUCT.md`](CODE_OF_CONDUCT.md).
Questions about *using* Kwik belong in the manual: https://github.com/Kwik-Dev/kwik5-document. A vulnerability goes
to [`SECURITY.md`](SECURITY.md), never to a public issue.

## Licence

MIT — see [`LICENSE`](LICENSE). Everything the customer runs is free and open source (D2). The paid
product is **Kwik Cloud**: GPU time and the credit ledger, the one part a laptop cannot fake (D3).
