# kwik5-CLI

`kwik` creates and runs Kwik 5 Solar2D projects. It turns a name into a working,
runnable project with the Kwik modules installed, then keeps it updated:

- clone `kwiksher/kwik5-project-template` (`develop`, `--depth 1`) into a folder you name
- strip what a user's project doesn't need (`.github/`, `img/`, `UXP/kwik-exporter/`)
- install the Kwik modules by running the template's own `update_kwik.sh` / `.bat`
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

## Build

```bash
cd kwik5-CLI
go build -o kwik ./cmd/kwik

K=$PWD/kwik    # shorthand used throughout this document
```

## Commands

| Command | What it does |
|---|---|
| `kwik new <name>` | create a project from the template |
| `kwik update [path]` | re-install/update modules (and optionally the exporter) |
| `kwik run [path]` | launch `Solar2D/main.lua` in the Simulator, logging its output |
| `kwik doctor [path]` | check the environment, the project and the release channel |
| `kwik version` | print CLI/host/project versions |
| `kwik help` | usage |

Aliases: `init` → `new`, `sim`/`open` → `run`.

All commands except `new`, `version` and `help` require a project created by `kwik new`
(a directory containing `.kwik/project.json`), otherwise they exit 9.

### Flags

```
new     --dir <path>   --branch <ref>   --template <url>   --git <reinit|keep|none>
        --no-modules   --no-exporter    --force            --dry-run   --json
update  --exporter     --dry-run
run     --solar2d <path>   --console   --follow
doctor  --solar2d <path>   --offline
version --json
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
==> creating ./MyBook from https://github.com/kwiksher/kwik5-project-template.git@develop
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

## Run, inspect, update

```bash
$K doctor MyBook ; echo "exit=$?"        # all ok, exit 0
$K update MyBook --dry-run               # "would run: bash update_kwik.sh", exit 0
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

## Exit codes

| Code | Meaning |
|---|---|
| 0 | success |
| 1 | usage error / unknown command |
| 2 | `doctor` found a failure |
| 3 | target exists / conflict (`--force` overrides) |
| 4 | network / GitHub API failure |
| 5 | release has no usable plugin asset |
| 6 | `git` missing or clone failed |
| 7 | Simulator not found |
| 8 | module install failed |
| 9 | not a kwik project (no manifest) |
| 10 | internal error (a CLI bug — please report it) |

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
$K new Broken --template https://github.com/kwiksher/kwik5-project-template.git \
              --branch 20260513-1931
```

## Automated tests

```bash
go test ./...                           # expect: ok / ok
go test ./... -v                        # 52 named cases
go test -run TestCopyTree -v ./host     # a single group
go vet ./...
```

Coverage: the host syscall surface (`fs.copy_tree` merge semantics, `exec` exit codes,
`cwd`, env-override precedence, `spawn`, JSON encoding rules, Simulator/skins discovery)
and the Lua contracts (`lib/args` parsing, the manifest round trip, the exit-9 structured
failure, `cli.main` dispatch and exit codes, `PreloadLua` from `--lua-dir`).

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
SPEC.md            locked decisions, verified background, open questions
```

## Notes and rough edges

- **`new` writes outside your project.** Module installation runs the template's
  `update_kwik.sh`, which installs 4 skin files into the global
  `~/Library/Application Support/Corona/Simulator/Skins`.
- **`.kwik/project.json` and the `.ccx` are tracked** in the project's initial commit, so
  `kwik update` reports the manifest as modified. That is accurate — it records the plugin
  tag. `.kwik/logs/` is added to `.gitignore` so runs stay clean.
- **The plugin tarball is published manually.** `kwik5-project-template`'s release workflow
  does not build or upload it, so a future release can omit it; `doctor` and the failure
  diagnosis both catch that case.
- **Not implemented yet:** `--json` for `doctor`/`update`, `--yes` (no prompts exist),
  `--force`/`--no-skins` for `update`, Windows and Linux support.
- **`kwik run` launches the Simulator detached.** The launch path is verified with a
  stand-in command (`--solar2d /bin/echo`): the log captures the exact argv, `--follow`
  streams and tees, and the tree stays clean. What has *not* been observed is the Simulator
  actually rendering a project.

## History

The template's `update_kwik.sh` / `.bat` searched release metadata for `plugin-kwik.tgz`,
but the asset has been named `kwik5-plugin.tgz` since release `20260325-2036`, so the
installer could not work. That is fixed in `kwik5-project-template` commit `49c3676`, which
`kwik new` now requires. Details in SPEC.md §3.
