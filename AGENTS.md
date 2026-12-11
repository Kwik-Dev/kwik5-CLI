# AGENTS.md — working in kwik5-CLI

`kwik` is a CLI that turns a name into a runnable Kwik 5 / Solar2D project and
keeps it updated. It is a **Go host that runs the CLI's entire logic in Lua** —
the Go side is deliberately dumb; it owns only the VM, the embed, and OS
primitives. Everything that a user sees (commands, options, messages, exit
codes) is Lua. Design rationale lives in **`SPEC.md`**; this file is the
non-obvious stuff you would otherwise trip over.

## Architecture (the single most important thing)

```
cmd/kwik/main.go   Go host: new gopher-lua state, register kwik.*, run lua/cli.lua with os.Args
embed.go           //go:embed all:lua — the LuaFS the host loads
preload.go         PreloadLua: registers every lua/ file as a module
host/              thin syscall surface exposed to Lua — contains NO CLI logic
  exec.go  fs.go  http.go  image.go  json.go  platform.go  host.go (Register)
lua/               ALL CLI logic lives here (go:embed all:lua)
  cli.lua          argv dispatch + exit-code contract
  lib/             args, log, project, sim, shell, template, scene, layer,
                   action, classes, mustache, editor, http, release, toolchain
  commands/        new, update, run, doctor, setup, book, page, layer, command,
                   interact, request, screenshot, test, version, help
test/go/           Go unit / contract tests for the Lua libs (package gotest)
```

- **`kwik` (the global table) is the only bridge from Lua to Go.** It is built in
  `host/host.go` `Register()`. Its full contract is in `SPEC.md §4.1`. Prefer it
  over shelling out: commands should call `kwik.fs.*` rather than invoke `cp`/`rm`,
  so Windows keeps working.
- **Adding/moving a command is a Lua-only task.** To add one: drop a file in
  `lua/commands/<name>.lua` exporting `M.run(ctx) -> exitCode`, then add
  `<name> = "commands.<name>"` to the `COMMANDS` table in `lua/cli.lua`. An alias
  goes in the `ALIASES` table in the same file. No Go changes needed.
- **Go owns the embed.** `//go:embed all:lua` in `embed.go` compiles the Lua in at
  build time. Running a *modified* Lua tree without rebuilding is what
  `--lua-dir <dir>` is for (development only; `PreloadLua(L, dir)` reads from disk).

## The two test suites (don't conflate them)

There are two independent test commands. Run **both** after a change.

```bash
go test ./...          # Go: host primitives + Lua-lib contract tests (fast, offline)
./kwik test            # Lua: lunatest specs that drive the real CLI headlessly
./kwik test test/specs/animation/blink_spec.lua   # one spec
./kwik test --json     # machine-readable summary
```

- `go test ./...` is the unit layer. New Go host functions get a `*_test.go` in
  `host/`; new Lua libs get a `*_test.go` in `test/go/` that drives them through the
  real entry point (`newLuaState(t, ...)` → `PreloadLua` → call).
- `./kwik test` runs **`lunatest` inside the gopher-lua VM** — no Lua interpreter,
  no Node, no npm. Specs are `*_spec.lua` files discovered at any depth under
  `test/specs/` (public recipes) and `test/internal/` (internal tests). A spec is a
  Lua module that returns a table of `test_*` functions and can call
  `require("cli").main{argv}` to drive the real dispatch; it asserts the returned
  exit code. Each spec's own directory is put on `package.path` so it can
  `require` a sibling support module.
- The runner is `lua/commands/test.lua`. It **silences stdout/stderr while running**
  (`log.set_quiet` + stream proxies) because specs call the CLI many times; real
  failures still reach stderr through `cli.lua`, so an exit code of `1` means
  something failed. `set_quiet` lives in `lua/lib/log.lua`.
- `lunatest` was written for Solar2D, so two things are shimmed in `test.lua`: its
  `setvbuf("line")` is proxied (gopher-lua accepts only `no`/`full`), and the CLI's
  own progress output is suppressed.

## Errors and exit codes (a deliberate convention)

A command signals a diagnosed failure by `log.failure(code, message, hint)`, which
**raises a table** `{ kwikError = true, code, message, hint }`. `cli.lua` catches
that and writes `kwik: <message>` + `hint: <hint>` to stderr and exits with
`result.code`. Anything else that escapes a command is a CLI bug and exits **10**.

Fixed taxonomy (`SPEC.md §13`) — use the right code, don't invent a new one:

| Code | Meaning |
|---|---|
| 0 | success |
| 1 | usage error |
| 2 | `doctor` found a failure |
| 3 | target exists / conflict (`--force` merges without overwriting), or project not in the state a flag requires |
| 4 | network / GitHub API failure |
| 5 | upstream release has no usable plugin asset |
| 6 | `git` missing or clone failed |
| 7 | Simulator not found |
| 8 | module install failed |
| 9 | not a kwik project (no `.kwik/project.json` manifest) |
| 10 | Lua script error / CLI bug |

Every error path should print what failed, why, and the exact next command.

## Build & run

```bash
go build -o kwik ./cmd/kwik   # produces the `kwik` binary (Go 1.26+ required)
./kwik version ; ./kwik help  # smoke test, no side effects
./kwik doctor                 # outside a project: warns, exits 0
```

- `kwik` binary and `/dist/` are gitignored; the checked-in `kwik` file is a stale
  build artifact, not source.
- The Go module requires **Go 1.26.4+** (`go.mod`), and its only dependency is
  `gopher-lua`.
- `flag.Parse` in `cmd/kwik/main.go` stops at the first non-flag argument, so
  subcommand flags (`kwik new MyBook --force`) arrive untouched in `flag.Args()`.
  That is why global flags must precede the subcommand.
- Most commands require a kwik project (a dir containing `.kwik/project.json`) and
  exit 9 without one; the exceptions are `new`, `doctor`, `setup`, `help`, `request`, `rag`,
  `test`, `version`, `font` (`list`, and `fetch --target`), and `editor`'s live forms (an
  offline `editor` row still needs a project). The manifest is loaded by `lua/lib/project.lua`.

## Simulator discovery (macOS is primary)

Resolution order is `--solar2d <path>` → `KWIK_SOLAR2D_PATH` env → path remembered
in the manifest → platform default. The Go candidate list is in
`host/platform.go: simulatorCandidateList()`; `doctor` prints it when nothing is
found. macOS default is
`/Applications/Corona/Corona Simulator.app/Contents/MacOS/Corona Simulator`.
Skins dir is `~/Library/Application Support/Corona/Simulator/Skins`. Windows is
**WSL only** (SPEC §12): the Linux build runs inside the distro and launches the
*Windows* `Corona Simulator.exe` over interop, so under WSL the candidate list is
the Windows one and nothing else, and `run` translates the project path with
`kwik.windows_path` (`wslpath -w`) before handing it over. `kwik.platform().wsl`
is the flag; `isWSL()` reads the environment and the kernel release string. The
exporter bridge (`host/photoshop.go`, `lua/lib/photoshop.lua`) follows the same
rule: Windows Photoshop candidates, `tasklist` for "is it running", and
`%APPDATA%` through `cmd.exe` for the panel's plugins storage. Plain Linux is
unsupported (no Simulator).

## Conventions worth knowing

- **Lua comment style is `--`**, and Go files use `//`. Two filetypes sit side by
  side in the repo.
- **`lib.args` is intentionally generic**: `--flag value`, `--flag=value`, bare
  `--bool`, and `--` to stop parsing. A flag repeated more than once collects every
  value into an ordered list (this is what `--layer a --layer b` means); a single
  occurrence stays a plain string. Helpers: `args.bool`, `args.list`, `args.value`.
- **Command output** goes through `lib.log`: `step`/`ok`/`warn`/`fail`/`note`
  (prefixed `==>`, ` ok`, `warn`, `fail`, `    `) plus `log.failure(code,msg,hint)`
  for the exit-code path.
- **`--json`** on a command returns a deterministic JSON payload (Go's JSON encoder
  sorts keys, which is why the Go tests compare encoded JSON).
- A kwik project is itself its own git repo; `kwik new` makes exactly one clean
  initial commit.

## Gotchas

- **Multi-assignment is not PUC Lua's.** This is **gopher-lua**, and it assigns a
  `a, b = x, y` list **left to right**, so the classic swap idiom is wrong here:

  ```lua
  channel, spec = "plugin", channel   -- WRONG: spec gets "plugin"
  local opts = channel                -- right: be explicit
  channel, spec = "plugin", opts
  ```

  PUC Lua evaluates every right-hand side *before* assigning, so the first form
  swaps there and silently loses a value here. It cost an hour in
  `lib/release.lua:resolve()` (`--tag` stopped pinning a release because the
  options table was overwritten with the channel name). When a multi-assign reads
  a variable it also writes, use a temporary.

- **The LSP reports hundreds of false-positive "lua Lua Syntax Check" errors on
  `.go` files** (`go.mod`, `cmd/kwik/main.go`, `host/*.go`, `test/go/*_test.go`). The Lua
  language server is mis-parsing Go as Lua. Ignore every diagnostic whose path ends
  in `.go`; only trust diagnostics on `.lua` files. (Real Lua diagnostics are the
  `luarocks`/`lua_ls` warnings like `undefined-global kwik` — `kwik` is the injected
  global, so those `undefined-global kwik` warnings are also expected noise.)
- **`.gitignore` ignores scratch projects under `test/`.** `test/specs/`,
  `test/internal/`, `test/e2e/`, `test/go/`, and `test/reference-books/` are
  explicitly re-included (tracked fixtures/source); everything else under `test/`
  (e.g. `test/MyBook`, `test/sample-books`, generated build output) is **not**
  committed and a kwik project there would become a submodule. Don't `git add` a
  generated scratch project. When adding a tracked `test/` subdirectory, add its
   `!/test/<dir>/` + `!/test/<dir>/**` re-inclusion block to `.gitignore` too.
- **`test/reference-books/` can show *staged deletions* in `git status` that are a
   GitButler quirk, not a real delete.** It is the hand-authored golden fixture and
  acceptance gate for `kwik asset` (SPEC §23); verify the on-disk index
  (`~105 files`) before trusting `git status`.
- **The animation suite shares one build.** The first spec to run calls
  `prepare()` once and the others reuse it; `zz_consistency_spec.lua` (the `zz_`
  sorts last) re-reads every page at the end to catch a later spec that mutated an
  already-passed page.
- **`index.lua` is always merged, never replaced.** New pages append in order;
  `--force-index` regenerates it destructively.
- **`--lua-dir`, `--dry-run`, `--json`** are cross-cutting flags to reuse, not
  reinvent. `--dry-run` previews without writing.

## Reference docs in-repo

Read **`docs/HANDOFF.md` first** (current state), then `docs/ISSUES.md` /
`docs/ROADMAP.md`; usage is `README.md`, design is `SPEC.md`. The repo's working
discipline is **docs-first**: ship a feature's spec (`SPEC.md` / `ROADMAP.md`)
*before* its code, and keep the handoff current.

- `docs/` holds the narrative: `HANDOFF.md` (state), `HANDOFF-asset.md`
  (SPEC §23, asset library), `HANDOFF-recording.md` (`kwik record`, SPEC §25),
  `ISSUES.md` (defects), `ROADMAP.md` (cross-feature implementation order, by
  dependency × risk).
- `SPEC.md` — the authoritative design/decision record (`§2` locked decisions,
  `§13` error taxonomy, `§4` architecture, `§19-30` feature specs). Everything
  through §30 is **implemented**; the only spec'd-but-unbuilt CLI surface is
  `asset … --copy` (§23.3, Q34).
- `test/README.md` — the full test-suite design, incl. the "public recipe vs
  internal test" split.

## Branches: stack on `develop`, merge into `develop`

This repo is `Kwik-Dev/kwik5-CLI` (private). **The GitButler target branch is
`develop`, and it is also the integration branch:** a branch pushed with `but push`
is merged by pull request into **`develop`**, never into `main`.

- `but config target` must read `origin/develop`. It is the workspace's common base,
the branch a new stack sits on, and where `but pull` returns to. Set it with
`but config target develop` if a fresh clone says otherwise.
- Cut work with `but branch new <name>` or `but commit -b <name> -m "…"`, and land it
with `but push <branch>` → PR **`--base develop`**.
- `main` is promotion/release only. It holds no work of its own; a merge that lands
there still has to reach `develop`, or the two drift apart.
- GitHub's **default branch is `main`**, so a PR opened from the web UI or with a
  bare `gh pr create` bases on the wrong branch. Always pass `--base develop`.
- There is **no `gitbutler/workspace` branch** (that aggregate branch is gone in
  `but` 0.23.5). `HEAD` is the single applied stack's top branch, or the target
  branch itself when nothing is applied — which is the normal resting state here.

The CLI's `interact`/`screenshot` depend on a **sibling repo `~/GitHub/kwik5-plugin`**,
and `test/sample-books` symlinks into it — both live outside this tree, so a change
there can break a CLI test here.
