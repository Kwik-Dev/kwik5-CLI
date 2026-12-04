# kwik5-CLI — Specification (draft v0.2)

Status: **DRAFT — one blocking question in §14**
Repo: `kwik5-CLI` (formerly `kwik5-go`; renamed)
Binary: **`kwik`** (no "5")
Owner: kwiksher

---

## 1. Purpose

`kwik` is the command-line entry point into the Kwik 5 workflow. It turns "a name" into a
working, runnable Solar2D project with the Kwik modules installed, and keeps it updated.

It replaces this manual sequence:

1. Clone `Kwik-Dev/kwik5-project-template`, delete its history.
2. Install the modules with the CLI's native installer (`kwik install`, §27.2) to populate
   `Solar2D/lua_modules/`.
3. Install the 4 simulator **skin** files into the user-global Simulator skins directory.
4. Optionally install the Photoshop exporter `.ccx`.
5. Open `Solar2D/main.lua` in the Solar2D Simulator.

## 2. Locked decisions

| # | Decision |
|---|---|
| D-A | The CLI is a **Go host + Lua scripts**. Command logic is written in Lua and executed by `gopher-lua` inside a small Go binary. |
| D-B | `kwik run` launches `<project>/Solar2D/main.lua` in the Corona/Solar2D Simulator. |
| D-C | `kwik doctor` checks that the Simulator is actually available. |
| D-D | `kwik new` strips `.git`, `.github/`, `img/`, `UXP/kwik-exporter/` from the checkout. |
| D-E | Module installation is **natively implemented** by the CLI (`kwik install`, §27): resolve the release, verify the asset sha256, extract to a temp tree, swap `lua_modules/kwiksher`, copy the source tarball's `lua_modules`, install the skins. It **asks for approval** before writing (`--yes` accepts). There is **no script path**: the template's `update_kwik.sh` / `.bat` are retired, so `--installer` is gone and passing it is a usage error. *(Revised and approved 2026-10-01; the fallback was removed with the script, Q5.)* |
| D-F | `kwik5-plugin_build` is untouched and out of scope. |
| D-G | Binary name is `kwik`. |
| D-H | The Photoshop exporter `.ccx` is downloaded into the project's `UXP/` folder for the user to install by clicking it. The CLI does not install it. |
| D-I | Greenfield only: `update` / `run` / `doctor` operate **only** on projects created by `kwik new` (identified by the manifest, §11). |
| D-J | The template source of truth is the **`develop`** branch of `Kwik-Dev/kwik5-project-template` (default `--branch`). |

## 3. Verified background (2026-09-28)

| Fact | Evidence |
|---|---|
| Template: public `github.com/Kwik-Dev/kwik5-project-template`; working branch is **`develop`** (D-J); `develop` == `main` at `1eb9878` | `git branch -a`, `git log origin/develop` |
| Modules are **not** in the clone — `.gitignore` has `/Solar2D/lua_modules` | template `.gitignore` |
| A fresh clone therefore cannot run until `update_kwik` succeeds | `Solar2D/env.lua` requires `lua_modules/kwiksher/kwik/` |
| `env.lua:71-73` auto-runs `source update_kwik.sh` (or `start cmd /k call update_kwik.bat`) when modules are missing, behind a `native.showAlert` prompt | `env.lua` |
| Both installer scripts use **relative** paths (`./Solar2D`) → must run with cwd = project root | `update_kwik.sh`, `update_kwik.bat:56` |
| Release artifact is **`kwik5-plugin.tgz`** — verified `20260518-1743`: 13,219,575 B, tar intact, 1013 entries, contains `kwik.lua` + `metadata.lua` + `kwik/` | `gh release download 20260518-1743`, `tar -tzf` |
| The asset was **renamed** from `plugin-kwik.tgz` (≤ `20260214-1509`) to `kwik5-plugin.tgz` (≥ `20260325-2036`) — exactly when the installer stopped working | `gh release view <tag> --json assets`, 8 tags checked |
| The release workflow **never builds or uploads a plugin tarball**: its `files:` list is only `UXP/*.ccx` + `version.txt`, and it triggers on push to **`main`** | `.github/workflows/release.yaml` |
| That workflow copies `update_kwik.sh` / `update_kwik.bat` into the `.ccx` base-proj, so the stale asset name also ships inside the exported bundle | `.github/workflows/release.yaml` "copy install shell" |
| With B1 fixed, the installer works end-to-end (§3.2) | scratch clone + `bash update_kwik.sh` → exit 0 |
| Simulator: `/Applications/Corona/Corona Simulator.app/Contents/MacOS/Corona Simulator` | present on this machine |
| Skins dir `~/Library/Application Support/Corona/Simulator/Skins` does not exist on a clean machine; the script creates it | verified absent |
| `.git` is 30 MB; tree includes 17 MB PSDs → `--depth 1` is required | `du -sh .git` |
| Root `com.kwiksher.kwik5.exporter_PS.ccx` is **not** tracked in git | `git ls-files` |
| `UXP/kwik-exporter/**` is a full exporter source copy (icons, `base-proj`, a 1.6 MB mp4) → safe to strip in the user's project | `git ls-files` |

### 3.1 Defects in the shipped installer scripts

Both `update_kwik.sh` and `update_kwik.bat`:

- **B1 — wrong asset name — FIXED and committed (2026-09-28); the scripts were removed outright in
  Phase 7.4 (Q5).** The scripts
  searched the release JSON for `plugin-kwik.tgz`; the asset has been named
  `kwik5-plugin.tgz` since `20260325-2036`, so `PLUGIN_URL` resolved empty, the download
  failed, and the script reported a network error. Both scripts now use
  `kwik5-plugin.tgz` (11 lines, 6 occurrences in `.sh` + 5 in `.bat`).
- **B2 — the release pipeline does not publish the plugin (currently patched by hand).**
  `20260518-1743` now carries a valid `kwik5-plugin.tgz`, but `.github/workflows/
  release.yaml` uploads only `UXP/*.ccx` + `version.txt` and has no packaging step. The
  asset is a **manual upload**, so the next automated release will omit it again. "Use the
  latest release" therefore needs a newest-release-**with**-an-asset fallback.
- **B3 — RETRACTED, not a bug.** This spec previously claimed that
  `cp -R "$EXTRACTED_SUBDIR/Solar2D/lua_modules" "$SOLAR2D_DIR"` nests to
  `Solar2D/lua_modules/lua_modules/`. It does not: the destination path already exists as a
  directory, so `cp` merges the source's contents into it. Confirmed both by a minimal
  repro and by a real install run (§3.2). Apologies for the earlier false alarm.
- **B4 — no pinning, no checksum, no dry run.**
- **B5 — global side effect, unconditional:** skins are written to the user-global Simulator
  directory with no prompt and no opt-out.
- **B6 — JSON parsed with `grep`/`cut`**, so a renamed field silently yields an empty value.

Because of **D-E**, these stay in the shell scripts. See §14 Q1.

### 3.2 End-to-end verification of the fixed installer (2026-09-28)

`git clone --depth 1 --branch develop` into `/tmp/e2e/tpl2`, apply the B1 rename, then
`bash update_kwik.sh`:

- **exit 0**, `Installation complete. Plugin version: 20260518-1743`
- `Solar2D/lua_modules/kwiksher/` → `kwik.lua`, `metadata.lua`, `kwik/`, `resources/`
- `Solar2D/lua_modules` has **40 entries** — `kwiksher` plus 39 third-party modules
  (`gtween`, `materialui`, `metalua`, `iap_badger`, `lunatest`, …) from the release source tarball
- **no** `Solar2D/lua_modules/lua_modules/` (B3 retracted)
- 4 skins installed into `~/Library/Application Support/Corona/Simulator/Skins/`

Conclusion: **B1 alone was the blocker.** Once the rename is on `develop`, `kwik new` is
viable with D-E unchanged, and `env.lua`'s own installer prompt becomes a no-op because
`lua_modules/kwiksher/kwik/` will already exist.

## 4. Architecture

```
kwik5-CLI/
├── go.mod                    module github.com/<org>/kwik5-CLI
├── embed.go                  go:embed all:lua (LuaFS)
├── preload.go                PreloadLua: registers every lua/ file as a module
├── cmd/kwik/main.go          Go host: builds the gopher-lua VM, registers kwik.*,
│                             runs the embedded lua/cli.lua with os.Args
├── host/                     thin syscall surface exposed to Lua
│   ├── exec.go               exec, exec_stream
│   ├── fs.go                 exists, read, write, mkdir, rm_rf, copy_tree, list
│   ├── http.go               download(url, dest, {sha256, progress});
│   │                         request(method, url, {body, headers, timeout})
│   ├── platform.go           OS/arch, Simulator discovery, skins dir
│   └── json.go               encode/decode
├── lua/                      ALL CLI logic lives here  (go:embed all:lua)
│   ├── cli.lua               argv parsing + dispatch
│   ├── lib/{args,log,ui,project,sim}.lua
│   └── commands/{new,update,run,doctor,version}.lua
└── test/go/                  Go unit / contract tests (package gotest)

The Go side is deliberately dumb: it owns the VM, the embed, and OS primitives. Subcommand
behaviour, option parsing, messages, prompts and exit codes are Lua. Adding a command means
adding a `.lua` file.

### 4.1 Host API contract (Go → Lua)

| Lua | Behaviour |
|---|---|
| `kwik.platform()` | `{os="darwin"\|"windows"\|"linux", arch=..., wsl=bool}` — `os` is the Go build's GOOS, so under WSL it is `"linux"`; `wsl` is the flag for code that drives a *Windows* program (§12) |
| `kwik.exec(cmd, opts)` | `{code, stdout, stderr}` — non-streaming; `opts.cwd`, `opts.env` |
| `kwik.exec_stream(cmd, opts)` | streams child output to the terminal (used for installers and `run --follow`); `opts.log` tees it into a file; returns `code` |
| `kwik.spawn(cmd, opts)` | starts a detached process, does not wait; `opts.log` redirects its stdout+stderr into a file |
| `kwik.fs.exists/is_file/is_dir/read/write/mkdir/rm_rf/copy_tree/list` | cross-platform filesystem primitives |
| `kwik.fs.sha256(path)` | `{sha256, bytes}` of a file already on disk — the same digest `kwik.http.download` verifies, so a pinned download can be skipped when the local copy already matches (§27.3) |
| `kwik.archive.extract(tgz, dest, {strip = N})` | extract a `.tgz` (`archive/tar` + `compress/gzip`, no dependency); rejects absolute/escaping paths and outside symlinks; `{files, bytes, skipped}` (§27.2) |
| `kwik.http.download(url, dest, opts)` | progress, optional `sha256` verify, and **resume**: a `<dest>.partial` left by a failed run is continued with a Range request (a server that ignores it restarts); returns `{sha256, bytes, resumed}` |
| `kwik.http.request(method, url, opts)` | one request; returns `{status, ok, headers, body}`; a table body is JSON-encoded (`Content-Type: application/json`), a non-2xx status is a result, not an error |
| `kwik.image.write(path, {width, height, color, format})` | write a flat PNG/JPEG (`image/png`, `image/jpeg`), so the dummy image needs no shipped binaries (§19.9) |
| `kwik.resource.read(name)` | read a non-Lua resource embedded under `share/` — the script set (`share/scripts/**`, §32) and the image tools; a bundle-relative `name`, returning `content \| nil, err` (§4.1, §32) |
| `kwik.windows_path(path)` | the path in Windows form, for a Windows program: `wslpath -w` after making it absolute, and identity off WSL or for a path that is already `C:\\…`/UNC. `nil, err` when wslpath is missing — a guessed path would launch the Simulator on a project it cannot read (§12) |
| `kwik.simulator_path()` | resolved Simulator path, or `nil` |
| `kwik.skins_dir()` | `~/Library/Application Support/Corona/Simulator/Skins` |
| `kwik.env(name)` / `kwik.host_version()` / `kwik.asset(name)` | env, version, embedded file access |
| `kwik.fs.hash_tree(root, {include, exclude, out, source})` | walk a tree and return `{artifacts = {{role, sha256, bytes, source}}, skipped, key}`, sorted by role; `dir/**` matches a subtree, a pattern with no `/` matches the basename, `*`/`?` never cross a `/`; a symlinked directory is skipped (cycle), a symlinked file is hashed. `key` is the deterministic digest of the `role:sha256` lines — the book id's input (§28.2) |
| `kwik.json_canonical(text)` | RFC 8785 in the subset a provenance seal signs: sorted keys, no insignificant whitespace, no HTML escaping, numbers keep their text. Signing the canonical form (not the file) is what lets an editor re-format a seal (§28.3) |
| `kwik.crypto.sha256(text)` | hex digest of a Lua string **as bytes** — the leaf hash and the anchor's Merkle nodes start with NUL, which a file-only digest cannot express |
| `kwik.crypto.ed25519_keygen/sign/verify/public` | the device key and the seal's signature. `verify` returns `false` for a bad signature and an error only for malformed input: "this document was tampered with" and "your key file is corrupt" are different conversations (§28.4) |
| `kwik.crypto.tree_key(artifacts)` | the same digest `fs.hash_tree` returns, recomputed from a document read back from disk (`kwik verify` needs it and has no tree) |
| `kwik.json_encode/decode` | used for the manifest and release metadata |

`gopher-lua`'s `os`, `io`, `string`, `table`, `math` libs stay open. Commands should prefer
`kwik.fs.*` over shelling out to `cp`/`rm` so Windows keeps working.

## 5. Command surface

```
kwik new <project-name> [flags]     Create a project from the template
kwik update [path] [flags]          Update modules / skins / exporter in the project
kwik run [path] [flags]             Launch Solar2D/main.lua in the Simulator
kwik book [flags]                   List the project's books                      (§19)
kwik book new <book> [flags]        Create a book, optionally with its pages      (§19)
kwik page [<book>] [flags]          List a book's pages                           (§19)
kwik page add [<book>] [<page>…]    Add pages, optionally with layers and classes (§19)
kwik layer [<book>] [flags]         List a page's layers                            (§19.9)
kwik layer add <layer> [flags]      Add a layer (a shape by default) to pages       (§19.9)
kwik layer set <layer> [flags]      Update layer or class properties               (§20)
kwik page remove <page>…            Remove pages                                   (§20)
kwik layer remove <layer> [flags]   Remove a layer, or one of its classes          (§20)
kwik layer get <layer> [flags]      Show a layer's files (path, size, digest)      (§19.9)
kwik layer diff <layer> [flags]     Diff a layer's files against another project   (§19.9)
kwik command [<book>] [flags]       List a page's command actions                   (§19.10)
kwik command add <command> [flags]  Add a command action to pages                   (§19.10)
kwik command set <command> [flags]  Edit a command action's actions                 (§19.10)
kwik command remove <command> …     Remove a command action from pages              (§19.10)
kwik book remove <book>             Remove a whole book                            (§20)
kwik book rename <book> <new>       Rename a book                                  (§21)
kwik page rename <page> <new>       Rename a page                                  (§21)
kwik layer rename <layer> <new>     Rename a layer and everything referencing it    (§21)
kwik interact [list] [flags]        List the layer objects an event can target       (§22)
kwik interact send <layer> [flags]  Dispatch one synthetic event to the endpoint     (§22)
kwik interact sequence [flags]      Dispatch an ordered list of events               (§22)
kwik request <method> <url> [flags] Send one HTTP request and print the response      (§22)
kwik screenshot [path] [flags]      Save a PNG of the running Simulator's screen      (§22.7)
kwik record [path] [flags]          Record the running Simulator to a video file       (§25)
kwik install [path] [flags]         Install/refresh plugin modules and Simulator skins (§27)
kwik font [list|fetch] [flags]      List or fetch the pinned Google fonts              (§27)
kwik psd [new|check] <config>       Create a layered PSD from a YAML scene spec        (§27)
kwik script list|which|run|diff     Inspect or run the embedded pipeline scripts    (§32)
kwik icon [list|new|render|check|install]  Icon PSDs and every icon image (§29)
kwik setup [--tools=install|print|skip] [--print-install]  Ask about the optional
                                    external tools (ffmpeg, ffprobe, python3, iconutil) (§30)
kwik doctor [path] [flags]          Diagnose environment and project health
kwik version                        Print CLI, template, and plugin versions
kwik help [topic]                   Usage, or the action/class syntax reference     (§24)
```

Aliases: `init`→`new`, `sim`/`open`→`run`, `dispatch`/`mouse`→`interact`, `book create`→`book new`, `page list`→`page`,
`delete`→`remove`. `[path]` defaults to the current directory and
must be a `kwik` project (D-I).

## 6. `kwik new <name>`

```
1. Resolve target  ./<name>  (or --dir).  Refuse if it exists and is non-empty  → exit 3
   With --force, merge into it instead: see §6.1.
2. git clone --depth 1 --branch <ref> <template-url> <dir>        (default ref: develop)
3. Strip: .git  .github/  img/  UXP/kwik-exporter/                    (D-D)
4. git init && git add -A && git commit -m "kwik: new project <name>"
   (--git=keep keeps template history and renames its `origin` to `template`, so a push cannot
   target the template — ISSUES #9; --git=none removes and does not re-init)
5. Install modules: the native installer (§27.2) without an approval prompt —
   `kwik new` is the request. Records `plugin.tag`/`plugin.digest` (ISSUES #23)
6. Download the exporter .ccx into <dir>/UXP/                         (D-H) unless --no-exporter
7. Write <dir>/.kwik/project.json                                     (§11)
8. Print next steps: kwik run <dir>, where to find the .ccx, how to open the exporter
```

Flags:

| Flag | Default | Meaning |
|---|---|---|
| `--dir <path>` | `./<name>` | Target directory |
| `--branch <ref>` | `develop` | Template branch/tag (D-J) |
| `--template <url>` | Kwik-Dev/kwik5-project-template | Override template (dev/testing) |
| `--git <mode>` | `reinit` | `reinit` \| `keep` \| `none` |
| `--no-modules` | off | Skip step 5 |
| `--no-exporter` | off | Skip step 6 |
| `--tag <tag>` | — | Pin one release (native installer, §27.2) |
| `--force` | off | Allow a non-empty target; merges without overwriting (§6.1) |
| `--yes` | off | Non-interactive; assume yes |
| `--json` | off | Machine-readable result on stdout |
| `--dry-run` | off | Print the plan, change nothing |

Idempotency: `new` twice into the same path is refused (exit 3) unless `--force`.

### 6.1 `--force`: merging into an existing directory

`git clone` refuses a non-empty destination, so `--force` does not clone into the target. It
clones into a temporary sibling directory (`<dir>.kwik-template-tmp`, removed afterwards) and
merges in only the top-level entries the target does not already have.

Guarantees — a merge can never destroy the user's work:

- An existing top-level entry is left **completely alone**: not merged into, not overwritten,
  not deleted. A user's own `img/` or `README.md` keeps its contents — and that `img/` is then
  not stripped, because it is not the template's.
- `.git` is never copied from the template, and an existing `.git` is never removed, and never
  committed into: `--force` into a repository leaves its history alone and says so.
- Stripping applies only to entries this run actually **added**, so `.github/`, `img/` and
  `UXP/kwik-exporter/` are removed only when they just came from the template.
- If the target has no repository, one is still created (gitmode `reinit`), and the initial
  commit covers everything the run produced.

Consequences worth knowing:

- `--force` cannot replace an existing file — including a stale template script. That is no
  longer a repair problem: the default install path is the **native installer** (§27.2), which
  never executes `update_kwik.sh`, so a stale script is inert (ISSUES #22 resolved; pinned by
  `TestNewForceSurvivesAStaleInstallerScript`).
- The manifest records the freshly cloned template commit even when older template files were
  kept, so it can overstate what is on disk after a merge.

## 7. `kwik update [path]`

1. Verify the project (manifest present → else exit 9).
2. Install the modules and the skins with the native installer (§27.2), which verifies the
   asset's sha256 and records `plugin.digest` (ISSUES #23). `Solar2D/lua_modules/**` and the
   Simulator skins are refreshed.
3. `--exporter` also re-downloads the `.ccx` into `UXP/`.
4. Rewrite the manifest; print a before/after summary (`plugin 20260513-1931 → …`).

Flags: `--tag <tag>`, `--force`, `--exporter`, `--no-skins`, `--yes`, `--json`, `--dry-run`,
`--check`, `--only <channel>`, `--frozen`. `--tag`, `--force` and `--no-skins` are the native
installer's (§27.2). `--dry-run` writes nothing and resolves nothing — `kwik install --dry-run`
is the preview that looks the release up and shows its digest. The removed `--installer` is a
usage error, not ignored.

Since §32 the CLI manages **four channels** (§16.1), and `update` reports them:

```
$ kwik update --check
  channel    installed              available              action
  cli        0.1.0                  not published          unknown
  template   49c3676eb6f970e50e52…  20260518-1743          keep
  plugin     20260518-1743          20260518-1743          keep
  exporter   20260518-1743          20260518-1743          keep
```

`--check` is steps 1–2 of §16.2 and writes nothing; `--only <channel>` narrows both the table
and the run (`plugin` → the module step, `exporter` → the panel, `template`/`cli` → a note that
the channel is a pin this command does not install); `--json` emits
`{check, rows, exit, counts}`. The exit code is the answer: **0** every channel matches its pin,
**1** something differs, **4** a channel could not be read at all. A channel that published
nothing (404) is a *state*, not an error; a re-uploaded asset under the same tag counts as a
difference (ISSUES #23).

`--frozen` is the CI/agent mode: never ask for the latest, install exactly the pins the manifest
records, and refuse (exit 3) when a pin has no digest or the release no longer publishes that
asset. It cannot be combined with `--tag` or `--plugin`, which name a different source.

## 8. `kwik run [path]`

```
"<simulator>" -no-console YES <path>/Solar2D/main.lua
```

`-no-console YES` sends `print()` to stdout rather than a GUI window, so the output can be
captured — which is the point of the log below. Three modes:

| Mode | Child output | Returns |
|---|---|---|
| default | truncated/rewritten into `<path>/.kwik/logs/simulator.log` | immediately (detached) |
| `--follow` | teed to the terminal **and** the log; blocks until exit | when the child exits |
| `--console` | the Simulator's own GUI console window (log stays sparse) | immediately (detached) |

The fixed log path is what makes `run` usable by a coding agent: it can launch a project and
then read a known file, instead of parsing CLI output or discovering a timestamped path.
`.kwik/logs/` is added to the project's `.gitignore` (see §18.2) so a run leaves `git status`
clean.

Pre-flight, in order:

- project valid (manifest)
- `Solar2D/main.lua` exists
- `Solar2D/lua_modules/kwiksher/kwik.lua` exists → else refuse and suggest `kwik update`
  (this is what would otherwise trip `env.lua`'s own installer prompt)
- Simulator found → else exit 7 with the discovery paths tried

Simulator discovery order: `--solar2d <path>` → `KWIK_SOLAR2D_PATH` → a still-existing
`solar2d.path` in the manifest → platform default
`/Applications/Corona/Corona Simulator.app/Contents/MacOS/Corona Simulator`. Only a path
found by **default discovery** is remembered in the manifest: `--solar2d` and the environment
variable are per-invocation choices and must not become the project's default.

Flags for `run`:

```
--solar2d <path>   --console   --follow   --log-file <path>
--editor           --scale <1x|2x>   --skin <name>   --singleton
--refresh <on|off>   --open-log   --no-activate
--http-server      --mode <debug|dev|prod>
```

`--http-server` is one of the two project edits available on a bare run: it patches the first
`httpServer = <bool>` in `Solar2D/main.lua` (the template's editor branch) to `true`, idempotently,
so `kwik interact`, `kwik screenshot` and the editor's live operations can reach the Simulator
without a hand edit (Q30). A `main.lua` without the assignment is refused with exit 3 rather
than launched with a silently unreachable endpoint. The other is `--mode` (§8.2).

### 8.1 `--editor`: parity with `startSolar2D.command`

The default above is deliberately bare — it launches the Simulator on the project's
`main.lua` and does nothing else. Book development needs more, and
`kwik5-sample-books/Scripts/startSolar2D.command` already encodes that workflow, so
`--editor` reproduces it rather than inventing a second one.

| # | `startSolar2D.command` | `--editor` |
|---|---|---|
| 1 | `defaults write com.coronalabs.Corona_Simulator relaunchSimulatorOptionForResourceChangeNotification -int 1` (or 2) | same, via `--refresh on` / `--refresh off`, default `on` |
| 2 | maps `-scale 1x` / `-scale 2x` to the skin `KwikEditorLandscape` / `KwikEditorLandscape2x` | same, via `--scale`, default `1x` |
| 3 | sed-patches the first `scale = N` in `Solar2D/main.lua` | same value, written only when it differs; fails clearly when no `scale = N` exists |
| 4 | `--singleton`: `pgrep -f <simulator bin>`, `kill` each pid, `sleep 1` | same, best-effort, only processes matching the Simulator path |
| 5 | runs from `Solar2D/` with a relative `main.lua`, `-skin "$SKIN"`, log to `../tmp.log` | runs with `-skin <skin>` on `<path>/Solar2D/main.lua`; log stays at the fixed path (deviations below) |
| 6 | `osascript` activates the Simulator window, ignored on failure | same, best-effort, `--no-activate` to skip |
| 7 | `code "$LOG"` opens the log in VS Code | `--open-log`, opt-in; skipped silently when `code` is absent |

The template's `Solar2D/main.lua` has exactly one `scale = N` (line 23), so the "first
match" semantics of the script are unambiguous in practice. A project whose `main.lua` has
none fails with a clear message instead of silently doing nothing.

Deliberate deviations from the script:

- **The log path stays `<path>/.kwik/logs/simulator.log`**, not `tmp.log`. §8's fixed path is
  what makes output discoverable without parsing, and it is already recorded in the manifest.
  `--log-file <path>` exists for a tool that insists on `tmp.log`.
- **`--follow` composes**, so `kwik run --editor --follow` is the foreground variant that
  `kwik5-sample-books/AGENTS.md:25-27` documents: it streams to the terminal and the log at
  once, and blocks until the Simulator exits.
- **`--open-log` is opt-in.** Launching an editor is the CLI's business only when asked.
- **`--activate` is on by default** in editor mode, since it is part of the script's UX, and
  it never fails the command.

`--skin` accepts any skin name (including the portrait skins) and works without `--editor`,
so a plain run can opt into a skin without the rest of the workflow.

Side effects, called out because they leave the project or the machine:

- `--editor` **modifies `Solar2D/main.lua`**, a tracked file, whenever `--scale` differs from
  the current value. It is idempotent (no write when the value already matches) and the change
  shows up in `git status`, which is intended — it is a real edit to the project.
- `--refresh` writes a **machine-global** macOS user default, not a project setting.
- `--singleton` kills running Simulator processes on this machine.

No new host functions are needed: everything above is `kwik.exec` plus the existing
`fs.read` / `fs.write`.

### 8.2 `--mode`: parity with `toggle_mode.command` / `toogle_mode.bat`

`kwik5-project-template/Scripts/toggle_mode.command` (mac) and `toogle_mode.bat` (win)
switched a book between development and production by patching **two** files, and the pair is
load-bearing: `env.mode` alone, or the content `scale` alone, is a book that launches in one mode
with the other mode's geometry. Both scripts are deleted with the rest of the template's
`Scripts/` (siteground D19), so the job is `--mode`:

| `--mode` | `env.mode` in `Solar2D/main.lua` | `scale` in `Solar2D/config.lua` |
| --- | --- | --- |
| `debug` | `debug` | `adaptive` |
| `dev` | `development` | `adaptive` |
| `prod` | `production` | `letterbox` |

The two long names are accepted as aliases (`--mode development`, `--mode production`), because
they are what `env.mode` contains; `dev`/`prod` are what the scripts accepted and are the
documented spelling.

How it differs from the two `sed`s it replaces, and why:

- **Both files, or neither.** `config.lua` is read and validated before `main.lua` is written,
  so a project whose `config.lua` has no live `scale = "…"` keeps the `main.lua` it had. Each
  script applied its two patches in sequence and could stop between them.
- **Line-anchored, not first-match.** Only a line that begins with the field name (leading
  whitespace allowed) is a candidate, so `main.lua`'s commented-out alternatives
  (`-- env.mode = "production"`, `-- env.mode = "debug"`) are never the thing that changes. The
  scripts' `grep -c '^\s*env\.mode\s*='` counted the same way; `--http-server`/`--scale` use
  first-match because their fields appear once by design.
- **Exactly one, or refuse.** Zero live assignments or more than one is exit 3 with the count: a
  file where two assignments both look live is a file whose effective mode cannot be known.
- **Idempotent.** When both already agree, nothing is written, so a bare `kwik run --mode dev` in
  a loop does not dirty the tree.
- **Unknown mode is exit 1**, checked before any file is touched.

Exit codes: 1 for a mode that is not `debug`/`dev`/`prod` (or their long aliases), 3 for a project
the flag cannot patch.

`--mode` and `--scale` are orthogonal and compose: `--scale` picks the *editor skin and zoom*
(`env.props.scale`), `--mode` picks the *build mode and the content scale* (`env.mode` +
`config.lua scale`). `kwik run --mode prod --editor` is therefore accepted but means "the
production settings, launched through the editor workflow" — the editor itself is off in
production, which is what the book is being asked to show.

## 9. `kwik doctor [path]`

Checks, each printed as `ok` / `fail` / `warn` with the fix:

| Check | Fail condition |
|---|---|
| `git` on PATH | missing → exit 2 |
| Project valid | no `.kwik/project.json` → exit 9 (or `warn` when run outside a project) |
| Template tree intact | `Solar2D/main.lua` missing |
| Modules installed | `Solar2D/lua_modules/kwiksher/kwik.lua` missing |
| Module version vs manifest | mismatch → `warn` |
| Skins installed | a skin file missing from the Simulator skins dir → `warn` |
| **Simulator available** | path not found or not executable → `fail` (D-C) |
| GitHub API reachable; latest release has a usable plugin asset | unreachable → `warn`; asset absent → `fail` (B1/B2, see §14). The CLI queries releases itself for this check, independently of what the installer scripts do. |
| `curl` on PATH | missing → `warn`: the release check needs it; the native installer does not (ISSUES #5) |
| Exporter `.ccx` present in `UXP/` | missing → `warn` |

Exit 0 healthy, 2 if any check failed.

## 10. `kwik version`

Prints the CLI version and the embedded Lua runtime's version (`_VERSION`, Lua 5.1 on the
current host), and — inside a project — the template commit and installed plugin tag from the
manifest. `--json` supported.

`--check` reports the **update feed** (§16.3): `versions.json`, fetched once and cached for 24
hours at `~/.kwik/update-check.json`, compared against this project's pins.

```
$ kwik version --check
==> update feed (cache)
warn plugin   20260518-1743 → 20261127-1200
 ok  template 20260518-1743
    run: kwik update --check  (that is the command whose exit code answers this)
```

This command **always exits 0**. It is a notification, not a decision: `kwik update --check`
is the one whose exit code is an answer, and a stale or missing feed must never fail a build.
`KWIK_NO_UPDATE_CHECK`, `CI` and `KWIK_OFFLINE` suppress the check entirely, and a passive hint
appears in `doctor`, `version --check` and `update` only — never in a command that does work.

## 11. Project manifest

`<project>/.kwik/project.json` — mandatory, and the gate for D-I:

```json
{
  "manifestVersion": 1,
  "cli": "0.1.0",
  "project": "MyBook",
  "createdAt": "2026-09-28T19:45:00Z",
  "updatedAt": "2026-09-28T19:45:00Z",
  "template": { "repo": "Kwik-Dev/kwik5-project-template", "ref": "main", "commit": "1eb9878" },
  "plugin":   { "tag": "20260513-1931" },
  "exporter": { "file": "UXP/com.kwiksher.kwik5.exporter_PS.ccx" },
  "solar2d":  { "path": "/Applications/Corona/Corona Simulator.app/Contents/MacOS/Corona Simulator",
                 "log": ".kwik/logs/simulator.log" }
}
```

Ignored by Solar2D. Any command other than `new` / `help` / `version` that does not find it
exits 9 with `not a kwik project — create one with: kwik new <name>`.

## 12. Platform matrix

| Platform | v1 |
|---|---|
| macOS (arm64/amd64) | primary, tested — Simulator at `/Applications/Corona/` |
| Windows | **through WSL only**: the Linux build runs inside the distro and drives the **Windows** Simulator (`Corona Simulator.exe`) over interop. PowerShell and `cmd.exe` are not supported terminals, and a Linux Simulator inside the distro is not a fallback — it is a different runtime |
| Linux | not supported (no Simulator) |

The Windows split in one place, because four separate things depend on it:

- **Detection.** `isWSL()` (`host/platform.go`) reads the environment (`WSL_DISTRO_NAME`,
  `WSL_INTEROP`) and the kernel release string (`-microsoft-standard-WSL2`); a container of the
  same distro is not WSL. It surfaces as `kwik.platform().wsl` (§4.1). `os` stays `"linux"`,
  because that is what the binary is: `lib/shell` still quotes POSIX-style for `sh -c`, while
  `run` branches on `os == "windows" or wsl` for everything the Simulator sees.
- **Discovery.** Under WSL the candidate list is the *Windows* install only: `Program Files (x86)`
  first (the installer is 32-bit, so a 64-bit machine has no `Program Files` copy), then
  `Program Files`, then per-user installs, all under `/mnt/c`. No snap and no `/opt`.
  `--solar2d` and `KWIK_SOLAR2D_PATH` still win, and `doctor` prints the list it tried.
- **The path handed over.** The Simulator is a Windows process with its own working directory: it
  gets `kwik.windows_path(<abs main.lua>)` (`wslpath -w`), never the `/mnt/c` form, and never a
  relative one. `-no-console` goes without a value — with one, the Windows Simulator reads the
  value as a project path (`platform/windows/Corona.Simulator/Simulator.cpp:260`).
- **The exporter bridge (§28) uses the same two primitives.** Photoshop is a Windows program too, so
  under WSL its candidates are the `/mnt/c/Program Files/Adobe/Adobe Photoshop */Photoshop.exe`
  installs (newest first), "is it running" is `tasklist` (not `pgrep`, which cannot see it and *does*
  match a WSL command line that merely mentions the string), `%APPDATA%` is asked from `cmd.exe` and
  converted with `wslpath -u` for the panel's `PluginsStorage` tree, and `launch` starts the `.exe`
  through interop from the drive root (a Windows program started from the distro otherwise inherits a
  UNC working directory). The mailbox itself needs none of this: it is a directory in the project.
- **Windows-side process control.** `--singleton` cannot use `pgrep`/`kill`; it asks
  `tasklist.exe`/`taskkill.exe` by image name instead (every instance of that Simulator, the same
  set macOS's `pgrep -f` means). The tools are found through `wslpath -u C:\Windows\System32`,
  not through `$PATH`: `appendWindowsPath` is configurable and often absent. `--editor`'s
  activation is the Windows analogue of `osascript` (AppActivate through `powershell.exe`), and
  stays best-effort like the macOS one.

Projects should live on the Windows filesystem (`/mnt/c/…`): the Simulator, the exporter and
Photoshop open them through Windows paths, and a project in the distro is only reachable through
`\\wsl$\` — a network hop per texture. `run` still works from the distro's filesystem (wslpath
returns the UNC form) and the manual says so rather than forbidding it.

## 13. Error taxonomy

| Exit | Meaning |
|---|---|
| 0 | success |
| 1 | usage error |
| 2 | `doctor` found a failure |
| 3 | target exists / conflict (`--force` merges into it without overwriting, §6.1), or the project is not in the state a flag requires (e.g. `--scale` with no `scale = N` in `main.lua`) |
| 4 | network / GitHub API failure |
| 5 | upstream release has no usable plugin asset (B1/B2) |
| 6 | `git` missing or clone failed |
| 7 | Simulator not found |
| 8 | module install failed (a download, extract or swap step) |
| 9 | not a kwik project (no manifest) |
| 10 | Lua script error (host-level; includes stack trace) |
| 11 | `kwik verify` / `kwik provenance verify` found a problem: a hash differs, a file is missing, the signature is invalid, or the document was edited after sealing (§28.6) |

Two more meanings that belong to the four-channel work (§16.1):

| Exit | Meaning |
| 3 | a pin cannot be honoured: `--frozen` with no pinned digest, or the release no longer publishes the pinned asset (§7) |
| 4 | a release channel could not be read at all — an outage or the API rate limit, as distinct from "this channel published nothing", which is a state, not an error |

`kwik update --check` uses `0` / `1` / `4` as its answer (§7); `kwik version --check` never
changes the exit code at all (§10).

Every error prints: what failed, why, and the exact next command.

## 14. Open questions

Resolved and moved into §2 or implemented — see §18:

- **Q1** — the B1 fix was committed and pushed to `develop` as `49c3676` by the owner, and
  `kwik new` now works end to end against upstream. The optional B2 guard and the release-
  pipeline change were **deferred by decision**: the tarball stays a manual upload, which is
  now tracked as a future consideration in [docs/ISSUES.md](docs/ISSUES.md).
- **Q2** — locked: the Lua is embedded, with `--lua-dir` for development.
- **Q3** — locked: macOS first, Windows later.
- **Q4** — locked: module `github.com/Kwik-Dev/kwik5-CLI`.

Open questions for `kwik run --editor` (§8.1):

**Q5.** Flag name: `--editor` (proposed), or `--book` / `--dev`? It is the book-development
launcher, so `--editor` describes the workflow rather than the script.

**Q6.** Should `--refresh` default to `on` (script parity) even though it writes a
machine-global macOS default? The alternative is opt-in, with the script's behaviour only on
`--refresh on`. Proposal: keep parity, since `--editor` is explicitly the "do what the script
did" mode, and document the side effect.

**Q7.** Should `--open-log` default to on in editor mode, as the script does? Proposal: no —
opt-in, so the CLI never opens an application unasked.

**Q8.** Should the chosen `--scale` / `--skin` be remembered in the manifest
(`solar2d.scale`), so a later bare `kwik run --editor` reuses it instead of defaulting to
`1x`? Proposal: not in v1; the scale is already persisted in `Solar2D/main.lua`, which is the
project's own record of it.

## 15. Test plan

- **Go unit:** host functions — `fs.copy_tree`/`rm_rf` on temp dirs, `exec` exit-code and
  stdout capture, `http.download` with a fake server, `simulator_path()` with a fake
  `/Applications` root.
- **Lua unit:** `cli.lua` arg parsing and dispatch via a stubbed `kwik` table.
- **Integration (network, nightly):** `kwik new test-proj --yes` in a temp dir → assert
  manifest exists, `Solar2D/lua_modules/kwiksher/kwik.lua` exists, `.github`/`img`/
  `UXP/kwik-exporter` are gone, then `kwik doctor` exits 0.
- **Manual:** `kwik run` opens the Simulator on `main.lua` with `print()` visible in the
  terminal; `env.lua` no longer shows its installer prompt because modules are present.
- **Regression:** `new` twice → exit 3; `doctor` outside a project → exit 9; `update`
  with the simulator missing still succeeds.

## 16. Distribution

Single static binary `kwik` (CGO off).

- **`go install github.com/Kwik-Dev/kwik5-CLI/cmd/kwik@latest`** — the Go toolchain
  path.
- **Releases** — `.goreleaser.yaml` builds `kwik_<version>_<os>_<arch>.tar.gz` for
  macOS (amd64/arm64) and Linux, with `checksums.txt`; `.github/workflows/release.yml`
  runs it on a `v*` tag (and as a snapshot via `workflow_dispatch`). macOS is primary
  (§12), Linux builds beside it.
- **`install.sh`** — `curl … | sh`; picks the archive for the host (`uname`), downloads
  it to a temp dir, and installs `kwik` into `KWIK_INSTALL_DIR` (default
  `/usr/local/bin`). `KWIK_VERSION` pins a release.
- **CI** — `.github/workflows/ci.yml` runs `go build`, `go vet`, `go test ./...` and
  `./kwik test` on every push and pull request.

A **Homebrew tap** is still a separate repository and is not set up; the
`.goreleaser.yaml` has the place for a `brews:` block.

### 16.1 The four release channels

The CLI installs four independently released artifacts, and **one repository publishes each**
(docs/ci-and-deploy.md §9.3 in `Kwik-Dev/kwik5-siteground`). `lib/release.lua`'s `CHANNELS` table
is the only place a coordinate lives.

| channel | published by | asset | pinned by |
| --- | --- | --- | --- |
| `cli` | this repository | `kwik_<version>_<os>_<arch>.tar.gz` | `cli.version` |
| `template` | `kwik5-project-template` | source archive (a tag) | `template.commit` |
| `plugin` | `kwik5-plugin` | `kwik5-plugin.tgz` | `plugin.tag` + `plugin.digest` |
| `exporter` | `kwik5-exporter` | `com.kwiksher.kwik5.exporter_PS.ccx` | `exporter.tag` + `exporter.digest` |

Two consequences worth stating in the spec rather than discovering later:

- **The template is pinned by commit, not digest** — its artifact *is* the tag, and a source
  archive has no asset digest. `resolve("template")` therefore returns the release itself.
- **A channel may be unreachable without being broken.** `kwik5-CLI`, `kwik5-plugin` and
  `kwik5-exporter` are private repositories, and `kwik.http.download` sends no credentials, so an
  asset on a private release cannot be fetched anonymously. Until those repositories are public
  (or the CLI grows an authenticated path) the plugin and the panel are fetched from the
  **legacy** repository — the template — which `M.LEGACY_REPOS` records and every report says
  out loud rather than falling back silently.

### 16.2 What `kwik install` verifies, in order

1. resolve the channel (or the pinned tag under `--frozen`);
2. download to a temporary file and verify the asset's **sha256** against the release's own
   digest, because an asset the CLI cannot check is not an asset it can install;
3. read the **version file** the artifact declares (`version.txt`: `version=`,
   `requires.cli=`, and for the panel `protocol=`), and refuse when it contradicts the tag it was
   published under (exit 5) or the floor it declares cannot be met (exit 3). An artifact that
   declares nothing — every release made before this landed — installs, with a note;
4. apply atomically: the new tree is staged beside the old one and swapped in, so a failure
   leaves the project exactly as it was (§27.2 step 3);
5. record the pins in the manifest (§11, `manifestVersion: 2`).

### 16.3 The update feed

`versions.json` in this repository is a **notification feed, not an install source**: one file
with the four latest tags, served from `raw.githubusercontent.com`, fetched with an ETag and
cached for 24 hours at `~/.kwik/update-check.json`. `doctor`, `version --check` and `update` read
it; nothing else does, so a command that does work never waits on the network (§10). Pins still
come from each repository's own release, which is why a stale feed can never install the wrong
thing — the worst it can do is fail to mention something newer.

## 17. Non-goals (v1)

- Installing the `.ccx` (download only — D-H).
- `create_book`-style scaffolding and exporter UI automation.
- Building device binaries (Solar2D's own pipeline).
- Adopting pre-existing/hand-made clones (D-I).

*(Amended 2026-10-01: native module installation is now in scope — D-E revised, §27; PSD
authoring is a wrapper over the template's Python tool — D-K, §27. Amended 2026-10-04: icon
PSD/image generation is in scope as `kwik icon` — a second wrapper over the same toolchain,
D-M/D-N, §29.)*

## 18. Implementation status (refreshed 2026-10-03; Phases 0–7 landed)

Built and verified on macOS arm64, Go 1.26.4, gopher-lua v1.1.2. Binary `kwik`, 9.4 MB.
Locked answers: **Q2** embed the Lua in the binary (`--lua-dir` overrides it for
development), **Q3** macOS-first, **Q4** module `github.com/Kwik-Dev/kwik5-CLI`.

*(The table below was first written 2026-09-28 and is kept as the §18 baseline; the rows now carry
the state after Phases 0–7 landed on `main` — see `docs/HANDOFF.md` for the authoritative,
current status. Every command spec'd through §27 is implemented; the CLI surfaces still
outstanding is `asset … --copy` (§23.3, Q34). `kwik icon` (§29) landed 2026-10-04.)*

| Area | State |
|---|---|
| Go host (`host/`): `exec`, `spawn`, `fs.*`, `http.download`, simulator/skins discovery, `json`, args | done |
| Embedded Lua loading (`embed.go`, `cmd/kwik/main.go`) + `--lua-dir` | done |
| `cli.lua` dispatch, aliases, exit-code contract | done |
| `kwik version` (+ `--json`), `kwik help` (incl. the §24 syntax topics) | done |
| `kwik doctor` (environment, project, release channel; `--offline`) | done |
| `kwik run` (pre-flight + detached launch, `--console`, `--follow`, output log) | done — launch verified with a stand-in command |
| `kwik run --editor` (scale, skin, singleton, refresh, activate, open-log) | done |
| `kwik book` / `kwik page` (§19): bare nouns list, `new`/`add` create | done |
| Modify / remove (§20): `layer set`, `page`/`layer`/`book remove` | done |
| Rename (§21): `book`/`page`/`layer rename` | done |
| `kwik new` (clone → strip → modules → exporter → manifest → git) | done, verified end-to-end |
| `kwik update` (installer, `--exporter`, manifest, `--dry-run`) | done |
| B1/B2 failure diagnosis (`release.diagnose_install_failure`) | done |
| `--json` for `doctor` / `update` | done |
| `--yes` | done — the `new`/`update`/`install` approval prompt |
| `kwik update --no-skins` | done |
| Go/Lua unit tests (§15) | done — `go test ./...` + `./kwik test` (665 pass) |
| Windows / Linux paths (§12) | Windows through WSL, done: detection, `wslpath` translation, Windows-only discovery, `tasklist` singleton; Linux unsupported |

**Landed after this table was written:** §19–§21 CRUD (`page`/`book`/`layer` verbs), §22
`interact`/`request`/`screenshot` (+ `run --http-server`), §23 `asset`, §24 syntax help, §25
`record`, §26 nested layers, §27 `font`/`install`/`psd`, `kwik editor` (the controller +
JSONL protocol), and `run --mode` (§8.2). `--copy` (§23.3) is the only spec'd CLI flag not yet
implemented.

### 18.1 Verification runs

| Command | Result |
|---|---|
| `kwik new TestBook4 --template <local clone with B1 fixed>` | exit 0 — modules installed (plugin `20260518-1743`), exporter 26,416,585 B, `.kwik/project.json` written, `git status` clean, one initial commit |
| `kwik new X` against upstream `develop` | exit 8 with the exact B1 diagnosis (expected until the fix is pushed) |
| `kwik doctor TestBook4` | exit 0, every check `ok` |
| `kwik new TestBook4` (again) | exit 3 (target not empty) |
| `kwik update TestBook4 --dry-run` | exit 0 |
| `kwik run <dir with no manifest>` | exit 9 |
| `kwik bogus` / `kwik new` (no name) | exit 1 |

### 18.2 Ordering decision made during implementation

The initial commit is created **last**, after the exporter download and the manifest
write, so `kwik new` leaves a clean `git status`. Two files would otherwise dominate that
commit and are therefore ignored before it happens: `.kwik/logs/` (the run log) and
`UXP/*.ccx` (the ~25 MiB exporter bundle). `new` appends both lines to the project's
`.gitignore` idempotently, via `project.ensure_gitignored`, and the initial commit picks the
`.gitignore` up; `run` and `update --exporter` call the same helper for projects created
before this existed. The **manifest stays tracked** — `kwik update` showing
`.kwik/project.json` as modified is accurate, since it records the plugin tag and digest.

### 18.3 Repo layout as built

```
kwik5-CLI/
├── go.mod, go.sum, .gitignore, SPEC.md, embed.go, preload.go
├── .github/workflows/   ci.yml (build/vet/test), release.yml (GoReleaser on v*)
├── .goreleaser.yaml      the release archives (SPEC §16)
├── install.sh            curl | sh installer
├── cmd/kwik/main.go        Go host: VM, embed, preload, exit code
├── host/                   exec.go fs.go http.go platform.go json.go host.go
├── lua/
│   ├── cli.lua             dispatch + exit-code contract
│   ├── lib/                args log shell project sim release editor template scaffold layer classes scene mustache http seal
│   └── commands/           new update run doctor book page layer command interact request screenshot test version help provenance verify
├── test/go/                Go unit / contract tests (package gotest)
└── kwik                    built binary (gitignored)
```

The hello-world spike (`main.go`, `hello.lua`, `hello`) was removed from the repo and
copied to `/tmp/kwik5-spike-backup/` before deletion.

## 19. Book and page scaffolding (`kwik book`)

Status: **implemented** — `lua/lib/scaffold.lua`, `lua/commands/book.lua`,
`lua/commands/page.lua`, `test/go/scaffold_test.go` (2026-09-29). Ports
`Scripts/create_book.command` and `Scripts/create_book_class.command`
(and the `.bat` twins, which are behaviourally identical)
into the CLI, the same way `--editor` ports `startSolar2D.command`.

### 19.1 What the two scripts do today (verified)

| | `create_book.command` | `create_book_class.command` |
|---|---|---|
| Usage | `create_book.command [dst] [book] [pages…]` | `--dst=. --book=X --pages=a,b --src=<layer.lua> --class=<name>` |
| `dst` means | the Solar2D directory (`create_book.command Solar2D MyBook`) | `.` **after** the script has run `cd Solar2D` |
| Pages | space separated (`page1 page2`) | comma separated (`page1,page2`) |
| Extra per page | copies `Scripts/background.lua` → `layers/background.lua` | copies `--src` → `layers/<layer>.lua` **and** `layers/<layer>_<class>.lua`, then rewrites `emitter_gemini.lua` → `<page>.json` in the class file |
| Scene | `layers = { { background={} } }` | `layers = { { <layer> = { class= { "<class>" }} } }` |
| Both | create the skeleton, write `<page>.lua`, `index.lua`, `assets/model.lua` | same |

The per-page skeleton both create (under `<solar2d>/App/<book>/`):

```
<page>.lua
index.lua                     # local scenes = { 'page1', 'page2', } ; return scenes
assets/model.lua              # local M = { audios = {}, sprites = {}, videos = {} }
assets/images/<page>/
commands/<page>/
components/<page>/audios/{long,short,sync}/
components/<page>/{groups,layers,page,timers,variables,joints}/
models/<page>/
```

Platform divergence is real but shallow: the `.command` uses `sed -i ''` and the `.bat` uses
PowerShell `-replace` for the same substitution, and the `.bat` quotes paths the `.command`
leaves unquoted. Everything else matches clause for clause, including the defaults.

### 19.2 Defects the port has to fix

1. ~~**The default `--src` is dead.**~~ — **fixed upstream on 2026-09-29.** When this was first
   investigated, `lua_modules/kwiksher/resources/template/components/pageX/layer/bg.lua`
   existed only in the exporter's `base-proj` (inside the `.ccx`) and not in an installed
   project. The owner then re-uploaded `kwik5-plugin.tgz` for the *same* tag `20260518-1743`
   with the template tree included — 13,626,921 bytes and 1195 entries, against 13,219,575
   bytes and 1013 entries before, 182 of them under `resources/template/`. Verified by
   installing it: a fresh `kwik update` leaves
   `resources/template/components/pageX/layer/bg.lua` (1144 bytes) in place. **So `--layer`
   may keep a default; it no longer has to be required.**
2. **The default `--class=button` has no sibling, and cannot have one.** The class mechanism
   requires `<layer>_<class>.lua` next to `<src>`. That is how the readme's particle workflow
   works: a user's own `rect_0.lua` plus their `rect_0_particles.lua`. But **no shipped file
   forms such a pair**: `layer/` has `bg.lua` and no `bg_button.lua`; `interaction/` and
   `replacement/` hold `layer_button.lua`, `layer_particles.lua` and friends, but no plain
   `layer.lua`. The shipped default combination (`layer/bg.lua` + `--class=button`) can
   therefore never work, and neither script checks the `cp`, so it silently continues and
   writes a scene referencing a layer that was never copied. `--class` is usable only with a
   caller-supplied pair — which is why §19.4 makes it require an explicit `--layer` and
   validates the sibling.
3. **`index.lua` and `assets/model.lua` are overwritten every run**, so adding pages to an
   existing book replaces the scene list with only the new pages. Both scripts, both
   platforms.
4. **Two different page-list syntaxes and two different meanings for `dst`** (table above).
5. **The substitution is a project-specific hack**: nothing in the template or the installed
   plugin references `emitter_gemini.lua`, and it is hardcoded in four places.
6. **`create_book_class_readme.md` documents a script that does not exist**
   (`create_book_page.command` — the real name is `create_book_class.command`) and a path that
   does not match the layout (`Solar2D/template/…`; it is
   `Solar2D/lua_modules/kwiksher/resources/template/…` now that the template ships in the
   plugin).
7. Unquoted `$dst` / `$book` in the `.command` versions break on paths containing spaces.

### 19.3 Command surface

The domain has three nouns — **book**, **page**, **layer** — and one modifier: a layer may have
a **class**, which is a variant file `<layer>_<class>.lua` plus a `class = { "…" }` entry in
the generated scene.

The scripts collapse that into two flag-heavy commands with disjoint conventions. The CLI
separates the nouns, which makes `create_book` and `create_book_class` *the same command*, with
the layer/class flags optional:

```
kwik book                          list the project's books
kwik book new <book> [<page>…]     create a book, optionally with its first pages

kwik page [<book>]                 list a book's pages
kwik page add [<book>] [<page>…]   add pages, optionally with a layer and classes
```

Flags, for `book new` and `page add` alike:

```
[--book <book>] [--pages <pages>]
[--layer <file.lua>] [--class <name>[,<name>…]] [--no-layer]
[--replace <from>=<to>] [--no-replace] [--select]
[--project <path>] [--force] [--dry-run] [--json]
```

`--select` follows the noun: on `book new` it points the simulator at the new book
(`env.book` in `Solar2D/main.lua`), on `page add` at the new page (`env.page`).

| Script | CLI |
|---|---|
| `create_book.command [dst] [book] [pages…]` | `kwik book new <book> <page>…` |
| `create_book_class.command --book --pages --src --class` | `kwik page add <book> <page>… --layer <file> --class <name>` |

**Why `kwik page add` and not `kwik book page add`.** The book is already selected by
`--book` (or resolved, §19.3), so a `book` level in the command path would carry no information
`--book` does not — the project is the only real container. Flat nouns also match the scripts,
match how the project already thinks (`App/<book>/<page>.lua`, `env.page`), and leave room for
`kwik layer` later without going a level deeper.

- Bare `kwik book` and bare `kwik page` **list**, mirroring `git branch` / `git remote`. Creation
  is always an explicit verb (`new`, `add`), so a typo cannot silently create directories; a
  mistyped `kwik page MyBook page1` is a usage error pointing at `kwik page add`.
  `kwik page list` is accepted as an explicit alias for the bare form.
- `book new` creates the book and its first pages; `page add` adds pages to a book, creating it
  if it does not exist (which is what `create_book_class` does with its `mkdir -p`).
- Listing exists for discoverability and for agents: it reports what is on disk and what
  `index.lua` names, so a caller never has to parse the Lua itself.
- Aliases: `book create` → `book new`.

**`<pages>`** accepts commas, whitespace, repeated `--pages`, and bare positionals:
`--pages a,b`, `--pages "a b"`, and `a b c` all mean the same list. Duplicates are dropped and
order preserved. With no pages at all, `page1` is used (script parity).

**Book resolution** (the scripts hardcode `MyBook`): `--book` → `env.book` in
`Solar2D/main.lua` → the single directory under `Solar2D/App/` → exit 3 listing the candidates.

**No `--dst`.** The project comes from the manifest like every other command (D-I, exit 9 when
absent), and the CLI already knows `<project>/Solar2D`. That removes both of the scripts'
contradictory meanings of `dst` at once (§19.2.4).

**`--layer` resolution:** an absolute path is used as-is; otherwise it is tried relative to the
project root, then to `<project>/Solar2D` (the scripts' cwd). Whichever matched is printed, so
there is no ambiguity. `--src` is accepted as an alias for `--layer`.

### 19.4 Layers and classes

A page has **one or more layers**, and `--layer` is repeatable so the whole page can be
created in one pass. Each layer's classes ride along in its own flag value, which keeps the
binding independent of flag ordering:

```
--layer <file.lua>[@<class>[,<class>…]]         repeatable
--class <name>[,<name>…]                        attaches to the last --layer
--command <name>[,<name>…]                      fills the scene's commands list
```

Two shapes for a page's `layers` entry:

- **no `--layer`** — the default layer: the plugin's
  `resources/template/components/pageX/layer/bg.lua` copied to
  `components/<page>/layers/bg.lua`, and `layers = { { bg={} } }`. `Scripts/background.lua`
  remains reachable as `--layer Scripts/background.lua` (Q11); `--no-layer` skips even that,
  for a bare skeleton.
- **`--layer <file.lua>`** — copy it to `components/<page>/layers/<layer>.lua`, where `<layer>`
  is the file's basename without `.lua`, and emit one `{ <layer> = … }` entry. With several
  `--layer` flags the entries are comma-separated, in order:

  ```lua
  layers = { { bg={} }, { rect_0 = { class= { "blink" } } }, { ellipse_0={} } }
  ```

  The single-layer form is byte-for-byte what the scripts emit.

**`--class` is repeatable and comma-separated** — the scripts support exactly one class, this
is a strict superset. For each name `c`, the sibling `<file-dir>/<layer>_c.lua` must exist; it
is copied to `components/<page>/layers/<layer>_c.lua`. A missing sibling is exit 3 naming the
exact expected path instead of a half-built page (§19.2.2), and a bare `--class` with no
`--layer` at all is exit 1. A layer named twice is exit 3.

**`--command`** is the same kind of superset for the scene's `commands` list; it records the
names, not the command modules (those are code, like a layer's generated geometry).

**Substitutions inside class files.** The scripts hardcode one project-specific rewrite; it
becomes a small explicit table:

- default: `emitter_gemini.lua` → `<page>.json` (parity with both scripts, §19.2.5), applied
  only when that text is present, and named in the output;
- `--replace <from>=<to>` adds or overrides entries, and `{page}` in `<to>` expands to the page
  name — so the default is equivalent to `--replace emitter_gemini.lua={page}.json`;
- `--no-replace` disables substitution entirely, for layers that need none.

### 19.5 Behaviour, and where it deliberately differs

Fixes for §19.2, in the same spirit as `--force` (§6.1): never destroy what is already there.

**Generated files are byte-for-byte the scripts' output.** The CLI carries its own templates
for:

```lua
-- <page>.lua
local sceneName = ...
--
local scene = require('controller.scene').new(sceneName, {
    components = {
      layers = { { background={} } },
      audios = { },
      groups = { },
      timers = { },
      variables = { },
      page = { }
    },
    commands = { },
    onInit = function(scene) print("onInit") end
})
--
return scene
```

```lua
-- assets/model.lua  (only when missing)
local M = {
  audios = {}, sprites = {}, videos = {}
}
return M
```

`index.lua` is the one file that is **merged rather than written**:

- missing → create, one page per line, quoted, trailing comma, `local scenes = { … } return scenes`;
- present and matching that shape → existing names are preserved **in order**, new pages are
  appended, duplicates are not repeated;
- present but unrecognised (someone's hand-written Lua) → **exit 3** with the exact line to add
  by hand, rather than guessing. `--force-index` regenerates it from the given pages for
  automation, and is documented as destructive.

Other rules:

- **`<page>.lua` and copied layer files are never overwritten.** An existing page is reported
  and skipped; `--force` overwrites those page files only — never `index.lua`, never
  `model.lua`.
- **`--dry-run`** prints the whole plan (pages, files, the index merge result, substitutions)
  and writes nothing. `--json` reports the same as machine-readable output.
- Exit codes are the existing ones: 9 not a project, 3 conflicts (book exists without
  `--force`, page exists, missing layer/class sibling, unparseable `index.lua`), 1 usage.

### 19.6 Consequences

- Once ported, `Scripts/create_book*.command|.bat` are redundant in user projects. Removing
  them from `kwik5-project-template` is an upstream decision, and existing projects still have
  their copies — so the CLI must not depend on the scripts, only on `Scripts/background.lua`
  for the default layer.
- The port is portable by construction: substitutions happen in Lua, so the BSD-`sed` /
  PowerShell divergence disappears, and the path quoting bugs cannot recur.
- **Future commands this shape leaves room for**: `kwik page remove`,
  `kwik book select`. `kwik layer add` is now implemented: it creates a layer on pages that
  already exist, either from a template (the layer kinds and assets of §19.9) or by copying
  a source file with `--layer <file>[@<class>]`, which is the same resolution, class-sibling
  and substitution rule `page add --layer` uses.

### 19.7 Decisions needed before implementing

**Q9.** ~~Confirm the shape~~ — **resolved: flat.** `kwik book` / `kwik book new` / `kwik page` /
`kwik page add`, not `kwik book page add`, at the owner's suggestion. The book is already
selected by `--book`, so a `book` level in the command path carried no information it did not.

**Q18.** Bare-noun semantics: `kwik page` with no subcommand **lists** (proposed, mirroring
`git branch`), or **adds** the pages given as positionals? Listing is proposed because an
implicit action is magic — `kwik page MyBook page1` should be a usage error pointing at
`kwik page add`, not an accidental directory tree.

**Q10.** Confirm `--class` being repeatable (superset of the scripts, which allow one).
*Proposal: yes.*

**Q11.** Default layer when `--layer` is absent. `Scripts/create_book.command` copies
`Scripts/background.lua`, but the editor's own `create_page` copies
`$plugin/template/components/pageX/layer/bg.lua` — and the two paths disagree. Since the CLI is
the editor's sibling and the editor's choice is now viable (§19.2.1, the re-upload), the proposal
is to **follow the editor**: default to `bg.lua`, with `Scripts/background.lua` reachable as
`--layer Scripts/background.lua` for the `create_book` behaviour, and `--no-layer` for a bare
skeleton. See §21.5.

**Q12.** `index.lua` on an unrecognised file: refuse (exit 3) and let the user edit it, or add
`--force-index` to regenerate destructively? *Proposal: refuse by default, provide
`--force-index`, and document that it drops anything it cannot parse.*

**Q13.** The `emitter_gemini.lua` rewrite: default-on for parity with `--no-replace` to disable
(proposed), opt-in only, or dropped entirely now that `--replace` exists?

**Q14.** Should the create commands also point the simulator at what they made, by updating
`env.book` (from `book new`) or `env.page` (from `page add`) in `Solar2D/main.lua`?
*Proposal: opt-in `--select` — the scripts never did this, and it edits a tracked file, so it
should be asked for, reported, and idempotent.*

**Q15.** Confirm `--layer` resolution: absolute, else project root, else `Solar2D/`, printing
the one that matched. *Proposal: yes — it accepts both the readme's paths and
project-root-relative ones without ambiguity.*

**Q16.** Confirm the book-resolution default (`--book` → `env.book` → the only book).
*Proposal: yes; it beats the scripts' hardcoded `MyBook`.*

**Q17.** Once the CLI can do this, do `create_book*` stay in `kwik5-project-template` for users
on older CLIs, or are they removed?

### 19.8 Resolved at implementation (2026-09-29)

- **Q10 yes** — `--class` is repeatable and comma-separated.
- **Q11 editor parity** — the default layer is the plugin's `bg.lua`, with
  `Scripts/background.lua` reachable as `--layer Scripts/background.lua`, and
  `--no-layer` for a bare skeleton.
- **Q12 refuse, with `--force-index`** — an `index.lua` the parser cannot read is exit 3;
  `--force-index` regenerates it destructively.
- **Q13 default-on** — `emitter_gemini.lua` → `<page>.json`; disable with `--no-replace`,
  extend with `--replace from=to` (`{page}` expands to the page name).
- **Q14 opt-in `--select`** — updates `env.book` (and `env.page`) in `Solar2D/main.lua`,
  reports the change and is idempotent.
- **Q15/Q16 yes** — layer and book resolution as proposed.
- **Q17 unanswered here** — removing `create_book*` from `kwik5-project-template` is an
  upstream decision; the CLI does not depend on them.

Two deliberate departures from §19.5's letter:

- **Book skeleton.** §21.5 corrects `book new` to the editor's full book-level skeleton
  (which `Scripts/create_book.command` does not create); that is what shipped, and Q29 is
  therefore **yes**.
- **`index.lua` quoting.** The scripts emit `'page1', 'page2',` on one line; the CLI emits
  the editor's one-per-line double-quoted form, which the reference books use and which the
  parser accepts in either style. Headers and comments are preserved when merging.

Implemented as a **superset** of §19.4/§19.5, because reproducing a real book needs it: `page
add` accepts repeated `--layer <file>[@<class>,…]` (one page, all layers, one pass) and
repeated `--command`, and renders the scene's `layers`/`commands` accordingly. The one-layer
case is unchanged, and `page add --select` now sets `env.book` as well as `env.page` so it can
point the Simulator at a page in another book.

The generated `<page>.lua` keeps the scripts' inline shape from §19.5, so a CLI-made page
is byte-comparable with one the shell scripts make. The editor's newer
`resources/template/pageX.lua` renders a `local model = {...}` shape instead; adopting it
would change every generated scene and is a separate decision. `test/specs/animation/`
(lunatest suites, run by `kwik test`) builds the same layer/class structure from scratch and
compares the two shapes **semantically**: it parses the reference's editor shape and the scene
the CLI generates.

#### 19.8.1 Two paths: from scratch (default), exporter import (opt-in)

A layer can come into being in two ways, and they must not be confused. The CLI never reads
the exporter's output on its own initiative.

| | **from scratch** — the default | **exporter import** — opt-in |
|---|---|---|
| how | `kwik layer add <layer>`; `page add` without `--layer` uses the plugin's `bg.lua` | `kwik layer add <layer> --layer <file>[@<class>]`, or `page add --layer <file>` |
| what the CLI does | renders the plugin's own template (`shape/new_rectangle.lua`, `new_ellipse.lua`, `new_text.lua`, `new_image.lua`) with defaults, and generates the dummy image when the layer is an image | copies the file — and its `--class` siblings — verbatim, applying only the `emitter_gemini.lua → <page>.json` substitution |
| whose file is it afterwards | the CLI's: `layer set` owns its `_properties.lua`, `add --force` replaces it | the exporter's: the first line is `-- $weight=…`, §20.1 marks it unsafe to edit, and **the next export rewrites it** |

The import path exists because an exporter-generated layer carries geometry — the PSD's
bounds, x/y, colour, sprite type — that the CLI has no way to invent. It is **always an
explicit request**: the CLI does not scan `components/<page>/layers/` looking for files to
adopt, and it never opens the exporter's output unless a `--layer` argument points at it.

`layer add` says which path it took: `"source": "generated" | "exporter" | "file"` in `--json`,
and a `warn` line naming the layer when the imported file is exporter-owned.

Both paths are tested. `test/internal/layer/` covers from scratch (shape kinds, size presets,
generated dummies, conflicts) and the import; `test/specs/animation/` rebuilds a real book
**from scratch** — `page add --no-layer`, then one `kwik layer add --shape … --class …` per
layer, with each class rendered from the plugin's `defaults/<class>.lua` — and
`test/specs/animation/import_spec.lua` is the single opt-in case that pulls an exporter file in
with `--layer` and checks it is byte-identical to the source. Nothing else in the animation
suite reads exporter output.

### 19.9 Layer kinds and assets

Status: **implemented** — `lua/lib/layer.lua` (kinds, sizes, templates, dummy
images), `lua/lib/scene.lua` (the `layers` list inside a page scene, both shapes),
`lua/lib/mustache.lua` (the plugin's templates are Mustache), `host/image.go`
(`kwik.image.write`), `lua/lib/binding.lua` (the class ↔ command check `layer add` and the two
create verbs share), `lua/commands/layer.lua` (`list`, `add`, `set`, `remove`, `get`,
`diff`), and `test/internal/layer/` (lunatest cases). This is what `kwik layer add` (above),
`kwik layer set` / `kwik layer remove` (§20) and `kwik layer rename` (§21) have to agree on:
a layer draws one of two things, and the CLI must know which before it can create or change one.

| Kind | Runtime | Needs a pixel asset? | Generated from |
|---|---|---|---|
| **image** | `components.kwik.layer_image` | **yes** — `assets/images/<page>/<layer>.png` (or `.jpg`), with optional `@2x`/`@4x` | `resources/template/components/pageX/shape/new_image.lua`, `layer/layer_image.lua` |
| **shape** (default) | `components.kwik.layer_shape` — `createRectangle` / `createCircle`, or `display.newText` for text | **no** — drawn as a vector | `shape/new_rectangle.lua`, `new_ellipse.lua`, `new_text.lua`, `layer/layer_shape.lua`, `layer_text.lua` |

**A class file must be runnable, not just parseable.** `lua/lib/classes.lua` renders a
class from the plugin's `<group>/defaults/<class>.lua` plus a `<group>/layer_*.lua`
template, and the result has to give the runtime what it asks for: the module returns itself
through its `components.kwik.layer_<x>` mixin (the template usually ends with that; the CLI
appends it when a template omits it, as `animation/layer_filter.lua` does), and an effect
class (`filter`/`composite`/`generator`) carries a populated `filterTable` entry for its
effect — the plugin's own `defaults/filters.json` supplies the parameters. The animation
specs assert this contract against the reference's own class file, because a class that
merely compiles can still fail the moment the Simulator loads the page.

The defaults mix the exporter's positional colour tables with the named form the templates read,
so `normalize` rewrites a **three- or four-element** positional numeric table to `{ r, g, b }` /
`{ r, g, b, a }` (`sync`'s `fontColor = {0,0,1}` → `{ 0, 0, 1 }`), and a Mustache **variable**
whose value is a table renders its array part comma-joined instead of Lua's `table: 0x…`
(`sprite`'s `frames = {1,2}` → `frames = { 1, 2 }`). Both belong to the CLI's renderer: the
plugin's templates ship as they are, and the generator normalizes what they ask for (ISSUES
#25/#26).

**`--action <key>=<value>` binds the class's `M.actions` table** (repeatable; a leading
`actions.` is accepted). The defaults carry placeholders — `interaction/defaults/button.lua`
leaves `onTap = ""` — so without it a generated button has no action name to relay and its
tap reaches `UI.scene` as a nameless event. The exporter writes the real name from the
editor (`onTap = "actWitch"`); `kwik layer add … --class button --action onTap=actWitch`
does the same. `layer set --class` can still edit `M.properties` afterwards (`eventType`,
`mask`, `over`), but the action binding is generation-time.

**The binding is checked against the page's commands.** A generated class's effective
`M.actions` (its defaults with `--action` merged) is resolved when `layer add` runs —
including `--dry-run`: a non-empty value must be listed in the page's scene `commands`
list *and* have both `commands/<page>/<value>.lua` and
`models/<page>/commands/<value>.json`, or the add exits **3** naming the class, key, value
and what is missing (`no command <name> on <page>` / `command <name> has no module` / … `no
model`). An empty value is a **warning**, not a failure — and only when the page has
commands, so a class generated for a command-less page stays quiet. `kwik layer get`
reports each binding and its status (`ok` / `unknown command` / `no module` / `no model` /
`unbound`) in text and `--json`; it is a report, so a finding never changes its exit code.
In `--json`, each page also carries a `warnings` array: one string per binding finding that did
not fail the add (the empty-binding case), and empty when there is none.

**`book new` / `page add` run the same check on a class they copy.** Those verbs take a class
sibling as it is (`--layer <f>@<class>`, or `--class <c> --src <f>`) instead of generating it, and
they only record command *names* (`--command`) — the module and model are materialized later by
`kwik command add --from`. The resolution is the same, but the severity is not: an action naming
a command the new page's list does not have is exit **3**, while a
listed command whose module or model is not written *yet* is a **warning** naming the class, key,
value and the `kwik command add` that would fix it (an empty binding warns as above). It runs
once per page **before any file is written**, and in `--dry-run` too, so a refused create leaves
the project untouched.

`kwik layer list` reads only the **scene**, so it cannot show that: it reports which layers
and classes a page names, not what their files contain. `kwik layer get <layer>` prints each
own file's path, size and digest (`--class`, `--content`, `--json`), and `kwik layer diff
<layer> --against <project>` prints a unified line diff for every code/`_properties`/class
file that differs between two projects.

`kwik layer get <layer> --summary` reports the class's `M.properties` and `M.actions` read
**textually** (a generated class may not parse — ISSUES #24–#26) instead of the file list, and
`kwik layer diff <layer> --against <project> --summary` compares those key/value maps: a
reformatted file with the same values is `identical`, and every difference is `only here`,
`only against` or `changed`. Both read **each project's own scene** for its class list and
compare the **union**, so a class only the reference declares (or only this project does) is
still reported rather than invisible (ROADMAP 4.2).

The discriminator is the template the layer file came from, and it is visible in the file
itself:

- **image** — `kind = "pixel"`, `type = "png" | "jpg"`, `require("components.kwik.layer_image")`,
  and `imagePath = "<page>/<name>.<type>"`; no `shapedWith`.
- **shape / text** — `shapedWith = "new_rectangle" | "new_ellipse" | "new_text"` and no `type`;
  the plugin's `layer_shape.createRectangle` / `createCircle` builds it, or `new_text.lua` calls
  `display.newText` directly.

Real examples: `App/BTree_test/components/animation/layers/background.lua` is an image layer
(`kind = "pixel"`, `type = "png"`), and `App/animation/components/blink/layers/rect_0.lua` is
`shapedWith = "new_rectangle"`.

**`kwik layer add` creates a shape by default.** A shape needs no asset, so it can always
succeed, and it leaves a visible, editable object; an image layer cannot exist without pixels.
`--image` asks for an image layer instead, and `--shape
<new_rectangle|new_ellipse|new_text>` picks the shape. Adding a layer whose name already exists
on the page is exit 3 unless `--force`.

```
kwik layer add <layer> --book <book> --pages <pages>…
        [--shape new_rectangle|new_ellipse|new_text]     # default: new_rectangle
        [--image] [--type png|jpg]                       # image layer instead of a shape
        [--size ss|s|m|l|ll|<WxH>]                       # default: m (½ of the short edge)
        [--x <n>] [--y <n>] [--rotation <deg>]           # default: tiled, rotation 0
        [--dummy-size ss|s|m|l|ll|<WxH>] [--dummy-color <name|#rrggbb>] [--no-dummy]
        [--layer <file>[@<class>,…]]                     # opt-in: import instead of generate
        [--replace <from>=<to>] [--no-replace]           # class-file substitution
        [--force] [--dry-run] [--json] [--project <path>]
```

**`--layer` switches to the import path** (§19.8.1): the file is copied, with its class
siblings, instead of rendering a template. It is mutually exclusive with `--image`/`--shape`,
and the report says `source = "exporter"` when the file starts with `-- $weight=`.

**Asset resolution for an image layer**, in order:

1. `<book>/assets/images/<page>/<layer>.png`, then `.jpg`, then `.jpeg` — **use it as it is**.
   The `@2x` / `@4x` files are optional Solar2D suffixes; a suffixed file alone is still the
   image, and none of them is touched.
2. otherwise **generate a dummy**, so the layer renders immediately and can be replaced later by
   dropping a real file of the same name. It is a flat image, sized and coloured by flag:
   | flag | values | default |
   |---|---|---|
   | `--dummy-size` | `ss` (a fixed 64 × 64), `s` (¼ of the canvas), `m` (½), `l` (¾), `ll` (the whole canvas), or an explicit `<WxH>` | `m` |
   | `--dummy-color` | `magenta`, `gray`, `white`, `black`, `red`, `green`, `blue`, `yellow`, `cyan`, `#rrggbb` | `magenta` |
   | `--type` | `png` \| `jpg` | `png` |

   The canvas is the Kwik/PSD coordinate space the layer's `x`/`y`/`width`/`height` already live
   in: **1920 × 1280** for the template's landscape default (`build.settings`
   `orientation.default = "landscapeRight"`), **1280 × 1920** for portrait. It is 4 × Solar2D's
   `config.lua` content size (`320 × 480`) — exactly what `app.getPosition`'s `x * 0.25` maps
   onto, and what `Scripts/background.lua` hard-codes as `1920/4, 1280/4`.

   Each preset is a fraction of that canvas, keeping its aspect ratio — except `ss`, which is a
   fixed small swatch (the reference's own `rect_0`/`ellipse_0` are 62 × 59 and 67 × 67, so a
   canvas fraction would dwarf them). Landscape sizes shown:

   | preset | basis | 1x (landscape) | `@2x` | `@4x` |
   |---|---|---|---|---|
   | `ss` | fixed | 64 × 64 | 128 × 128 | 256 × 256 |
   | `s` | ¼ | 480 × 320 | 960 × 640 | 1920 × 1280 |
   | `m` | ½ | 960 × 640 | 1920 × 1280 | 3840 × 2560 |
   | `l` | ¾ | 1440 × 960 | 2880 × 1920 | capped (long edge 4096) |
   | `ll` | 1 (the canvas) | 1920 × 1280 | 3840 × 2560 | capped (long edge 4096) |

   The chosen size is also written into the new layer's `width`/`height` (design units), so the
   dummy is not stretched, and `--dummy-size 800x600` overrides the presets — the presets are a
   shorthand, not a constraint. `magenta` is the default colour because a dummy that has not been
   replaced yet should be impossible to miss.

   The dummy is written at the chosen size **and at 2× and 4×**, as `<layer>@2x.png` /
   `<layer>@4x.png`, matching the `imageSuffix` the project's `config.lua` declares
   (`{["@2x"]=2.0, ["@4x"]=4.0}`), so it is scale-correct. Past a 4096 px long edge the `@4x`
   file is written at the cap instead — for a flat colour that is visually identical, and it
   keeps an `ll` dummy from being a 7680 × 5120 allocation.

   `--no-dummy` refuses instead (exit 3), for a caller that would rather be told than get a
   placeholder.

   **A `path` class gets a generated curve the same way.** The runtime reads `path.filename` at
   `create` time and returns without `buildAnim` when the file is missing, so
   `kwik layer add --class path` writes `<book>/assets/images/<page>/<layer>_Path_open.json` — a
   four-point curve around the layer — when the exporter's own curve is not present, and fills
   `path.filename` with it. An existing file is left alone; `--dry-run` plans both files.

   A shape needs no dummy: it is created at the `m` preset with a `gray` fill, and its geometry
   is then `kwik layer set`'s job (§20). The same presets are what the shape uses, so a layer's
   size means the same thing whichever kind it is.

   **Placement tiles the page.** A generated layer is centred in the next cell of the largest
   grid of `<width> × <height>` cells that fits the canvas (2 × 2 for the default `m`), in scene
   order, so a page built one `layer add` at a time does not stack every layer on the centre.
   `--force` replacing a layer keeps its slot; once the grid is full the next pass cascades by a
   small step, so no two layers ever sit on exactly the same point. `--x`/`--y` (and `--rotation`)
   override the tiled position at creation; afterwards a specific position is `kwik layer set`'s
   job (§20). `--layer` imports bring their own geometry and ignore both.

Generating the dummy, rather than copying a shipped file, is deliberate: the plugin's own
`resources/template/assets/images/pageX/bg.png` is 1000 × 520, its `@2x`/`@4x` are byte-identical
to the 1x (verified: `9a8a858b…`, 39,955 bytes each, so not scale-correct), and it can be neither
sized nor coloured per layer. An earlier draft of this section copied it; the presets above
supersede that.

The dummy is only ever written for a layer that has no image, and an existing asset is never
overwritten.

This does not change `page add`'s default layer (the plugin's `layer/bg.lua`, §19.4), which is a
plain `newModule` layer rather than one of the `shape/new_*` templates. §19.9 governs the layers
the CLI creates itself with `layer add`.

**What each CRUD verb does**

| verb | code | asset |
|---|---|---|
| `layer add` (shape, **default**) | write `layers/<layer>.lua` from `new_rectangle.lua`, add the scene entry | none |
| `layer add --layer <file>` (opt-in, §19.8.1) | copy an existing layer file and its class siblings, add the scene entry with those classes | none |
| `layer add --image` | write `layers/<layer>.lua` from `new_image.lua`, add the scene entry | resolve from `assets/images/`, else generate a dummy (`--dummy-size`, `--dummy-color`, `--type`) |
| `layer set` (§20) | properties only — `<layer>_properties.lua`, or the class file | never touched |
| `layer rename` (§21) | rename the layer file(s), the `_properties`/class siblings and the scene key | rename `<old>.png|jpg` and its `@2x`/`@4x` to `<new>…`, and rewrite `imagePath` |
| `layer remove` (§20) | delete the generated layer, `_properties`, every class file, and the scene entry | **kept** by default — an asset may be shared, or expensive to regenerate; `--images` deletes it |

`layer set` never changes the kind. Turning a shape into an image (or the reverse) means
replacing the *generated* layer file, which §20.1 marks as the exporter's — so it is
`layer remove` + `layer add --image`, or a future `--kind`, not `set`.

**Assets that are not pixels** — an audio file, a video, a particle emitter, a spritesheet —
are outside this section: a class names one in its `M.properties`, and the book records who
uses it in `assets/model.lua`. That library, and the `--asset` flag that binds one to a class,
are §23 (`kwik asset`).

### 19.10 Command actions (`--command`)

Status: **implemented** — `kwik command list|add|set|remove|diff` (`lua/commands/command.lua`,
`lua/lib/action.lua`, and the command list in `lua/lib/scene.lua`), with `test/specs/interaction/`
reproducing the reference `interaction` book and a Go unit test for the library.

The editor's **action** system lives in `lua_modules/kwiksher/kwik/editor/action/`. What the UI
calls an action, the runtime calls an **ActionCommand**: a *named, ordered list* of actions,
each `{ command = "<class>.<verb>", params = { … } }`, drawn from the catalog in
`resources/template/commands/model.lua` (`M.commands`; `M.menu` is the UI menu that reaches
it). This is the catalog the editor's action-command builder itself reads
(`editor/action/controller/selectActionCommand.lua`), and the CLI adopts it as its source of
truth (§24). `editor/action/_model.lua` is a **different** table — the editor's *action-table*
UI — and must not be used for validation (§24 records the drift):

```json
{"name":"eventPlay","actions":[{"command":"animation.play","params":{"target":"rect_0_linear4center"}}]}
```

The vocabulary is `commandClass.verb` — `animation.play`, `audio.play`, `layer.showHide`,
`page.gotoPage`, `timer.create`, … Each verb's parameters are the fields `commands/model.lua`
lists for it (`animation.play` takes `_target`; `audio.play` takes `channel`, `delay`, `loops`,
…). A `_target` becomes `params.target`.

**What the editor writes.** On save (`editor/action/controller/save.lua`) the renderer
`controller/index.lua:render` writes

```
App/<book>/commands/<page>/<name>.lua          from resources/template/commands/pageX/actionX.lua
App/<book>/models/<page>/commands/<name>.json  the same model, for the editor
```

and inserts `<name>` into the page's scene `commands` list (`util.renderIndex`/
`util.saveIndex`). The rendered module is an `ActionCommand` whose `:execute(params)` inlines
one `AC.<Class>:<verb>(…)` call per action, and whose

```lua
ActionCommand.model = [[ {"name":"<name>","actions":[…]} ]]
```

is the declarative half. The reference's `App/animation/commands/linear/eventPlay.lua` is a
hand-edited example of the same shape.

**What the runtime does with it.** `controller/ApplicationContext.lua` reads
`scene:getCommands()` (the scene's `commands = { … }`) and maps each name to a module:

```lua
self:mapCommand(model.page.."."..eventName, appDir.."commands."..model.page.."."..eventName)
```

`controller/mediator.lua` adds the scene event listener, so dispatching `<name>` runs
`ActionCommand:execute(params)`, which calls the shared helpers in
`commands/kwik/actionCommand.lua` (`AC.Animation:play`, `AC.Audio:play`, …). The name in the
scene, the module path and the module's own `name` must agree.

**What the CLI does.**

- At creation time, `--command <name>[,<name>…]` — repeatable, on both `book new` and
  `page add` — records the **names only** in the scene's `commands = { … }`
  (`lua/lib/scaffold.lua:read_options` → `render_scene`; `M.collect_pages` drops duplicates and
  preserves order). The page skeleton creates `commands/<page>/` and `models/<page>/`.
- Afterwards the `kwik command` noun manages them (`lua/commands/command.lua`):

  ```
  kwik command [list] [<book>]          list a page's commands
  kwik command add <name> [flags]        add a command to pages
  kwik command set <name> [flags]        edit a command's action list
  kwik command remove <name> [flags]     remove it again
  ```

  `add` writes the module and the model and names the command in the scene, all-or-nothing
  across the selected pages, and refuses (exit 3) unless `--force` when the command is already
  there (the list is a set: the reference `shake` page names `shakeAction` twice, the CLI adds
  it once). Exactly one source is needed:

  - **`--from <file.lua>`** — the **opt-in import** (§19.8.1's shape, for commands): copy the
    module verbatim and lift its `ActionCommand.model` into the model file. Nothing is
    validated; the file brings its own code.
  - **`--actions <json>`** / **`--actions-file <path>`** — render the module from the plugin's
    `resources/template/commands/pageX/actionX.lua`, with every action validated as
    `<class>.<verb>` against `resources/template/commands/model.lua` (`M.commands`); an unknown
    class or verb is exit 3 listing what the plugin provides. The action JSON is either the bare
    list or the editor's `{ name, actions }` object.
  - **`--empty`** — a command with no actions, for a hand-written `:execute`.

  `remove` deletes the module, the model JSON and the scene entry (all-or-nothing). `set`
  **edits** a command: it re-renders `commands/<page>/<name>.lua` from the new action list and
  rewrites the paired model JSON, leaving the scene entry (already present) untouched — the
  editor's own edit path. `set` takes the same `--actions` / `--actions-file` / `--from` / `--empty`
  sources as `add`, and refuses (exit 3) when the name is not in the scene or has no module.
  `list`
  reports, per command, whether the module and the model exist. All four take `--book`,
  `--pages`, `--dry-run` and `--json` like the other nouns.

**`kwik command diff <name> --against <project>`** prints a unified line diff for the command's
module (`commands/<page>/<name>.lua`) and its model (`models/<page>/commands/<name>.json`)
between two projects, mirroring `layer diff` (§19.9): the statuses are
`identical`/`different`/`only here`/`only against`/`missing`, the exit code is 0 either way, and a
summary line says how many files differ. It reads both projects' files directly (so a command only
one side has is still reported), takes `--pages` (default: every page in the book) and `--json`, and
needs `--against` (exit 1 without it).

`lua/lib/action.lua` is the CLI's half of the contract: it reads the plugin's verb catalog,
validates an action list, renders `actionX.lua`, and lifts `ActionCommand.model` out of an
imported module. The catalog it reads is `resources/template/commands/model.lua` — a Lua table
literal that uses `goto` as a key, which gopher-lua reserves, so it is renamed around the load.
(`lib/action.lua` now reads this file; §24.2 records why `editor/action/_model.lua` was the
wrong one.)
`layer add`'s relationship to `lib/classes.lua` is the same one `command add` has to it.

The boundary is the one §19.8.1 draws for layers: the CLI owns the *names* (cheap, textual,
part of the scene) and can now generate or import the *code*, but it never invents an action
list or a verb the plugin does not provide. A page with a command name but no module is still
accepted by `--command` and fails at run time, when Solar2D `require`s
`commands/<page>/<name>.lua` as the page is shown.

## 20. Modifying and removing (`kwik layer set`, `kwik … remove`)

Status: **implemented.** `kwik layer set`, `kwik layer remove`, `kwik page remove` and
`kwik book remove` are done (`lua/commands/{layer,page,book}.lua`,
`test/internal/layer/{set,remove}_spec.lua`, `test/internal/remove/`); the `.bak` policy is
observed — the CLI writes no `.bak` files. Extends §19: §19 creates books,
pages and class layers (and §19.9 defines layer kinds and where their assets come from);
this section changes them afterwards and removes them.

Two implementation notes, both deliberate:

- **`layer remove` keeps the image** unless `--images` is given, per §19.9; `page remove`
  is still specced to take the page's `assets/images/<page>/` with it.
- **`layer set` never changes the kind.** Turning a shape into an image is `remove` + `add
  --image`, not `set`, because it replaces the exporter's generated layer (§20.1).

### 20.1 What "properties" are, and which files are safe to write

There are two property spaces, and they live in different kinds of file. Which file the CLI
writes decides whether the change survives the next export, so this comes first:

| Kind | Example | First line | Written by | Safe for the CLI? |
|---|---|---|---|---|
| Generated layer | `components/<page>/layers/bg.lua` | `-- $weight=4` | the exporter, from the PSD | **no** — every export rewrites it. Its kind is in the file: `kind`/`type` for an image, `shapedWith` for a shape (§19.9) |
| Layer property override | `components/<page>/layers/bg_properties.lua` | `local parent,root, M = newModule(...)` | hand-authored; read by the plugin and by the editor | **yes** — the exporter never mentions `_properties` (verified: zero occurrences in `kwik5-exporter`) |
| Class file | `components/<page>/layers/bg_button.lua` | `local parent,root, M = newModule(...)` | hand-authored or copied; `M.class = "button"` | **yes** — a class is behaviour, not exported geometry |
| Page scene | `<page>.lua` | `local sceneName = ...` | the exporter / editor; the editor's save path passes layer and class (`util.saveIndex(book, page, props.layer, props.class, model)`) | **unknown — assume no** |
| Book scene list | `index.lua` | `local scenes = {` | `create_book`, the editor | merge only (§19.5) |
| Asset model | `<book>/assets/model.lua` | `local M = {` | the editor's `renderAssets`, and now §23 | **merge only** — the editor rewrites it from its own model, so `kwik asset sync` repairs it (§23) |

**Layer properties are therefore written to `<layer>_properties.lua`, never to the generated
layer.** That file is the project's own durable override: the plugin loads the generated layer as
`M.layerMod` (`kwik/controller/Application.lua:80-84`, which strips the `_properties` suffix) and
then `M:init` copies the override across:

```lua
for k, v in pairs(self.properties) do
  if v ~= nil and v ~= "" then
    layerMod[k] = v
  end
end
```

So a CLI edit survives the next export, and the Kwik editor already reads the same file
(`editor/controller/selector/selectLayer.lua:89`). A real example, from
`kwik5-sample-books/App/snowMan/components/page2/layers/Layer_1_properties.lua`, overrides
`blendMode, height, width, kind, name, type, x, y, alpha, align, randXStart/End, randYStart/End,
xScale, yScale, rotation, layerAsBg, isSharedAsset, infinity` (plus text properties).

**That merge rule is also a trap the CLI must expose:** an override that is `nil` **or `""` is
ignored**, so an empty string cannot be set — it means "no override". So `--unset <key>` writes
`nil`, and `set key=""` is refused (exit 1) with that explanation.

**Class properties live in `<layer>_<class>.lua`**, whose `M.properties` holds the behaviour's
parameters. From a real sample (`snowMan/page2/layers/hat_linear.lua`) those are `type, target,
autoPlay, delay, duration, loop, reverse, resetAtEnd, easing, …` under `M.class = "linear"`, plus
`M.layerOptions = { referencePoint, deltaX, deltaY }`.

Valid class names are the plugin's layer implementations:

```
animation base button canvas counter drag dynamictext filter image image_comic
image_infinity map mask multiplier parallax particles physicsBody physicsCollision
physicsForce pinch scroll shake shape spin spritesheet swipe sync text textinput
vector video video_png web
```

### 20.2 Modify

```
kwik layer set <layer> [<book>] --pages <pages> key=value [key=value…]
                                  [--props-file <path>] [--class <name>] [--unset <key>…]
                                  [--project <path>] [--dry-run] [--json]
```

- **without `--class`** — updates layer properties, i.e. writes `<layer>_properties.lua`,
  creating it if the page only has the generated layer.
- **with `--class`** — updates that class file's `M.properties`; `layerOptions.<key>` addresses
  `M.layerOptions`.

Editing rules:

- **Textual and minimal.** The target table is located, then a
  `key = value` line inside it is replaced in place if present, or inserted; comments, ordering
  and formatting are preserved so the diff is reviewable — the same philosophy as the scripts'
  `sed`, done properly. Both class-file shapes are found: the animation templates'
  `M.properties = {` and the filter template's nested `local M = { properties = { … } }`.
  A key that follows comment lines (the plugin's defaults have comment blocks before
  `easing`, `deltaX`, …) is still found and replaced in place, not appended.
- **`--props-file <path>` (alias `--props`) takes the key/value list from a file**, for a
  long or reused set. A JSON object (nested keys flattened to the dotted form, so
  `{ "layerOptions": { "deltaX": 40 } }` becomes `layerOptions.deltaX=40`), or `key=value`
  lines with `#` comments and blanks ignored. It is read before the positionals, so an
  explicit `key=value` (or `--unset`) wins over the same key from the file, and a key named
  twice in the file keeps the last value.
- **Nested keys use dots**: `layerOptions.deltaX=40`, `infinity.enabled=true`.
- **Values are typed** — `123` / `1.5` → number, `true` / `false` → boolean, `nil` → nil,
  everything else → string; `key="quoted"` forces a string. `--json` reports the parsed type of
  every value, so a caller can see that `alpha=1` became a number and `name=bg` a string.
- **Refuses rather than guesses**: if the table cannot be located, exit 3 with the file and the
  table it looked for.
- Per key, the output says `updated`, `added`, `unchanged` or `removed`; `--dry-run` prints all
  of it and writes nothing.
- Book and `--pages` resolution exactly as §19.3, including `--class` requiring `--layer`
  implicitly (here the layer is the command argument).

### 20.3 Remove

```
kwik page remove <page>…                       remove pages
kwik layer remove <layer> [<book>] --pages <pages> [--class <name>] [--images]   remove a layer, or one class
kwik book remove <book>                        remove a whole book
```

Aliases: `delete` → `remove`.

Rules:

- **Report exactly what will be deleted**, per file and per scene entry, and stop there with
  `--dry-run`.
- **All-or-nothing across the scene and index.** If `<page>.lua` or `index.lua` cannot be
  updated, nothing is deleted: a removed page still named in `index.lua` is worse than a refusal.
- `page remove` deletes `<page>.lua`, `components/<page>/`, `commands/<page>/`,
  `models/<page>/`, `assets/images/<page>/`, and the page's name from `index.lua`.
- `layer remove` deletes `<layer>.lua`, `<layer>_properties.lua` and every `<layer>_<class>.lua`,
  then removes the layer's entry from each page's scene. With `--class <name>` it narrows to that
  one class file plus its name in the `class={ … }` list — and removes the `class={ … }` clause
  entirely when the list becomes empty, so the entry returns to `{ }`. The **asset is kept**;
  `--images` also deletes `assets/images/<page>/<layer>.{png,jpg}` and its `@2x`/`@4x` variants
  (§19.9), because an image may be shared or expensive to regenerate.
- `book remove` is **conservative, mirroring the editor's own `delete_book`, which deletes
  nothing**: it re-points `Solar2D/main.lua` away from the book and prints the directory. Without
  `--force`, nothing is deleted; `--force` deletes `App/<book>`, refusing when it is the only book.
  See §21.5.
- **No `.bak` files.** The editor's `delete_pages` writes `index.lua.bak` and `rename_page`'s sed
  leaves `main.lua.bak`; the CLI relies on git for undo and leaves no artefacts (§21.5).
- Exit 3 when a target does not exist, naming what does exist instead.

### 20.4 The risk this section cannot wish away

Everything the CLI writes here is something the exporter or the Kwik editor also writes. The
editor's save path renders component files and calls `util.saveIndex(book, page, props.layer,
props.class, model)`; the exporter owns the generated layer geometry. The **verified exception is
`_properties.lua`**, which is exactly why `set` writes it.

So **a CLI edit to a scene's `class={ … }` list, or to `index.lua`, may be overwritten by the
next export or editor save.** Q19 is now settled — yes, the exporter does rewrite them (§20.5) —
so the durable half of this section is `kwik layer set` and `_properties.lua`; the class
attach/detach and the `remove` commands are **export-relative**, and say so in their output
rather than pretending otherwise.

### 20.5 Open questions

**Q19 — answered (2026-09-30): the exporter regenerates the scene and the index, so `remove`
is export-relative.** `kwik5-exporter` rewrites them on every export:

- `src/commands/publishScenesIndex.ts:18` writes `App/<book>/index.lua` from the PSD selection
  list (`selections.map(v => v.name.replace(".psd",""))`), `overwrite:true`, no merge.
- `src/photoshop/exportLayer.ts:611,682` writes `<page>.lua` from the
  `components/pageX/index.lua` template, `overwrite:true`, but merges back `commands`,
  `components.{audios,groups,timers,variables,joints}` and `onInit` read from the existing
  file.
- `exportLayer.ts:132` regenerates `components/<page>/layers/<name>.lua`;
  `publishScenesIndex.ts:45` writes `main.lua` only when missing; `publishCodeHandler.ts:46`
  writes `assets/model.lua` only when missing.

**Consequence.** Scene, `index.lua` and layer edits and removals are **export-relative**: the next
export reconstitutes pages and layers from the PSDs (the merged
`commands`/`components`/`onInit` blocks survive). §20.4's rule applies — the `remove` commands must
**say this in their output** rather than implying the change is permanent. `commands/<page>/`,
`models/<page>/` and `assets/images/<page>/` are not export-owned and stay removed.

**Q20.** Confirm that `set` writes `<layer>_properties.lua`, including creating it from scratch
when a page only has the generated layer. Creating it needs per-layer-type boilerplate
(`newModule`, `layerMod`, the `M:init` merge), which the CLI would carry as templates — the same
kind of asset §19 already needs for its scene and class files.

**Q21.** Value typing: infer number/boolean/nil/string, with `"…"` to force a string — confirm.

**Q22.** `--unset` writing `nil`, and `key=""` being refused because the plugin ignores empty
overrides — confirm.

**Q23.** Removal safety: all-or-nothing when the scene or `index.lua` cannot be updated, and no
extra `--force` for `remove` — confirm.

**Q24.** Should `set` also accept `--from <file.lua>` to copy a whole property table from another
layer or class file? Useful for propagating one tuned layer across pages; not v1 unless asked.

## 21. Renaming (`kwik book|page|layer rename`)

Status: **implemented.** `book rename`, `page rename` and `layer rename` are done
(`lua/commands/{book,page,layer}.lua`, `lua/lib/rename.lua`,
`test/internal/rename/`). Third of the family: §19 creates, §20 modifies and
removes, this renames.

### 21.1 What the editor does today (verified)

The Kwik editor drives file operations through shell templates in
`lua_modules/kwiksher/kwik/editor/scripts/*.command.tmplt` (with `.bat.tmplt` twins), filled in
at runtime. There are rename templates for eight kinds — `book`, `page`, `layer`, `audio`,
`group`, `joint`, `timer`, `variable` — plus `create_book`, `create_book_bg`, `create_page`,
`copy_page`, `delete_pages`, `delete_book`, and a `backup_lua` / `undo_lua` pair.

The division of labour is the important part: **the editor's Lua does the rendering and the
shell template only moves files.** `kwik/editor/scripts/commands.lua` is bytecode, but its strings
show it building an index model (`createIndexModel`), rendering Lua (`renderIndex`, `saveLua`) into
the temporary directory, and passing those files in as `{{newIndex}}` / `{{newMain}}` /
`{{newPageIndex}}`. So:

One correction to the rule below, found while implementing it: the frontier pattern
`%f[%w]<name>%f[%W]` **cannot be used as a Lua pattern in the CLI's VM**. gopher-lua's
pattern engine has no `%f[…]` frontier pattern at all, so the pattern silently matches nothing
there; `lua/lib/rename.lua` therefore spells the rule out by hand (scan for the literal name,
require the byte before and the byte after not to be a `%w` character, and the name's own first
and last bytes to be one). It agrees with the editor's rule byte for byte, including the
consequence that `_` is *not* a word character — which is why `<name>_<class>` is a hit for
`<name>`, the way a class reference is found.

| Template | Placeholders | What it moves | What it re-points |
|---|---|---|---|
| `rename_book` | `dst, book, newName, newMain` | `App/<book>` → `App/<newName>` | copies a freshly rendered `main.lua` into `Solar2D/` |
| `rename_page` | `dst, book, page, newName, newIndex` | `assets/images/<page>`, `commands/<page>`, `components/<page>`, `<page>.lua` | copies a rendered `index.lua`; rewrites `main.lua` |
| `rename_layer` | `+ layer, newIndex, {{#class}}` | `layers/<layer>.lua`, `layers/<layer>_<class>.lua` for each class, `assets/images/<page>/<layer>{,@2x,@4x}.{png,jpg}` | copies a rendered index/scene; rewrites the renamed files |

Two different replacement strategies are in play, and the difference matters:

- the shell templates use a **blind** `sed 's/{{layer}}/{{newName}}/g'` (PowerShell `-replace` on
  Windows);
- the editor's own Lua for `main.lua` uses a **word-boundary** replacement — the bytecode contains
  the frontier pattern `%f[%w]` … `%f[%W]` around the name. That is the better rule.

### 21.2 Gaps and bugs the port must fix

1. **`rename_page` never touches `models/<page>`**, although the page skeleton creates it
   (`create_page` and `create_book_bg` both `mkdir models/$page`). After a page rename, a stray
   `models/<old>` remains and `models/<new>` is missing. **Fixed** — `page rename` moves all five
   paths a page owns, `models/<page>` included, which is the same list `page remove` deletes.
2. **`rename_page` only rewrites `main.lua`.** Anything carrying the page name *inside* project
   Lua is left stale — and that is not hypothetical: a shared-asset override holds
   `M.properties.name = "<page>/<layer>"` (`Layer_1_properties.lua` in the sample books), from
   which the plugin derives `imagePath` as `<psdPage>/<name>.png`. Rename the page and the image
   path points at a directory that no longer exists. **Fixed** — the page name is rewritten
   wherever it is word-bounded and followed by `/` (the `<page>/<layer>` shape), in the whole
   book, and every hit is reported. A bare `<page>` somewhere else is reported too and needs
   `--force`.
3. **`rename_layer` never touches `<layer>_properties.lua`.** There is no
   `rename_properties` template at all. That file is exactly the durable override §20.1 is built
   on, so a layer rename silently orphans the user's tuned properties — the worst of these gaps,
   because nothing visibly breaks until the override stops applying. **Fixed** —
   `<layer>_properties.lua` moves with the layer.
4. **`rename_layer`'s blind `sed` rewrites substrings.** Renaming `hat` in a file that also
   contains `hat2`, or a string value containing "hat", corrupts it. The word-boundary rule the
   editor already uses for `main.lua` must apply everywhere. **Fixed** — one rule everywhere
   (`lib.rename`, above), and an unexpected hit is reported instead of rewritten.
5. **No validation of the new name** — empty, already exists, contains `/`, `.` or a space, or
   collides with another page/layer. All are silently attempted. **Fixed** — every one of them
   is exit 3 with the rule that was broken, and an existing destination is refused with *and*
   without `--force` (§21.6 Q28).
6. **`.bak` files and the `undo_lua` machinery**: `delete_pages` copies `index.lua` to
   `index.lua.bak` and `rename_page`'s sed leaves `main.lua.bak`. The CLI should not litter the
   project; git is the undo, and the manifest already records state. **Fixed** — nothing here
   writes a `.bak`, and the specs assert that the project has none afterwards.
7. **The frontier rule is not expressible in the CLI's pattern engine.** gopher-lua implements
   Lua 5.1 patterns without the `%f[set]` frontier class, so `%f[%w]<name>%f[%W]` — the rule
   §21.1 reads out of the editor's bytecode — matches nothing at all. It has to be hand-written
   (`lib.rename.hits`), and any future reference-rewriting work (the other component kinds, §4.1
   nested layers in the ROADMAP) must go through that one function for the same reason.

### 21.3 Command surface

```
kwik book  rename <book>  <newName> [--project <path>] [--force] [--dry-run] [--json]

kwik page  rename <page>  <newName> [<book>] [--book <book>]
                                    [--project <path>] [--force] [--dry-run] [--json]

kwik layer rename <layer> <newName> [<book>] --pages <pages>
                                    [--project <path>] [--force] [--dry-run] [--json]
```

Same nouns and verbs as §19/§20 — `new`, `add`, `set`, `rename`, `remove` — with the same book and
`--pages` resolution, the same `--dry-run` / `--json` reporting, and the same exit codes (3 on
conflict, 9 not a project, 1 usage).

Renaming a **class** is the one case that does not fit `layer rename --class`: "rename layer `hat`
to `cap`" and "rename class `linear`" are different operations on the same file prefix, and
`kwik layer rename hat cap --class linear` reads ambiguously. Two candidate shapes, for Q25:
`kwik class rename <class> <newClass> --layer <layer> --pages …`, or
`kwik layer rename <layer> --class <old> --to <newClass>`.

### 21.4 What each rename must update

The value of this command over a `mv` is that it knows every reference. Per rename
(`lua/commands/{book,page,layer}.lua`, all planned and validated in full before anything is
written):

**`book rename`** — `App/<book>` → `App/<newName>`; `env.book` in `Solar2D/main.lua` when it names
that book. It is the *only* reference to repoint: a book is loaded as
`require("App." .. env.book .. "…")`, so nothing else carries the name, and the CLI's manifest
records no book. Refuse if `App/<newName>` exists — `--force` does not change that.

**`page rename`** — `assets/images/<page>`, `commands/<page>`, `components/<page>`,
**`models/<page>`** (*fixing 21.2.1*), `<page>.lua`; the scene name in `index.lua`, edited in
place so the list, its order and its quote style survive; `env.page` in `main.lua` when it
selects that page; and the references inside the book's `components/**/*.lua` — a file inside the
renamed page's own directory is rewritten at its new path, so a moved file's `M.imagePath =
"<page>/<layer>.png"` follows it. A hit **followed by `/`** is the `<page>/<layer>` shape the
plugin derives `imagePath` from, and is rewritten wherever it lives (the other page's
`_properties.lua` included — *fixing 21.2.2*); a bare `<page>` is listed and needs `--force`.
`commands/<page>/`, `models/<page>/` and `<page>.lua` are not scanned: they are the page's own,
are keyed by page name rather than naming it inside, and a page's scene does not name itself (the
exporter's `name` field is commented out in its template).

**`layer rename`** — `layers/<layer>.lua`, **`layers/<layer>_properties.lua`** (*fixing 21.2.3*),
`layers/<layer>_<class>.lua` for every class sibling on disk; the layer key in each selected page's
scene (`{ <layer> = { … } }`) and its assets
`assets/images/<page>/<layer>{,@2x,@4x}.{png,jpg,jpeg}` plus `<layer>_Path_open.json` (§21.5); and
the references in the book's `components/**/*.lua` and in the selected pages' `commands/**`, each
hit reported rather than blind-replaced (*fixing 21.2.4*). Inside the layer's own files the bare
name is its own: `M.properties.name`, `M.properties.target`, `M.imagePath` and the `path` class's
`path.filename` all follow (*fixing 21.2.4*).

Ambiguity is reported, never guessed: a word-boundary hit in a file the command did not expect is
listed for the user to accept or ignore, and `--force` is what accepts it (Q28). The list is
printed before the refusal, so `--force` is a copy-paste away. Q26 answers which kinds have such
hits; the four outcomes a hit can have are spelled out in `lib.rename.scan`:

| Hit | Outcome |
| --- | --- |
| the name inside the file that owns it, or `<P>/<name>` where P is a page being renamed | rewritten, reported |
| a bare name elsewhere in a page being renamed (`groups/`, `joints/`, `commands/`) | reported; `--force` rewrites it |
| `<Q>/<name>` where Q is *another* page — that page's own asset of the same name | reported and **left alone** |
| a longer name that merely contains it (`gp_hat_snowmn`, `hat_pivot`) in a group or a joint | reported and **left alone** — that is the component's own name |
| another page's bare layer name | not a reference; not printed |

### 21.5 Corrections this investigation forces on §19 and §20

- **§19 — book skeleton vs page skeleton.** The editor's `create_book` creates a *book-level*
  skeleton that `Scripts/create_book.command` does not:
  `assets/{audios/{long,short,sync/{en,jp}},fonts,images,particles,sprites,thumbnails,videos,www}`,
  `commands/`, `components/`, `models/`. `Scripts/create_book.command` only creates
  `assets/images/<page>` and `assets/model.lua`. `kwik book new` should create the editor's
  book-level skeleton — otherwise a project made by the CLI differs from one made by the editor.
- **§19 Q11 — the default layer, revisited.** The editor's `create_page` copies
  `$plugin/template/components/pageX/layer/bg.lua`, *not* `Scripts/background.lua`. So the two
  create paths disagree, and the editor's choice is now viable since the template ships inside the
  plugin (the re-upload, §19.2.1). `kwik page add` should probably follow the **editor**
  (`bg.lua`), with `Scripts/background.lua` available explicitly.
- **§20.3 — `book remove` should be as conservative as the editor's `delete_book`,** which does
  **not** delete anything: it copies a re-rendered `main.lua` into place and opens the folder in
  Finder. So: with no `--force`, detach the book from `main.lua` and print the directory instead
  of deleting it; `--force` deletes.
- **§20.3 — no `.bak` files.** `delete_pages` writes `index.lua.bak`. The CLI relies on git for
  undo and should leave no artefacts, which also means it should not try to port `undo_lua`.
- **§20.4/Q19 applies to rename too.** The exporter regenerates `<page>.lua`, `components/<page>/`
  and `index.lua` from the PSDs, so a rename's edits to the scene or the index are
  **export-relative** just like `remove`'s are. `rename` says so in its output rather than
  implying the change is permanent — and the same rule decides *what* a rename scans and what it
  does with a hit: the references the exporter owns are still worth updating, but the project that
  has not been re-exported yet is the case a rename is really for.
- **§21.4 — `<layer>_Path_open.json` is an asset a `layer rename` must move too.**
  `layer add --class path` writes `assets/images/<page>/<layer>_Path_open.json` and fills the class
  template's `path.filename` with it (`lib/classes.lua` `opts.path_filename`,
  `template/…/animation/layer_path.lua:120`), so the file name carries the layer name exactly as
  the image does. It joins `<layer>{,@2x,@4x}.{png,jpg,jpeg}` in the move list.

### 21.6 Open questions

**Q25.** Class rename: its own noun (`kwik class rename …`) or a modifier on the layer
(`kwik layer rename <layer> --class <old> --to <new>`)? — **still open, and out of scope for
§21.** `layer rename` renames `<layer>_<class>.lua` because the *layer* half of the name changed;
renaming the class half is a different operation on the same file prefix, and `kwik class rename`
would need its own verb, its own scene `class={ … }` edit and its own reference scan (a class name
appears only inside its own file, so the scan is small — but the file-name coupling is what makes
the API question worth settling first). No `--class`/`--to` modifier was added.

**Q26. Which other component kinds reference a layer by name?** Answered at file level
(2026-10-01), and the answer is **groups and joints, not timers or variables**:

- **`groups/` — yes.** `groups/<group>.lua` carries `members = { "<layer>", … }`:
  `~/GitHub/kwik5-sample-books/Solar2D/App/snowMan/components/page2/groups/gp_hat_snowmn.lua:5`
  is `"hat"`; `…/App/page/components/group/groups/group0.lua:4-6` is `"ellipse_0", "rect_0"`
  (the plugin documents the same shape in `kwik/components/kwik/page_group.lua`:
  `"members":["copyright", "star"]`). A group's *class* file can also target a layer —
  `groups/gp_hat_snowmn_linear.lua:30` has `target = "gp_hat_snowmn"`.
- **`joints/` — yes.** `physics/components/weld/joints/rect_0_rect_1_weld.lua` names both bodies
  (`bodyA = "rect_0"`, `bodyB = "rect_1"`) and reaches them through the scene
  (`local rect_0 = UI.sceneGroup["rect_0"]`); `…/touch/joints/rect_0_touch.lua` uses `body`
  instead. Its own **file name** is built from the layer names too
  (`rect_0_rect_1_pivot.lua`), as is its `self.name`, and the plugin's defaults agree
  (`kwik/components/kwik/page_physicsJoint.lua`: `bodyA`/`bodyB`).
- **`timers/` — no.** `template/components/pageX/timer/timer.lua` and every real file
  (`App/page/components/timer/timers/printAct.lua`, `App/physics/components/*/timers/…`) carry
  `name`, `properties.{delay,iterations}` and `actions` only, and the runtime reads only those
  (`kwik/components/kwik/page_timer.lua`). There is no field a layer name could sit in.
- **`variables/` — no.** `template/components/pageX/variable/variable.lua` and
  `App/page/components/variable/variables/myvar1.lua` carry `name`,
  `properties.{isAfter,isLocal,isSave,value,valueType}` only.
- **`commands/` — yes, indirectly.** A command action can name a layer's *animation key*:
  `snowMan/commands/page1/action_sman.lua:21` is `UI.animations["snowman_tremble"]`, and its
  embedded model (`:28`) is `"target":"snowman_tremble"` — the key is
  `target .. "_" .. class` (`…/groups/gp_hat_snowmn_linear.lua`), i.e. `<layer>_<class>`.

What `layer rename` therefore does, and why: it reads every page's `components/**` (a shared-asset
`<page>/<layer>` can live in *another* page's override) plus the renamed pages' `commands/**`, and
classifies each hit by the table in §21.4. Group members, joint bodies and command animation keys
are rewritten with `--force`; a group's or joint's own name (`gp_hat_snowmn`, `hat_pivot`) is
reported and left alone, because renaming a group or a joint is not what was asked for and their
file names would go stale; `timers/` and `variables/` produce no hits, which is the evidence above.

A **qualified hit** deserves its own note, because the sample books contain the trap: page2's
`Layer_1_properties.lua` is overridden by `name = "page1/Layer_1"`, i.e. it points at *page1's*
asset, not at page2's layer of the same name. Renaming page1's layer rewrites that reference
(the asset it names is the one that moves); renaming page2's layer reports it and leaves it alone,
which is what `snowMan` really needs. The first run of this command against a copy of the sample
books is what surfaced it.

The specs cover a group member, a joint body, a command key, the cross-page asset in both
directions and another page's same-named layer (`test/internal/rename/layer_rename_spec.lua`).

**Q27.** Should the CLI port renames for the other component kinds (`group`, `joint`, `timer`,
`variable`, `audio`) in v1, or only book/page/layer? — **only book/page/layer** (v1, settled). The
templates exist for all eight, but the other five are the editor's own concepts: a group's or a
joint's rename renames *its* file and *its* scene entry (§21.4's `groups`/`joints` entries), which
is a `group rename`/`joint rename` of its own, not a side effect of a layer rename. §21.4 says
which of their references a layer rename follows.

**Q28.** `--force` on a rename: does it mean "accept ambiguous replacements" (as §21.4 assumes),
"overwrite an existing destination", or both? — **resolved: accept ambiguous replacements only.**
An existing destination is *always* refused, exit 3, with or without `--force`: `App/<newName>`,
`<newName>.lua`, `<newName>/…`, `layers/<newName>.lua` or `layers/<newName>_properties.lua` that
already exist are never merged into, because a rename that overwrites is a delete nobody asked
for. `--force` therefore has exactly one meaning across the three verbs, and it is the one
`lib.rename.add_edit` implements: a word-boundary hit the command did not expect is rewritten
instead of reported.

**Q29.** Should `kwik book new` create the editor's book-level skeleton (§21.5) even though
`Scripts/create_book.command` — which §19 ports — does not? It changes what a CLI-made project
contains. — **resolved: yes**; implemented in §19.8.

## 22. Interaction dispatch (`kwik interact`) and the HTTP verb (`kwik request`)

The Kwik Simulator's server exposes an interaction endpoint that receives one event for a named
scene layer and synthesizes the matching pointer/touch event onto it, so the layer's button, drag,
swipe, … fires exactly as it would from real input. It is specified in the sample-books repo next
to the server (`Solar2D/lua_modules/kwiksher/kwik/server/SPEC_interaction_endpoint.md`); this
section is the CLI side. `kwik interact` lists the layer objects a project has and dispatches
events at them; `kwik request` is the generic HTTP verb underneath.

This is the first CLI work that talks to a **running Simulator over HTTP** rather than to files,
so it introduces one new host primitive (§4.1) and one new command group.

### 22.1 Command surface

```
kwik interact [list] [--book <b>] [--page <p>] [--json]
kwik interact send <layer> [flags]
kwik interact sequence (--file <events.json> | --events '<json>') [flags]
kwik request <method> <url> [flags]
```

`send` flags: `--book`, `--page`, `--class`, `--table`, `--channel`, `--num-taps`, `--phase`,
`--x`, `--y`, `--delta-x`, `--delta-y`, `--direction`, `--id`, `--no-target`, `--settle-ms`,
`--url`, `--path`, `--timeout`, `--dry-run`, `--expect-events`, `--expect-no-events`, `--json`;
`sequence` adds `--file`/`--events` and otherwise shares them; `request` takes `--json-body`,
`--body`, `--file`, `--header` (repeatable), `--timeout`, `--fail`, `--json`.

A leading positional that is not a subcommand is the layer name, so
`kwik interact kwkwitch …` is `kwik interact send kwkwitch …`. Aliases: `dispatch`/`mouse` →
`interact`.

### 22.2 `list` reads the project, not the server

`interact list` is the "what may I dispatch to?" step. It reads the same scenes `kwik layer`
reads (`lib.scene`), so it names the layer objects a page declares, with their classes, without a
running Simulator and while the endpoint is under construction. It is deliberately **not** a
server query: the endpoint has no list route, and a cold Simulator's `layerTable.objs` and
`UI.sceneGroup` are empty until a page is rendered (endpoint spec §3.4).

`send` uses that list to default `--page` to the page in `--book` that declares the layer; a layer
the project does not declare is reported (`warn`) but still sent, because the endpoint is
authoritative and nested/editor names are not all in the scene.

### 22.3 The request body

The body is the endpoint's schema (endpoint spec §3.2 and §9.8), not a CLI invention:

| Field | From | Notes |
| `layer` | the positional | a slash path for a nested layer (`readMe/en`) |
| `channel` | `--channel`, default `tap` | `tap`, `touch`, `swipe`, `accelerometer`, `release`, `select`, `alt`, `control`, `rightClick`; anything else is exit 1 |
| `book` / `page` | `--book` / `--page`, else resolved from the project | the endpoint selects them before dispatching |
| `class` | `--class` | the class child of a layer, not a type declaration |
| `table` | `--table`, default `layerTable` on the server | editor-table channels only (`select`, `alt`, `control`, `rightClick`) |
| `numTaps` | `--num-taps`, default `1` on `tap` | load-bearing: a button class filters on `btaps` |
| `phase` / `id` | `--phase` / `--id` | required by the `touch` channel |
| `x` / `y`, `deltaX` / `deltaY` | `--x`/`--y`/`--delta-x`/`--delta-y` | default to the object's position server-side |
| `direction` | `--direction` | required by `swipe` |
| `target` | `--no-target` | `true` by default: `dispatchEvent` does not fill `event.target` in, and the interaction classes resolve their props through it |
| `settleMs` | `--settle-ms` | delay before the response, for timer effects |

`sequence` wraps a list as `{"events": [ … ], "stepMs": N}` for drag/swipe, and posts to
`/api/interaction/sequence`; everything else posts to `/api/interaction/dispatch`. `--url`
(default `http://127.0.0.1:9090`) is a base unless it already names a route; `--path` overrides.

### 22.4 Exit codes and the silence rule

- **1** — usage error, including an unknown `--channel` or `--table`; nothing is sent.
- **3** — the endpoint answered `success: false`, or returned a non-2xx status or a body that is
  not JSON, or `--expect-events` found an empty `sceneEvents`.
- **4** — the endpoint could not be reached (connection refused, timeout). The hint names
  `main.lua`'s `env.props.httpServer`.

A `dispatchEvent` that nothing listened to returns **without error**, so a `success: true` body
with an empty `sceneEvents` is the endpoint's silent-failure mode. The CLI does not treat it as a
failure by default (a stub may not report events), but `--expect-events` turns it into exit 3 and
`--expect-no-events` is its inverse, so a caller can assert either outcome explicitly.

A `sceneEvents` entry whose name is **empty** is not evidence, either. The endpoint reports the
relayed event's `params.name`, so a class bound to an empty action (§19.9) comes back as
`sceneEvents = [""]`: a non-empty list that nonetheless fired nothing. Both flags ignore a
nameless entry, and the human report names the condition; the raw response is still passed
through by `--json`.

### 22.5 The host primitive

`kwik.http.request(method, url, opts) -> {status, ok, headers, body} | nil, err` (§4.1) is the one
new Go binding. `opts.body` may be a Lua table (JSON-encoded, `Content-Type: application/json`) or
a string (verbatim); `opts.headers` and `opts.timeout` are optional. Unlike `kwik.http.download`
it returns the response instead of writing a file, and a non-2xx status is a **result**
(`ok = false`), not an error — the endpoint carries failures in a 200 body, and a caller may want
to read an error response. `download` is unchanged.

### 22.6 Testing without the endpoint

The endpoint is under construction, so every layer is exercised against a stub:

- **Go** — `test/go/interact_test.go` starts an `httptest` server, points `interact send --url <stub>`
  at it, and asserts method, path, `Content-Type` and JSON body, plus the failure, silence and
  unreachable exit codes; `host/http_test.go` covers the binding (table vs verbatim body, headers,
  non-2xx, unreachable).
- **`./kwik test`** — `test/internal/interact/dispatch_spec.lua` covers `list` and `--dry-run`
  with no server; `test/specs/interaction/dispatch_spec.lua` carries the reference `button` page's
  recipe and runs the `kwik interact …` examples (no assertions, so the file reads as the command
  list), and `dispatch_spec_assert.lua` is the same file with the assertions, run directly.
  `dispatch_stub.lua` is a small Python HTTP stub that records each request and answers like the
  real endpoint for the page's two buttons.

None of them needs a live Simulator. The reference names (`kwkwitch`, `readMe/en`) and the page
precondition belong to `SPEC_interaction_endpoint.md`; the CLI specs reference them by name.

### 22.7 Screenshots (`kwik screenshot`)

`kwik screenshot [path] [--out <file>] [--url <base>] [--book <b> --page <p>] [--timeout <s>]
[--json]` saves a PNG of what the Simulator is showing, so the CLI (and an agent reading the
image) can inspect the UI. The file defaults to `<project>/.kwik/logs/screenshot.png`, the same
fixed-path convention as `.kwik/logs/simulator.log`.

**The capture happens inside the Simulator**, at `GET /api/screenshot`: the server does
`display.captureScreen` and returns the bytes. The alternative — macOS `screencapture` — needs
Screen Recording permission and a window id, includes the window chrome, and is macOS-only;
the in-Simulator route needs neither, and returns exactly the stage pixels. The route lives in
the plugin (`kwik/server/index.lua`), next to the other `serve*` helpers, so it is available
whenever the HTTP server is.

`--book`/`--page` issue the same `GET /<book>/<page>` selection the other routes do before the
capture, because a cold Simulator shows the previous page; a failed selection is a warning, not
an error, so the command still returns what is on screen. The command checks the PNG signature
before writing, so a server that answers with an error body is exit 3 rather than a corrupt file;
an unreachable server is exit 4.

The reference `interaction/button` page reproduces its PSD **image** layers with
`--image` and reference-derived geometry: the recipe's `$GEOM` token expands to
`--dummy-size WxH --x=… --y=…` read from the reference layer file (an arithmetic
evaluator handles the exporter's `741 - 437` and `1450 + (1239-1450)/2`), so the
stand-in keeps the reference's own size and position. `--dummy-color #rrggbbaa`
keeps overlapping stand-ins visible. `test/specs/interaction` asserts the
built layer matches the reference geometry; `kwik layer add --image` renders the
plugin's `shape/new_image.lua` template, which calls `setProps` (the exporter
path) so the runtime scales the design size to content. The screenshot is how
that is seen rather than guessed.

### 22.8 Open questions

**Q30 — resolved.** `kwik run --http-server` sets `env.props.httpServer = true` in
`Solar2D/main.lua` before launching (SPEC §8), so the endpoint is reachable without a hand edit.
It is a flag, not a silent write: `main.lua` is user-owned.

## 23. The asset library (`kwik asset`)

Status: **implemented** (ROADMAP Phase 2, landed 2026-10-03) — `list`/`show`/`check`/`link`/
`unlink`/`sync` + `--asset` on `layer add`/`set`; fixture-verified. The one surface still
outstanding is `--copy` (the import path, §23.3 / Q34). Specified first, at the owner's request
(2026-09-30). Extends
§19 (which creates a book's `assets/` skeleton but never fills it) and §20 (which owns layer and
class files): this section gives the CLI the console equivalent of the editor's **asset editor**
(`lua_modules/kwiksher/kwik/editor/asset/`) and makes the `audio`, `video`, `particles`, `sprite`,
`web` and `sync` classes point at a real file in `<book>/assets/` **and** record that use in
`<book>/assets/model.lua`.

The gap this closes: today `kwik layer add --class video` renders a class file whose
`properties.url` is the plugin default's placeholder, and nothing tells the runtime which video
file it plays; nor does anything write `assets/model.lua`. A user has to edit the class file and
`model.lua` by hand after every `layer add`.

### 23.1 What the editor does today (verified)

The asset editor is a table, a property panel, a scan helper and two save paths:

| File | Role |
| `editor/asset/assetTable.lua`, `assetTableListener.lua` | the scrolling list of asset files, one list per class |
| `editor/asset/classProps.lua`, `editor/asset/model.lua` | the property panel and the class→tool map |
| `editor/asset/assetHelper.lua` | the filesystem scan, the App Support cache, the `model.lua` reader |
| `editor/asset/controller/save.lua` | the audio save path |
| `editor/controller/index.lua:renderAssets` | writes `<book>/assets/model.lua` |
| `editor/replacement/controller/index.lua:mergeAsset` | class property ← chosen asset |

(`editor/asset/model.lua` is the editor's class→tool map — a different file from a book's
`assets/model.lua`, which this section is about. The CLI's `lib/classes.lua` is the analogue of
the first; §23.5's reader is the analogue of the second.)

**The list is a filesystem scan, not project state.** `assetHelper.scanAssetFolders` walks
`App/<book>/assets/`, one list per top-level folder, and skips `*.lua`, `*.json`, `*@2x*`,
`*@4x*` and dotfiles. `audios/` is then split by path into short/long and sync. The result is
cached in **App Support** (`kwik_assets_<book>.json` plus the folder mtimes), never in the
project. `particles/` is the exception: there the `.lua` emitter is the asset, so `.lua`/`.json`
are kept (and, unlike the other folders, `@2x` is not filtered).

**The asset model is `Solar2D/App/<book>/assets/model.lua`.** `assetHelper.loadAssetModel`
`require`s `App.<book>.assets.model`, or creates the default
`{ audios = {}, sprites = {}, videos = {}, particles = {}, images = {}, www = {} }` when it is
missing. Entries are:

```lua
local M = {
  audios = {}, sprites = {},
  videos = {
    { name = "kwikplanet.mp4",   path = "videos",         links = {} },
    { name = "logo_393645.mp4",  path = "videos/myvideo", links = {} },
  },
}
return M
```

`path` is the folder under `assets/` — the file is `assets/<path>/<name>` — and `links` is the
page/layer map the asset table renders when an entry is selected:

```lua
links = { { page = "video", layers = { "rect_0" } } }
```

`kwik/editor/controller/index.lua:renderAssets` writes the file from
`resources/template/assets/model.lua` after the asset editor's `updateAsset` has updated the
in-memory model: find-or-create `assets[<section>]` `{ name, path, links }`, find-or-create the
`{ page, layers }` link, append the layer name once, and **remove that layer from every other
entry of the same section** — a layer points at one media file per class
(`removeDuplicatedLayer`).

**A class file names the asset.** The property differs per class, and the sample books settle each
one (values below are quoted from real class files, §23.1.1):

| class | class file | property ← asset | example value |
| `video` | `layers/<layer>_video.lua` | `properties.url` | `videos/kwikplanet.mp4` |
| `video_png` | `layers/<layer>_video_png.lua` | `properties.url` (the **folder** key, no extension), plus `prefix`/`startIndex`/`numOfImages` | `url = "videos/my_png_seq"` (Q4) |
| `particles` | `layers/<layer>_particles.lua` | `properties.filename` | `particles/air_stars.json` (or the `.lua` emitter) |
| `sprite` | `layers/<layer>_sprite.lua` | `properties.filename` (the texture) **and** `properties.sheetInfo` | `sprites/uma.png` / `sprites/uma.lua` |
| `web` | `layers/<layer>_web.lua` | `properties.url` (with `isLocal`) | `pages/app/index.html`, resolved under `assets/www/` (subpaths allowed, Q5) |
| `audio` | `audios/<type>/<name>.lua` | `properties.filename` **and** `properties.folder` | `Crickets.wav` + `short` |
| `sync` | `layers/<layer>_sync.lua` | `audioProps.filename` **and** `textProps.sentenceDir` | `sync/alphabet.mp3` / `sync/alphabet` |

`mergeAsset` itself only covers `video`, `sprite` and `particles`; the rest is what the exporter's
`<group>/defaults/<class>.lua` already writes, and is what a CLI-generated class must fill too
(`video_png`, `web` and `sync` are not in the `mergeAsset` map; the binding table in the editor
spec (`kwik5-plugin/kwik/editor/asset/SPEC.md §3`) is authoritative — Q35).

A real video replacement is a layer plus one class file:

```lua
-- App/replacement/components/video/layers/rect_0_video.lua
properties = {
  target   = "rect_0",
  url      = "videos/kwikplanet.mp4",   -- <path>/<name> under assets/
  isLocal  = "true", autoPlay = "true", loop = "true", rewind = "true",
},
```

**Audio is page-level, not layer-level.** The audio editor writes
`components/<page>/audios/<subclass>/<name>.lua` from
`template/components/pageX/audio/audio.lua`, the paired
`models/<page>/audios/<subclass>/<name>.json`, and appends `<name>` to the scene's
`components.audios[<subclass>]` list (`editor/audio/controller/save.lua`). It records the file as
`properties.filename` (bare, e.g. `Crickets.wav`) plus `properties.folder` (the subclass, e.g.
`short`). There is no layer to link, and the asset editor's `updateAsset` audio branch is dead
(`entry` is nil there), so `renderAssets` writes `audios = {}` and the section is empty in every
reference book (Q31).

#### 23.1.1 What the sample books actually contain (checked 2026-09-30)

All **13** `<book>/assets/model.lua` files under `kwik5-sample-books/Solar2D/App/`:

| book | `audios` | `sprites` | `videos` | other |
| `animation`, `asset`, `book`, `interaction`, `page`, `physics`, `shape` | `{}` | `{}` | `kwikplanet.mp4`, `path = "videos/myvideo"` | — |
| `replacement` | `{}` | `{}` | `logo_393645.mp4` (`videos/myvideo`), `kwikplanet.mp4` (`videos`) | — |
| `keyboard`, `lingualSample` | `{}` | `{}` | `{}` | **`syncs = {}`** |
| `layer`, `mybook`, `snowMan` | `{}` | `{}` | `{}` | — |

- **Nothing but `videos` is ever populated.** No book has an `audios`, `sprites`, `particles`,
  `www` or `images` entry, and the `particles`/`images`/`www` keys are not even present — even
  though `assetHelper.loadAssetModel`'s default defines them.
- **Every `links` list in HEAD is empty.**
- **`syncs = {}` is a real section key** (the 2024 `WIP assets sync` commit added it to
  `editor/asset/model.lua` and `assetHelper.splitAudios` emits it), so sync audio is its own
  model section, not `audios`.
- **A populated link existed, and history shows its shape.** Before the `fix video` /
  `fix sprite` commits, `replacement/assets/model.lua` was:

  ```lua
  videos = {
    { name = "logo_393645.mp4", path = "myvideo", links = {} },
    { name = "kwikplanet.mp4",  path = "",        links = {} },
    { name = "",                path = "videos",  links = { {page= "video", layers = {}} } },
  }
  ```

  So the editor wrote `{page = "<page>", layers = { … }}` (its own `page=` spacing), a link can
  exist with an **empty `layers` list**, and an entry can have **`name = ""`** (no file chosen).
  The later commits deleted those links, which is itself the argument for `sync` (§23.5): the
  editor does not maintain `model.lua` reliably.

#### 23.1.2 How `kwik/editor` actually writes `model.lua` (traced 2026-09-30)

`model.lua` is **not read/edited in place**: it is an in-memory table that is re-rendered whole
from a template on a save. The chain, with the files that do it:

| step | file:line | what happens |
| init | `kwik/editor/index.lua:141` | `self.assets = {}` |
| load | `kwik/controller/Application.lua:305-306` | on book load: `UI.editor.assets = require("editor.asset.index").controller:read(bookName)` |
| reload | `kwik/editor/parts/selectorsListener.lua:163` | the same read again when the asset selector is opened |
| read | `kwik/editor/asset/index.lua:87-108` + `assetHelper.lua` | scan the filesystem, reuse `model.lua` only for `links`, cache in App Support |
| edit | `kwik/editor/asset/index.lua:110-180` (`updateAsset`) | add entry + page/layer link to the in-memory table |
| write | `kwik/editor/controller/index.lua:243-267` (`renderAssets`) | `util.saveLua("resources/template/assets/model.lua", "App/<book>/assets/model.lua", UI.editor.assets)`; then the App Support cache is rewritten too |

**Only one template renders it, and it carries only `videos`.**
`resources/template/assets/model.lua` is:

```lua
local M = {
  audios = {}, sprites = {},          -- literal: never iterated
  videos = { {{#videos}} … {{/videos}} },  -- the only section rendered
}
return M
```

`git log --all` over that path shows it has been this shape **since the first commit** — no
`particles`, `syncs`, `images`, `www`, `fonts` or `thumbnails` key has ever existed in the
writer template. So `updateAsset` may append to `assets["sprites"]`/`assets["particles"]`
(and `assetHelper.splitAudios` may build `assets.syncs`) — the template **drops all of it**.
Only `videos` survives to disk. (`audios`/`sprites` are emptied too, even though the keys are
kept.) This is why every sample book's file has only `videos` populated, and why the
`syncs = {}` in `keyboard`/`lingualSample` was hand-written, not produced by the editor.

**`renderAssets` runs only for a fixed class set.** In
`kwik/editor/scripts/commands.lua` (bytecode; strings intact):

```lua
local classWithAssets = table:mySet {"audio", "video", "sprite", "particles", "www", "thumbnail", "font"}
...
if classWithAssets[class] then
  files[#files + 1] = controller:renderAssets(book, page, layer, classFolder, class, modelBase)
end
```

(`publish`, ~line 1008/1065; `publishForSelections`, ~line 1205). **`sync`, `web`, `video_png`
and every non-asset class are not in the set** — saving them does not touch `model.lua`.

**`updateAsset` reads the asset name from the wrong level.** It does
`name = model.filename` and, for video, `name = model.url` — but the class model built by
`getModelFrom` carries them under `model.properties.*` (and the saved file under
`M.properties.*`). In the one populated historical file that mismatch is visible: the editor
wrote a second, duplicate entry with `name = ""` next to the scan's real
`{ name = "kwikplanet.mp4", path = … }`. The link's `layers` list can also come out empty
(`layer` is nil for a page-level asset). So the file the editor produces is not a clean key of
`<path>/<name> → links`.

**The scan, not the file, decides what exists.** `assetHelper.scanAssetFolders` adds an entry
for **every file** it finds, taking `links` from `model.lua` when that file is in the map; a file
that no longer exists drops out (and its links with it). `path` is recomputed from the folder
with the book's `videoDir` prefix stripped — `kwik/controller/index.lua:35` sets
`videoDir = "App/<book>/assets/videos/"`, which `resolveVideoDir` reduces to `"videos"`, so a
file directly in `assets/videos/` ends up with `path = ""` and one in `assets/videos/myvideo/`
with `path = "myvideo"`. That is why the historical file had both shapes.

**A missing or unparseable `model.lua` is overwritten with a default.**
`assetHelper.loadAssetModel` does `pcall(require, "App.<book>.assets.model")`; on failure it
writes `local M = { audios={}, sprites={}, videos={}, particles={}, images={}, www={} }` over
the file and returns that. Note it is a *different* shape from the writer template, and that
`require` caches — an external edit to the file is not seen by a later `read` in the same app
session.

**Older writers, and stray files.** The template project's book-creation shell scripts also write
the small `{audios, sprites, videos}` model — `Scripts/create_book.command:86` and
`Scripts/create_book_class.command:117` (and the `.bat` twins) — and
`kwik/editor/scripts/create_book_bg.command.tmplt:68` writes it to the right place
(`$dst/App/$book/assets/model.lua`). Some write it to the wrong path, which is why books carry
stray `model.lua` files (`App/mybook/models/model.lua`, `App/lingualSample/model.lua`).

#### 23.1.3 The editor's own (disabled) asset-model tests

`kwik5-sample-books/Solar2D/Test/asset/suite_assets.lua` is the closest thing to a spec for this
behaviour — **but every case is named `xtest_*`, and lunatest only runs functions whose name
starts with `test`** (`test/lunatest.lua:565`), so none of it is executed. Only
`test_create_sprite` (a click, no assertion) runs. The disabled cases still document the author's
intent, and are worth reading for the CLI:

- **Audio entry shape (answers Q31):**
  `{ name = "click.mp3", path = "audios/short", links = { { page = "page1" } } }` — a page link
  with **no `layers`**.
- **Video entry shape:** `{ name = "videoA.mp4", path = "videos", links = { { page = "page1", layers = { "imageOne" } } } }`
  — and `renderAssets(book, page, layer, "replacement", "video", model)` is expected to update it
  when `model.url` names the video. Note the test passes `url` **at the top level**, which is the
  shape `updateAsset` reads — while the real `publish` path passes it under `model.properties`
  (§23.1.2). The test and the production caller disagree, which is why the file's links are empty.
- **`read` merges scan + file:** the header comment says *"this is from assets/model.lua if exists
  in lfs_assets, this is used. new assets is append if not exists in model.lua"*, matching
  `scanAssetFolders`.
- **Sprites were meant to carry `sheetInfo`:** `xtest_save_spritesheet_*` says *"assets/model.lua
  is updated with sheetInfo"*, which `updateAsset` does not do.
- **The reconcile direction is an acknowledged TODO:** `xtest_edit_index_manually` wants *"verify:
  assets/model.lua is updated out of the modification of index.lua"* — which is exactly `sync`
  (§23.5), and was never built.

The suite also hardcodes a dead path (`_TMP = "<PATH_TO_HOME>/Documents/GitHub/kwik-visual-code/…"`),
so it would not run even if enabled. Treat it as design notes, not tests.

### 23.2 Command surface

The noun is **asset** — the library under one book. Verbs: `list` (bare), `show`, `link`,
`unlink`, `check`, `sync`. The layer classes also get `--asset` on `layer add`/`layer set` as the
one-step shortcut (§23.6).

```
kwik asset [list] [<book>] [<folder>]           list the files under <book>/assets
        [--page <p>]                            only images/<page>/ (or the page's audio)
        [--linked] [--orphans]                  annotate with / filter by model.lua links
        [--json] [--project <path>]

kwik asset show [<book>] [<folder>]             print model.lua: entries, paths, links
        [--json] [--project <path>]

kwik asset check [<book>]                       report broken links and inconsistencies, write nothing
        [--json] [--project <path>]             exit 3 when anything is found

kwik asset link <asset> [<layer>] --class <c>   set an asset on a layer (or a page, for audio)
        --book <b> [--pages <pages>] [--page <p>]
        [--type short|long|sync]                audio subclass
        [key=value …]                           extra class properties, as `layer set`
        [--copy]                                copy a file from outside assets/ in
        [--no-attach]                           write the class file, leave the scene alone
        [--force] [--dry-run] [--json] [--project <path>]

kwik asset unlink <asset> [<layer>] --class <c>  drop a link (and, with --layer, the class reference)
        [--pages <pages>] [--page <p>] [--book <b>]
        [--force] [--dry-run] [--json] [--project <path>]

kwik asset sync [<book>]                        reconcile model.lua with the code and the files
        [--prune] [--dry-run] [--json] [--project <path>]
```

Aliases: `ls` → `list`, `use` → `link`, `doctor` → `check`. `--folder <name>` is the long form of
the `<folder>` positional.

**Book resolution** is §19.3's (`--book` → `env.book` → the only directory under `App/`), and
**page resolution** is §19.3's `--pages`. `<folder>` is one of the editor's own
(`audios`, `videos`, `particles`, `sprites`, `sync`, `www`, `images`, `fonts`, `thumbnails`), or
any directory the book has.

**Asset resolution.** `<asset>` is tried, in order: an absolute path under the project; a path
relative to the book's `assets/` (`videos/kwikplanet.mp4`, `short/Thunder.wav`); a bare filename,
searched across every folder. A bare name that matches more than one file is **exit 3 listing the
candidates**; `<folder>` or the full path disambiguates. A name that matches nothing is exit 3
naming the folders searched — unless `--copy` is given and the argument is a readable source path,
in which case the file is copied into `<book>/assets/<folder>/`, creating the folder.

### 23.3 `list` and `show`

`list` is the console assetTable: it scans `<book>/assets/` exactly the way
`assetHelper.scanAssetFolders` does (§23.1, `particles/` included), and prints one section per
folder — `audios` split into short/long/sync, `images` grouped by page, and a `videos/<dir>/`
that holds no file of its own listed as a **folder asset** (a `video_png` sequence, §23.1.1).
`--linked` also prints each file's links as `<page>/<layer>`; `--orphans` prints only the files
with none. It reads no Lua, so it works on a book with no `model.lua`. There is no cache (Q6):
every run re-scans, which is also how the asset list is refreshed after a new file is dropped in.

`show` is the other half: it reads `<book>/assets/model.lua` as Lua (the way `lib/classes.lua`
loads the plugin's defaults — a table literal evaluated in an empty environment) and prints each
section's entries with `name`, `path`, whether the file/folder is there, and its links. It never
writes. Both take `--json`, which returns the same structure machine-readably.

**`check` is the read-only health report** (Q3). It writes nothing and exits 3 when anything is
found:

| finding | test |
| `broken` | an entry's file/folder is not under `assets/` |
| `dangling` | a link names a page (or a layer) the project does not have |
| `unlinked` | a class file names a key with no `model.lua` entry |
| `stale` | an entry/link nothing in the code references |
| `duplicate` | two entries with the same key, or a layer in two entries of one section |
| `bad-entry` | empty `name`, empty page, `@2x`/`@4x` as the only file, a `video_png` entry that is not a folder, a `web` entry whose file is not under `assets/www/` |

`check` reads the same three sources as `sync` (the scene files, the class files, the filesystem)
and reports the same categories, but never repairs. It is the answer to "is `model.lua` consistent
right now?" for a hook, a CI step or an editor session; `sync` is the repair.

### 23.4 `link` — "choose a video from the table, set it on a layer"

`kwik asset link <asset> <layer> --class video --book <book> --pages <pages>` is the console
version of the editor's flow — select a layer object, open the asset table, choose a file, save:

1. resolve the asset and the pages (§23.2);
2. require the layer in each page's scene (exit 3 otherwise);
3. write `components/<page>/layers/<layer>_<class>.lua`:
   - **generated** from the plugin's `<group>/defaults/<class>.lua` plus the class template via
     `lib/classes.lua`, exactly like `layer add --class`, with the asset property filled in and
     any `key=value` positionals applied; or
   - **edited in place** when the file exists — `layer set`'s textual rule, so comments, ordering
     and every other key survive a re-link;
4. add `<class>` to the layer's `class={ … }` in the scene, unless `--no-attach` (the same
   `lib.scene.set_classes` call `layer add --class` makes);
5. update `<book>/assets/model.lua`: find-or-create the entry in the class's section, set its
   `path`, and add `<page>/<layer>` to its `links` — removing `<layer>` from any **other** entry
   of that section on that page first, so the one-asset-per-layer rule holds.

The property written per class is the editor's binding table (SPEC §3 in
`kwik5-plugin/kwik/editor/asset/SPEC.md`): `video.url` = `path/name`, `particles.filename` =
`path/name`, `sprite.filename` = `path/name` plus `sheetInfo`, **`video_png` → `properties.url`
= the folder key** (no extension, `{ name = "my_png_seq", path = "videos/my_png_seq" }`, Q4),
**`web` → `properties.url` = the key without the leading `www/`**, subpaths kept
(`pages/app/index.html`, Q5), `sync` as above.
An unknown `--class` is exit 3 (as with `layer add --class`), and a `key=value` the class file
cannot accept is the refusal `layer set` gives.

**`--class audio` has no layer.** `kwik asset link Thunder.wav --class audio --type short
--page page1` writes `components/<page>/audios/short/Thunder.lua` from
`template/components/pageX/audio/audio.lua`, the paired
`models/<page>/audios/short/Thunder.json`, and appends `Thunder` to the scene's
`components.audios.short`; `model.lua`'s `audios` gets the entry with a `{ page = "page1" }` link
(no `layers`). The class value is `properties.filename = "Thunder.wav"` plus
`properties.folder = "short"` (a real audio file's shape, §23.1.1). `--type` defaults to `short`;
`long` and `sync` are the other subclasses (the `assets/audios/sync/` language folders
`en/`/`jp/` are preserved in `folder`). `--page` is required (there is no layer to infer it from),
and passing `<layer>` is exit 1. *(Q31 is settled — see §23.8.)*

`synchronized-sentence` audio also has a **layer** form, the `sync` class
(`layers/<layer>_sync.lua`, `audioProps.filename` + `textProps.sentenceDir`, §23.1.1), whose model
section is `syncs`, not `audios`. That is a layer link like any other and takes `<layer>`, not
`--class audio --type sync`.

`--copy` is the one place the CLI writes pixels or audio, and only when asked; it never
overwrites an existing file without `--force`.

### 23.5 `unlink` and `sync`

`unlink <asset>` removes the page/layer link from the entry, and with an explicit `<layer>` and
`--class` also clears the class file's asset property — leaving the class attached and its other
properties alone. It is the inverse of `link`, not `layer remove`. The entry stays in `model.lua`
while any link remains; a link to a page or layer that no longer exists is reported and skipped.
**The media file itself is never deleted** (Q3): it may be shared by several pages and books, and
`layer remove --images` / `page remove` are the only verbs that touch files.

`sync` makes `model.lua` trustworthy after a hand edit, an export or a merge. It reads every
page's scene and each layer's class files, extracts the asset each class names — `video.url`,
`video_png` → `properties.url` (the folder), `particles.filename`, `sprite.filename`, `web.url`,
`sync.audioProps.filename`/`sentenceDir` — plus each page's `components.audios[<type>]` list, and
compares that against `model.lua` (section by class: `videos`, `particles`, `sprites`, `www`,
`syncs`, `audios`). It also (re)populates the **`images`**, **`fonts`** and **`thumbnails`**
sections as plain file lists (`links = {}`), which the editor preserves and gains behaviour for
later (Q1); they are never link-checked.

| report | meaning | action |
| `linked` | named in both | none |
| `missing` | a class names an asset that `model.lua` does not have | add the entry and link |
| `broken` | an entry names a file that is not under `assets/` | report; exit 3, or `--prune` drops it |
| `stale` | an entry or link nothing in the code references | report; `--prune` drops it |

Without `--prune`, `sync` adds only and prints what it would drop. It never reorders entries or
invents a section: the file is merged textually (the `scene.lua` philosophy), and a `model.lua`
that cannot be parsed is exit 3 with the line to fix, exactly like `index.lua` (§19.5).

**The editor is not a co-writer while the CLI owns the file (Q2).** §23.1.2 shows the editor
re-rendering `model.lua` whole from a template that carries only `videos`, so a non-video entry the
CLI writes is lost on the editor's next asset-class save. The agreed fix is editor-side: a setting
(`env.props.assetModelWrite = false`, SPEC §5.7 in the editor document) makes the editor stop
writing `model.lua` altogether, and `link`/`sync` are then stable. Until that flag ships,
`kwik asset` should **warn when a Simulator for the book is reachable with the write enabled**
(or unconditionally say so in `--json`), and `check` should flag a `model.lua` written in the
editor's old shape (`name = ""`, `path` stripped of its kind folder) as `bad-entry` rather than
silently repairing it.

### 23.6 The shortcut on `layer add` / `layer set`

The common case is not a separate ritual:

```
kwik layer add rect_0 --class video --asset kwikplanet.mp4  --book MyBook --pages video
kwik layer set rect_0 --class video --asset logo_393645.mp4 --book MyBook --pages video
```

- `layer add … --class video --asset <file>` renders the class file **with** the asset property
  and writes the `model.lua` link in one pass, all-or-nothing across pages — `link`'s steps 3–5
  without a second command. It needs `--class` and is exit 1 without one.
- `layer set … --class video --asset <file>` is the re-point: it edits the existing class file's
  property and moves the link, which is "choose a different video for this layer" in the editor.
  Other `key=value` pairs may accompany it.
- `--asset` is not accepted with `--image` (whose pixels are resolved by
  `assets/images/<page>/`, §19.9) or for a shape; a `--class` that names no asset warns and
  ignores it.

Everything `layer add --class` already does (scene entry, `--action`, `--replace`, `--force`,
rendering from the plugin's defaults) is unchanged; `--asset` only fills the class's file
reference and the link.

### 23.7 Rules

- **Files the CLI does not own.** The editor's `renderAssets` re-renders `assets/model.lua`
  whole from `resources/template/assets/model.lua`, which carries **only `videos`** (§23.1.2),
  and only when a `video`/`sprite`/`particles`/`audio` class is published. So unless the editor is
  told to leave the file alone (`env.props.assetModelWrite = false`, Q2, §23.10), a CLI edit — or
  a hand edit — can be lost the same way, and non-`videos` sections are not preserved. `sync` is
  the repair, `check` the report, and both say so. The class file is hand-authored/CLI-owned and
  is never rewritten by the exporter (§20.1).
- **The editor's old shapes are reported, not silently rewritten.** A `model.lua` the editor
  wrote before this work (`name = ""`, a `path` stripped of its kind folder, a link with an empty
  `layers` list) is read by `show`/`sync` but flagged by `check` as `bad-entry`, so the caller sees
  what is stale instead of a silent repair.
- **One asset per layer per class**, per page (the editor's rule). `link` enforces it; `sync`
  reports a violation rather than picking a winner.
- **Assets are never deleted.** `kwik asset` has no `remove` verb in v1: a file under `assets/`
  may be shared or expensive to regenerate, and `unlink` already stops referencing it (Q34).
- `--dry-run` prints every file it would write and every entry it would add or drop, and writes
  nothing; `--json` reports the same. `link`/`unlink`/`sync` are **all-or-nothing** across the
  selected pages and `model.lua` — if `model.lua` cannot be updated, no class file is written.
- Exit codes: 9 not a project; 3 conflicts (unknown class, missing layer, missing or ambiguous
  asset, unparseable `model.lua`, a `broken` entry under `sync`); 1 usage (`--class` missing,
  `<layer>` given to an audio link).

### 23.8 Resolved questions

*(Checked against `kwik5-sample-books` on 2026-09-30; §23.1.1 is the evidence. Q31–Q36 were then
answered by the owner — the editor side is folded into `kwik5-plugin/kwik/editor/asset/SPEC.md`,
and the answers' CLI consequences are in the sections named below.)*

| # | Question | Answer | Here |
| Q31 | does `audios` belong in `model.lua`? | yes — `{ name, path = "audios/<sub>", links = { { page } } }`, the shape the editor's disabled test documents. The CLI writes it; the editor preserves it (§5.7 of the editor spec) | §23.4 |
| Q32 | does `layer set --asset` re-point silently? | yes, silently and reported; the editor re-points on save | §23.6 |
| Q33 | what does `particles` link? | the **emitter** (`.json`/`.lua`), not the texture; `{ name = "air_stars.json", path = "particles" }` | §23.4 |
| Q34 | `remove`/`import` verbs? | no delete; `--copy` for import. **Check** is a verb (§23.3) | §23.3, §23.5 |
| Q35 | `web`/`sync`/`video_png` mapping? | `web.url` = key minus `www/`, subpaths kept; `sync` = `audioProps.filename` + `textProps.sentenceDir`, section `syncs`; `video_png` = a **folder** entry in `videos`, `properties.url` = the folder | §23.3, §23.4 |
| Q36 | `sync --prune` on a shared asset? | per book; `isSharedAsset` is a layer property, not a cross-book asset | §23.5 |

Two follow-ups the answers created:

- **Editor write-disable (Q2).** `env.props.assetModelWrite = false` stops the editor writing
  `model.lua` while the CLI owns it (editor spec §5.7). Until it ships, `kwik asset` warns, and
  `check` reports the editor's old shapes rather than silently fixing them (§23.5).
- **Cache (Q6).** No App Support cache on either side: the CLI re-scans every run, the editor
  re-scans on load (editor spec §4.3). `list`/`sync` are the refresh.

### 23.9 Test plan

- **`test/reference-books/` is the golden fixture** (§23.11): the `asset` book, its pages, class
  files and `model.lua`, with the real media. `check` must exit 0 on it, `show --json` must match
  its `model.lua`, and `link`/`sync` on a temp copy must reproduce it. The build plan is
  `test/reference-books/PLAN.md`.
- `test/internal/asset/` (lunatest, like `test/internal/layer/`): `list` on a book with the
  editor's folder set — including a `particles/*.lua`, an `@2x` and a dotfile, and a
  `videos/<dir>/` image sequence (a folder asset) — plus `--linked`, `--orphans`; `link` for a
  video (generated class file: `target`, `url`), a re-link (silent, §23.8 Q32), a second layer on
  the same asset (two links, no duplicate), a third layer moving off it (removed from the old
  entry), `--no-attach`, `--dry-run`, `--json`; a `web` file in a subfolder
  (`pages/app/index.html`); `check` over a deliberately broken book
  (`broken`/`dangling`/`unlinked`/`stale`/`duplicate`/`bad-entry`) exiting 3 and writing nothing;
  `sync` adding a missing entry, reporting a broken one and `--prune` dropping a stale one, and
  populating `images`/`fonts`/`thumbnails`; the `assetModelWrite = false` path (warn, no
  requirement to close the editor); the audio path's scene-list edit.
- The `animation`/`interaction` reference suites already copy real `assets/` trees
  (`test/specs/animation/animation_support.lua`), so `sync` is asserted against a real
  `model.lua` (`videos = { { name = "kwikplanet.mp4", path = "videos", links = {} } }`) and a real
  `rect_0_video.lua`.
- No Simulator: every assertion is a filesystem read or a parse.

### 23.10 The editor-side contract

The editor and the CLI are two writers of one file, so the shape above only holds if
`kwik/editor/asset/` is revised alongside this command. The editor half is specified next to its
code, in the plugin repo:

```
kwik5-plugin/kwik/editor/asset/SPEC.md    (branch develop)
```

It is the same contract this section assumes, and it answers the questions §23.8 left open. The
summary, so a reader of this document knows the dependency:

- **The schema is shared and canonical.** `<path>/<name>` is the key; `path` is the folder under
  `assets/` with nothing stripped; `name` is never empty; links are
  `{ page, layers = { … } }`, one per page. (Editor spec §2.)
- **The editor must merge, not regenerate.** Today `renderAssets` re-renders the whole file from
  `resources/template/assets/model.lua`, which carries only `videos` and has never carried
  `particles`/`syncs`/`www`/`images` (editor spec §5.2). **While the CLI owns the file the editor
  must stop writing it**: `env.props.assetModelWrite = false` (editor spec §5.7, Q2).
- **The binding table is shared.** The per-class property map (`video.url`, `particles.filename`,
  `sprite.filename` + `sheetInfo`, `web.url` (subpaths kept), `sync.audioProps.filename`/
  `sentenceDir`, `video_png` → the folder, `audio.filename`/`folder`) is the same table in both
  tools (editor spec §3) — this is what answers Q33 and Q35.
- **Both directions must round-trip.** The CLI's `show`/`check`/`sync`/`link` must read a file the
  editor wrote (legacy `page=` spacing, `name=""` rows, videoDir-stripped paths) and the editor's
  `read` must read a file the CLI wrote. `sync` is the repair if either side is interrupted;
  `check` is the report.
- **`images`/`fonts`/`thumbnails` are live sections** the CLI populates (Q1) and the editor
  preserves until it grows behaviour for each (editor spec §2.2).
- **No cache.** The CLI re-scans every run; the editor re-scans on load (editor spec §4.3, Q6).
- **The disabled test suite is the editor's to enable** (`Solar2D/Test/asset/suite_assets.lua`, all
  `xtest_*`). Its fixtures and this section's `test/internal/asset/` should be the same books, so a
  file one side writes is asserted readable by the other.

Who owns what: the CLI owns `kwik asset` (headless list/show/check/link/unlink/sync, and the
`--asset` shortcut) and never opens the editor; the editor owns the interactive flow and the undo
history. Neither requires the other to have run — `sync` on either side reconciles.

### 23.11 The reference book (`test/reference-books`)

The schema above has one worked example, checked in and hand-authored (not generated by the CLI,
which would make it a tautology): the project `test/reference-books` with the book **`asset`**, one
page per asset kind — `audio`, `video`, `video_png`, `particles`, `sprite`, `sync`, `web`, `image`,
`thumbnails` — each page carrying the layer and class that names its asset, the real media copied
from `kwik5-sample-books`, and the desired `App/asset/assets/model.lua`.

The build plan, including the exact copy list, the literal `model.lua`, the page scenes and the
class files, is `test/reference-books/PLAN.md`; the re-runnable reproduction commands are
`test/reference-books/BUILD.md`. It is the golden fixture for §23.9:

- `kwik asset check` on it must exit 0 — it is consistent by construction, so a false positive is a
  CLI bug;
- `kwik asset show --json` must equal its `model.lua` entry for entry (the eight sections of §2.2,
  including the folder asset `videos/my_png_seq`, a two-layer link, a page-level audio link, the
  `sheetInfo` sibling and the `links = {}` registry sections);
- `link`/`sync` on a temp copy must reproduce it.

The reference is CLI-owned, so its `Solar2D/main.lua` sets `env.props.assetModelWrite = false`
(§23.10), documenting the Q2 contract in a place that runs.

### 23.12 `html` — the whole `assets/` tree as one page

Landed 2026-10-30. `kwik asset html [<book>] [--out <path>] [--no-durations] [--json]` writes
`<book>/DESIGN-BOOK-ASSET.html`: every file under `<book>/assets/`, grouped by kind (spritesheets,
video, audio, thumbnails, shared, per-page images, sidecars) with the facts a reviewer needs before
opening the Simulator.

Why: an asset tree is judged by three numbers that `ls` cannot show — **pixel size** (a sheet that
is not 1280×960 is a build defect), **unique colours** (a PNG with one colour is a failed render,
not art) and **duration** (`ffprobe`; a 0.2 s ambience is not a 20 s loop). The page marks a
single-colour PNG with a red border, lists in place every page folder that holds no images at all,
and prints the path under each thumbnail so the file can be found.

Shape:

- `src` is **relative** (`assets/…`), so the page opens from disk with no server; nothing is
  embedded, because the tree is tens of megabytes and a base64 copy would be stale after the next
  build. Images are `loading="lazy"`.
- Images carry `width × height`, bytes and colour count; video and audio carry the `ffprobe`
  duration and a player; sidecars are tabulated with sizes.
- `--no-durations` skips the `ffprobe` pass (and the page says so); without `ffprobe` on `PATH` the
  same thing happens automatically.
- `--json` prints the report (`book`, `out`, `files`, `bytes`, `counts`, `pages`, `empty_pages`,
  `ffprobe`) instead of writing HTML — the same document `lib.asset_html.build()` returns.

Two host primitives were added for it and are reusable: `kwik.image.info(path)` (width, height,
format, colour count, via Go's decoders — Lua 5.1 cannot decode a multi-megapixel PNG) and
`kwik.fs.stat(path)` (bytes/dir/mtime, so a report can size a tree without reading it). Probe
external tools with `lib.shell.which(name)`, **not** `shell.available`: the latter probes
`<name> --version`, which `ffmpeg`/`ffprobe` reject, so it reports a false negative (that bug was
already worked around inside `commands/recording.lua` and is now fixed at the source).

## 24. Syntax help (`kwik help`)

Status: **implemented** (landed 2026-10-03) — `kwik help [command]`, `help commands`,
`command <class.verb>`, `classes`, `class <name>`, all with `--json`. Originally specified
(2026-09-30) because `lua/commands/help.lua` printed one static page and ignored its arguments;
§5 has promised `kwik help [command]` since the first draft. This section is the syntax reference
an **AI coding agent or a user** needs: the exact
Lua table a class takes, and the exact JSON/Lua an action takes, without reading the plugin's
source.

The plugin already ships both syntaxes inside the project. The CLI surfaces them instead of
inventing them, and validates against the same files it documents — so help and validation can
never disagree.

### 24.1 The sources

All under the project's `Solar2D/lua_modules/kwiksher/resources/template/`:

| Syntax | File | Shape |
| Action catalog | `commands/model.lua` → `M.commands` | `{ class = { verb = { param = default } } }` |
| Rendering template | `commands/pageX/actionX.lua` | the Mustache body per `{{#class}}{{#verb}}` — the renderer, **not** the syntax source |
| Class defaults | `components/pageX/<group>/defaults/<class>.lua` | a Lua table literal (`name`, `properties`, `actions`, `from`/`to`, …) |
| Effect params | `components/pageX/<group>/defaults/filters.json` | the parameter table the filter/composite/generator templates flatten |

### 24.2 Decision: `commands/model.lua` is the catalog

**`M.commands` in `resources/template/commands/model.lua` is the CLI's action catalog.** It is
the table the editor's own action-command builder reads
(`kwik/editor/action/controller/selectActionCommand.lua`), and its verbs and parameter names
match the `{{#…}}` sections of `actionX.lua` and the runtime's `AC.*` helpers — it is the
catalog that actually gets rendered.

**Parsing `actionX.lua` for syntax is rejected.** It is a Mustache *renderer*: its
`{{target}}`/`{{playOnce}}` substitutions are positional and unquoted, several sections are
commented out, and it carries no defaults. The catalog is data, and it already carries the
default value of every parameter, which is what help must print.

`kwik/editor/action/_model.lua` is a **different** catalog — the editor's *action-table* UI, not
this one. The two disagree with each other and with the runtime:

| Class.verb | `_model.lua` | `commands/model.lua` | `actionX.lua` / runtime |
| `animation.playRandom` | absent | present | rendered (`{{#playRandom}}`), `AC.Animation:playRandom` |
| `animation.playSequential` | absent | present | rendered, `AC.Animation:playSequential` |
| `animation.playAll` | present | absent | **no section** — renders an empty action |
| `page.gotoPage` param | `page` | `pageName` | rendered as `AC.Page:gotoPage("{{pageName}}", …)` |
| `page.reload` | `reload` | `reload` | runtime verb is `reloadPage`; `actionX.lua` renders `reloadPage` |

So `lib/action.lua`'s catalog source changes from `editor/action/_model.lua` to
`commands/model.lua`. This is a correctness fix, not a preference: today `kwik command add
--actions` **rejects** `animation.playRandom`/`playSequential` (they exist) while **accepting**
`animation.playAll` (which renders nothing). Where `commands/model.lua` and `actionX.lua` still
disagree (`page.reload`), the catalog is the reported syntax and the rendering template remains
the ground truth for what executes; the mismatch is a plugin-side issue, not something the CLI
should paper over.

### 24.3 Command surface

```
kwik help                                  the static usage page (today's behaviour)
kwik help commands [--json]                every class.verb with its params and defaults
kwik help command <class.verb> [--json]    one action: params, defaults, the JSON form
kwik help classes [--json]                 every class the plugin ships, with its group
kwik help class <name> [--json]            one class: the Lua table it generates
```

Aliases: `help actions` → `commands`, `help action` → `command`.

### 24.4 Rules

- **Bare `kwik help` stays project-free** (it is the static page, as today). Every syntax topic
  resolves a project exactly like the other nouns (`--project <path>`, else the current
  directory); without a readable plugin tree it is exit 3 with the `kwik update` hint.
- **One reader for the catalog.** `commands`/`command` load `commands/model.lua` through the
  same code `lib/action.lua` validates with (including the `goto` key, which gopher-lua
  reserves, renamed around the load). Help cannot describe a verb validation would reject.
- **`class` shows what `layer add --class` writes.** It reuses `lib/classes.lua`'s discovery
  (`known`, `locate`) and defaults loader, and prints the same table (with the effect group's
  `filters.json` flattened). What help prints is what the CLI generates.
- **Text by default, `--json` for agents.** Text is a readable table plus a copy-pasteable
  example; `--json` is the machine form:

  ```json
  {"classes":[{"name":"animation","verbs":[{"name":"play","params":{"_target":""}}]}]}
  {"classes":[{"name":"linear","group":"animation","defaults":{ … }}]}
  ```

- **No network, no writes.** Help only reads the installed plugin; it never touches `App/`,
  never needs the Simulator, and exits 0.
- `commands`/`classes` list the whole catalogue (what the plugin provides), not just the classes
  a given page uses — the question being answered is "what can I write", not "what exists here".

### 24.5 Test plan

- A Go/Lua unit test for the `commands/model.lua` loader: `animation.play` → `{ _target = "" }`,
  `web.goto` survives the `goto` rename, `page.gotoPage` → `pageName`.
- `test/internal/help/`: `commands` and `classes` against the sample project, `--json` shape,
  and a missing-project exit 3.
- A regression assertion for §24.2: `command add --actions '[{"command":"animation.playRandom",
  "params":{"filter":"","playOnce":true}}]'` is accepted, and `animation.playAll` is not.

## 25. Simulator recording (`kwik record`)

Status: **implemented and verified** (ROADMAP 3.1–3.3). The plugin routes
(`~/GitHub/kwik5-plugin` @ `a1b1485` plus the capture-timer fix `4716602`), the CLI `kwik record`
(3.2) and the e2e integration (`kwik test test/e2e --record`, 3.3) are done. The real-Simulator
acceptance (§25.12) passes: `kwik record` captured 36 frames over 3 s at 15 fps (480 × 294, two
frames differ), and `test/e2e --record` wrote one multi-frame `.mp4` per page. Specified
(2026-09-30). The design comes from
`docs/HANDOFF-recording.md` (Option C: an in-Simulator capture loop driven by the HTTP server);
this section is the CLI/plugin contract and resolves that handoff's open questions (§25.9). It
reuses the machinery `kwik screenshot` already ships (§22.7).

### 25.1 Goal

Record the running Solar2D Simulator to a video: `kwik record` starts a frame-capture loop inside
the Simulator, waits, stops it, and assembles the frames with `ffmpeg` into an `.mp4`. It must work
without OS Screen Recording permission and without window chrome, and be usable by hand
(`kwik record`) and from the end-to-end spec (`kwik test test/e2e --record`), so an animation or
interaction can be reviewed (and analyzed by an AI) after the fact.

### 25.2 Why the capture is inside the Simulator

The OS route (`screencapture`) needs Screen Recording permission and a window id and captures the
desktop; polling `/api/screenshot` from the CLI costs one HTTP round trip per frame. Instead the
Simulator captures its own frames on a timer (the same `display.captureScreen` + `display.save`
`serveScreenshot` uses), the CLI asks when to stop, and reads the frames off disk.

### 25.3 Plugin routes (`kwik/server/`)

A new `controller/recordingManager.lua`, wired like `interactionManager.lua`:

```
GET    /api/recording/start?fps=<n>&maxFrames=<n>[&force=1]  -> {id, dir, pattern, fps, frame}
GET    /api/recording/stop                                    -> {id, dir, pattern, fps, frames}
GET    /api/recording/status                                  -> {recording=true, id, frame, maxFrames} | {recording=false}
DELETE /api/recording                                         -> {removed=true}
```

- `start` refuses with `{error="already recording", …}` while one is running, unless `force=1`
  (cancel and restart). `maxFrames` is mandatory and capped by the route (1800).
- `stop` cancels the timer and reports the frame count, the **absolute** directory, and the
  filename pattern. A Simulator restart loses an in-flight recording — report `frames=0`, not an
  error.
- `status` lets `kwik record --stop` find and stop a hand-run recording.
- `DELETE` removes the frame files.
- `GET /api/recording/frame/<n>` is **deferred** (§25.9): only a remote Simulator needs it.

### 25.4 The capture loop

```lua
-- start
local id = "kwikrec-" .. os.time()            -- one recording at a time
recording = { id = id, fps = fps, frame = 0, maxFrames = maxFrames,
              dir = system.TemporaryDirectory, pattern = id .. "-frame-%05d.png" }
recording.timer = timer.performWithDelay(math.floor(1000 / fps), function()
  recording.frame = recording.frame + 1
  local snap = display.captureScreen(false)
  if snap then
    display.save(snap, { filename = string.format(recording.pattern, recording.frame),
                         baseDir = recording.dir })
    snap:removeSelf()
  end
  if recording.frame >= recording.maxFrames then stop() end
end, -1)  -- `-1` repeats forever; without it the timer fires once
```

`display.captureScreen(false)` + `display.save` is exactly `serveScreenshot`'s call; no new
Solar2D API. `pattern` is a **flat** name (prefix + frame number) in
`system.TemporaryDirectory`, so no `mkdir` is needed.

### 25.5 Where the frames land

`system.TemporaryDirectory` resolves to a real path on the CLI's machine
(`~/Library/Application Support/Corona Simulator/…` on macOS), so `stop` returns an absolute `dir`
and the CLI reads the `*.png` files directly with `kwik.fs` and feeds them to `ffmpeg`. No HTTP
per frame for the local case; the remote `frame/<n>` download is deferred.

### 25.6 CLI surface

```
kwik record [path] [--out <file>] [--url <base>] [--book <b> --page <p>]
                   [--fps <n>] [--seconds <s> | --frames <n>]
                   [--keep-frames] [--timeout <s>] [--force] [--stop] [--json]
```

Alias `rec` → `record`. A new `lua/commands/recording.lua`, registered in `lua/cli.lua`
(`record = "commands.recording"`) and added to `help.lua`, like `screenshot`.

### 25.7 Flow

1. `project.require_project(root)`; default `--out` = `<project>/.kwik/logs/recording.mp4` (the
   fixed-dir convention of `simulator.log` and `screenshot.png`).
2. If `--book`/`--page`: `GET <base>/<book>/<page>` (the `render_page` helper `screenshot.lua`
   uses).
3. `GET <base>/api/recording/start?fps=<n>&maxFrames=<n>`.
4. Wait `--seconds` (default **5**) or until `--frames` are reported, bounded by `--timeout`
   (default duration + 10 s). A `^C`-interrupted run still stops in step 5.
5. `GET <base>/api/recording/stop` → `{dir, pattern, frames, fps}`.
6. Assemble with `ffmpeg` (§25.8). Missing `ffmpeg` → exit 3, frames kept, the directory named in
   the message.
7. Unless `--keep-frames`: `DELETE <base>/api/recording`.
8. `--json` prints `{path, frames, fps, requestedFps, seconds, bytes, frames_dir}`.

`kwik record --stop` skips steps 2–7: it reads `status`, `GET`s `stop`, and prints the frame info
(no assembly), for a hand-run recording.

Exit codes follow §13: **1** usage, **3** the server or `ffmpeg` failed, **4** the server is
unreachable.

### 25.8 `ffmpeg` assembly

```
ffmpeg -y -framerate <fps> -i <dir>/<pattern> -c:v libx264 -pix_fmt yuv420p \
       -vf "scale=trunc(iw/2)*2:trunc(ih/2)*2" <out>
```

- `libx264` + `yuv420p` needs **even** width and height; the stage is 480 × 295, so the `scale`
  filter is required.
- `-framerate <fps>` is the *input* rate, kept equal to the recording fps so playback is real-time
  even if the Simulator dropped frames. `--json` reports both `requestedFps` and the effective
  `frames/seconds`; dropped frames are not a failure.
- `.mp4` by default; `--out` ending `.mov` keeps H.264 in mov (`-f mov`).
- `ffmpeg` runs via `kwik.exec` (capture `{code, stdout, stderr}`); a non-zero code is exit 3 with
  the last stderr lines.

### 25.9 Resolved questions (from `HANDOFF-recording.md` §10)

1. **Flat frames, no subdirectory.** `display.save` writes `<id>-frame-%05d.png` directly in
   `system.TemporaryDirectory`; no `mkdir` dependency, no probe.
2. **Both `--seconds` and `--frames`.** `--seconds` is the friendly default (5 s); `--frames`
   overrides it. `maxFrames = frames` or `seconds × fps`, capped at 1800.
3. **Remote Simulator deferred.** No `frame/<n>` route in v1; the local path reads the returned
   `dir`.
4. **e2e recordings live in `<project>/.kwik/logs/record/<page>.mp4`.** `.kwik/logs/` is already
   gitignored.
5. **`--stop` exists**, backed by `GET /api/recording/status`.

### 25.10 Guardrails

- **Cap frames.** `stop`, `maxFrames`, and the route's absolute cap guard a forgotten recording; a
  Simulator restart means "no frames", not an error.
- **`captureScreen` is synchronous and allocates a texture per call.** 15 fps is a safe default;
  60 will drop frames. Do not treat `frames < fps × seconds` as failure.
- **One recording at a time.**
- **No audio.** Out of scope.

### 25.11 Test integration

- `lua/commands/test.lua`: `--record` (and `--record-fps`, `--record-hold`) set
  `KWIK_E2E_RECORD`; `test/e2e/e2e_support.lua` starts a recording around each page's `kwik run`,
  holds `--record-hold <seconds>` (default 2) so the animation plays, then stops, assembles, and
  writes `<project>/.kwik/logs/record/<page>.mp4`. A failed recording is a **warning**, not a page
  failure.
- `test/go/recording_test.go` stubs the routes and asserts the request bodies, the `ffmpeg`
  invocation (PATH stub), the missing-`ffmpeg` exit 3, and the unreachable exit 4.

### 25.12 Acceptance

1. `kwik run test/sample-books`, then
   `kwik record test/sample-books --book animation --page blink --fps 15 --seconds 3 --out /tmp/blink.mp4`
   → the file exists, `ffprobe` reports ~3 s, `frames > 1`, and two extracted frames differ.
2. `kwik test test/e2e --record` → one `.mp4` per page and the normal e2e results unchanged.
3. `--seconds 600` without a stop does not run forever (the cap is reported).
4. `ffmpeg` absent → exit 3, frames kept, the directory named.
5. No Screen Recording permission is required; the frames are stage pixels (480 × 295 for the
   editor skin), not the desktop.

## 26. Nested layers

Status: **implemented** (ROADMAP 4.1). The design was written from the reference book's
`interaction/button` page (`~/GitHub/kwik5-sample-books`); see §26.8.

### 26.1 Goal

Some books group layers. The exporter/editor can put a layer *inside* another one — the reference's
`interaction/button` page has `readMe` holding `en`, `ja`, `pt`, `sp` — and the runtime addresses the
child by its **full path** (`readMe/en`). The CLI must read, create and edit those layers, and the
flat behaviour every other command relies on (§19, §20, §23) must not change.

### 26.2 The scene shape

Both shapes stay a list of `{ name = { … } }` entries. A **flat** entry's value is its class clause:

```lua
{ rect_0 = { class= { "blink" } } }
```

A **parent** entry's value is instead a **child list** — each child is itself written in the flat
syntax, one level down:

```lua
{ readMe = {
    { en = { class= { "button" } } },
    { ja = { class= { "button" } } },
  }
}
```

The CLI writes that inline; the editor/exporter writes the same thing multi-line (the reference has
each child on its own lines). `lib.scene` parses both, and a parent's own `classes` are empty — its
`class=` clause belongs to the parent only when it has none (a parent with children has no class).

### 26.3 Addressing

A nested layer is addressed by its **path** `parent/child`:

```
kwik layer set readMe/en duration=250 --book interaction --pages button
kwik layer get readMe/en --book interaction --pages button
kwik layer diff readMe/en --against <reference> --book interaction --pages button
kwik layer remove readMe/en --book interaction --pages button
```

A bare child name (`en`) is **not** accepted — the path is the identity, exactly as the class's
`target` is. `layer` (list) prints `parent/child` for each child, after the parent.

### 26.4 The file layout

A child's files live under its parent's directory, named after the **basename**:

```
components/<page>/layers/<parent>/<child>.lua
components/<page>/layers/<parent>/<child>_properties.lua
components/<page>/layers/<parent>/<child>_<class>.lua
components/<page>/layers/<parent>/index.lua      the parent directory's module stub
```

Path composition is literal: every place that builds `<layers dir>/<name><suffix>` receives
`parent/child`, and the `/` becomes the directory boundary. Image assets follow suit
(`assets/images/<page>/<parent>/<child>.png`; §19.9's rules unchanged), as does the `path` class's
curve file.

### 26.5 `layer add --parent`

```
kwik layer add <child> --parent <parent> [--shape … | --image …] [--class …] [--force] …
```

- The parent must already be in the scene (it is a top-level entry); a missing parent is exit 3.
- `<child>` is a plain layer name (`valid_name`: no `/`); the path is the parent's plus the child's.
- The rendered layer and class files use the **full path** as their layer name, so the reference's
  shape is reproduced exactly: the class's `properties.target = "readMe/en"` and its
  `name = "readMe/en_<class>"` (the button template renders `name = "{{layer}}_button"`).
- A new parent directory gets `index.lua` from the plugin's
  `resources/template/components/pageX/layer/index.lua`; an existing one is left alone.
- Adding a second child appends to the parent's existing child list; the parent's entry is untouched
  otherwise. `--force` replaces an existing child's files the same way a flat `--force` does.

### 26.6 set / get / diff / remove

- `set readMe/en key=value` writes `components/<page>/layers/readMe/en_properties.lua` (creating it,
  §20.2), or with `--class` the class file's `M.properties`. The path composes; nothing else changes.
- `get` / `diff readMe/en` cover the child's `code`, `_properties` and class files, and `diff`
  compares them against `--against <project>` (its `layer_files` uses the same path). `--summary`
  reads the child's class `M.properties`/`M.actions` like a flat layer's (§19.9).
- `remove readMe/en` deletes the child's files and removes it from the parent's list, leaving the
  parent (and its other children). The `index.lua` stub stays.
- `remove readMe` removes the parent entry and **every** file under `layers/readMe/` (the child
  files, their classes and `index.lua`), because the whole subtree is gone.
- A parent's `_properties` file is never written; the parent has no properties of its own.

### 26.7 Errors and exit codes

§13's taxonomy, unchanged: **1** usage (`--parent` with no parent, a bad child name), **3** conflict
(no such parent, the child is already in the scene without `--force`, a scene the CLI cannot read, a
child that is not there). All edits are **all-or-nothing across the selected pages**, like §20.

### 26.8 The reference

`~/GitHub/kwik5-sample-books/Solar2D/App/interaction/button.lua` (the `readMe` parent and its four
children) and `interaction/components/button/layers/readMe/` (`en.lua`, `en_button.lua`,
`index.lua`). The child's layer file carries `name = "readMe/en"`; the class `en_button.lua` carries
`name = "readMe/en_button"` and `properties.target = "readMe/en"`.

### 26.9 Resolved questions

- **Q37 — does a parent need `index.lua`?** The reference ships one in every nested directory (a
  no-op module stub the runtime loads), so the CLI writes it from the plugin template when it first
  creates the directory. It is not required to *read* a nested layer.
- **Q38 — is the parent itself a layer?** The reference's `readMe` has no code file: it is a
  grouping node. `layer add <parent>` writes an ordinary `<parent>.lua` as well, so a CLI-made
  parent is a normal layer that *also* holds a child list; both are read the same way, and
  `layer remove <parent>` (and `get`) handle either. A file-less container — the reference's
  exact shape — is accepted when read or edited, but `layer add` has no flag that creates one;
  a CLI parent keeps its own `.lua`.
- **Q39 — one level or many?** The reference nests one level. `lib.scene` parses a child list at any
  depth and `find` accepts `a/b/c`, but `layer add --parent` takes a **top-level** parent only; a
  deeper tree is read and edited, not created.

## 27. Utility commands (`kwik font`, `kwik install`, `kwik psd`)

The detailed design is **`docs/UTILITIES.md`**; this section is the contract. The three commands
port three scripts that ship in `Kwik-Dev/kwik5-project-template`:

| source | command |
|---|---|
| `Scripts/fetch_google_fonts.sh` | `kwik font` |
| `update_kwik.sh` / `.bat` (retired) | `kwik install` |
| `Scripts/create_layered_psd.py` | `kwik psd` |

### 27.1 Decision changes

| # | decision |
|---|---|
| **D-E (revised, approved 2026-10-01)** | Module installation is **natively implemented** by the CLI (`kwik install`): resolve the release, verify the asset sha256, extract to a temp tree, swap `lua_modules/kwiksher`, copy the source tarball's `lua_modules`, install the skins. The CLI **asks for approval** before it writes (`--yes` accepts). There is **no script path**: the template's `update_kwik.sh`/`.bat` were retired (Q5), `--installer` was removed, and passing it is a usage error. This supersedes "the CLI does not reimplement it". |
| **D-K** | A **wrapped external tool** is allowed when a native port would expand the thin host (PSD writing, TTF rasterizing): `kwik psd` wraps `python3`, the way `kwik record` wraps `ffmpeg`. `doctor` checks the tool. |
| **D-L** | Every external download is **pinned and sha256-verified** (the plugin asset, the fonts). A mismatch is exit 4, never a silent file. |
| **§17 (amended)** | Non-goals lose "reimplementing module installation" and "PSD authoring"; PSD authoring is a wrapper (D-K), and module installation is native (D-E revised). |

### 27.2 `kwik install [path]`

```
kwik install [path] [--tag <tag>] [--plugin <file.tgz>] [--no-modules] [--no-skins]
                    [--yes] [--force] [--dry-run] [--json]
```

0. **Ask for approval** before writing (installing touches the machine-global skins dir): the
   prompt names the tag, the digest prefix, the target `lua_modules` and the skins dir; the default
   is no. `--yes` accepts non-interactively (this gives `--yes` a meaning — ISSUES #7); `--dry-run`
   never prompts; a non-TTY without `--yes` proceeds and logs that it assumed yes.
1. Resolve the release: `--tag` pins it, otherwise the **newest release that publishes
   `kwik5-plugin.tgz`** (the B2 guard, walking `/releases`, not `/releases/latest`). None → **5**.
2. Download the asset to a temp file with its `digest` as `sha256` → **4** on mismatch.
3. Extract to a temporary tree, then replace `Solar2D/lua_modules/kwiksher` (all-or-nothing; a
   failed extraction leaves the old tree intact).
4. Copy the release source tarball's `Solar2D/lua_modules` (everything except `kwiksher`), unless
   `--no-modules`.
5. Install the 4 `Scripts/kwikEditor*_mac.lua` skins into `kwik.skins_dir()`, unless `--no-skins`
   (**fixes the `--no-skins` gap, ISSUES #15**).
6. Record `plugin.tag`, **`plugin.digest`** and `plugin.installedAt` in the manifest (ISSUES #23).

`--plugin <file.tgz>` installs a local tarball and skips steps 1–2 (offline/dev). `--force`
reinstalls even when the tag matches. `kwik new` step 4 and `kwik update` call this; `kwik update`
gains `--tag`, `--force` and `--no-skins`. There is no script installer: the flag is gone.

Host addition: **`kwik.archive.extract(tgz, dest, {strip = N})`** (Go `archive/tar` +
`compress/gzip`, no new dependency), which rejects path escapes and returns `{files, bytes, skipped}`.

Only the plugin-tree swap (step 3) is atomic. The `lua_modules` copy is **additive — a module
removed upstream lingers** (the shell script pruned it; this spec does not) — and the skins are
copied last, so a failure there leaves the new plugin tree in place with the previous manifest; the
next run reinstalls because the recorded tag/digest no longer matches.

### 27.3 `kwik font [list | fetch]`

```
kwik font [list] [--json]                       # the pinned catalog
kwik font fetch [--font <name>]… [--target <dir>] [--book <b>] [--force] [--dry-run] [--json]
```

The catalog lives in `lua/lib/fonts.lua` as `{name, file, url, sha256}` and keeps the **script's
exact file names** (`Roboto-Regular.ttf`, `Roboto-Bold.ttf`, `Roboto-Italic.ttf`,
`Roboto-Medium.ttf`, `NotoSansJP-{Regular,Bold,Medium}.ttf`); `--font` selects the file stem
(`Roboto-Regular`). `fetch` downloads through `kwik.http.download` with `sha256`; a file already
matching is `skipped`; `--font` is repeatable; the default target is
`Solar2D/App/<book>/assets/fonts` when a book resolves, else `Solar2D/fonts` (script parity, with a
warning). `list` works offline. The current `fetch_google_fonts.sh` URLs are **404 (verified)**; the
catalog pins a source that still serves the **static** files (UTILITIES §1.4).

### 27.4 `kwik psd [new | check]`

```
kwik psd [new] <config.yaml> [--out <scene.psd>] [--layers-dir <dir>]
                    [--size WxH] [--script <path>] [--dry-run] [--json]
kwik psd check <config.yaml> [--json]
```

`check` is native: parse the YAML layer list, validate the schema, resolve the canvas from
`build.settings` orientation (default **1920×1280** / **1280×1920**, not the script's 1920×1080),
and report out-of-bounds layers. `new` runs the Python toolchain (`psd-tools`/`Pillow`/`PyYAML`) on
the embedded `create_layered_psd.py` through the same loader every other pipeline script uses
(§32) — never on a project copy, and never on a single file extracted to a temp path, because the
set imports itself. `--script <path>` overrides. A missing interpreter/dependency is a
diagnosed failure (`doctor` reports it); a Python error is **8**; a bad config is **1**/**3**.

The writer is the **752-line** program from the template (D19). It does `fit_to`, `extend`
(`edge`/`mirror`/`transparent`) and the caption scrim; the 188-line copy this command used to
extract produced a PSD with no overscan and no scrim, and layers are positioned by their
**centre** (`x`/`y`), not their top-left corner.

### 27.5 Errors and flags

SPEC §13's taxonomy, unchanged: **1** usage, **3** conflict (target exists without `--force`),
**4** network/API/checksum, **5** no usable release asset, **8** install/tool failure, **9** not a
project. All three commands take `--dry-run` and `--json`; `--force` where they overwrite;
`kwik install` takes `--yes` for the approval prompt.

---

## 28. Driving the Photoshop exporter (`kwik exporter`)

### 28.1 The panel cannot be called

Kwik Exporter is a **UXP** plugin. UXP gives a plugin a WebSocket *client*, `fetch` and `XHR` —
and no way to listen: hosting an HTTP server needs a C++ hybrid plugin. So the panel can only
ever be a client, and the CLI must initiate.

Making it an HTTP client of the CLI would cost a `network.domains` grant for loopback, a port, a
token, a discovery file, and it would inherit UXP's localhost/ATS behaviour, which is
version-dependent. **A directory costs none of that.** The panel already holds
`localFileSystem: "fullAccess"`, so the CLI writes a command file and the panel answers with a
result file — the mailbox. This is the same move as `kwik interact` (where the Simulator hosts
the endpoint), with the roles chosen by what each side is *physically able* to do.

The wire contract is **`PROTOCOL.md` in `kwik5-exporter`** — the plugin repo owns it, because the
panel is the side with the hard constraint. `test/http/exporter/` here is the readable API
reference for the HTTP layer.

### 28.2 Two layers, one verb catalog

| Layer | Between | Carrier |
|---|---|---|
| **Mailbox** (the transport) | CLI ⇄ panel | `<root>/.kwik/exporter/{outbox,inbox}/<id>.json` and `plugin.json` |
| **HTTP API** (optional) | user/agent/tool ⇄ CLI | `kwik exporter serve` on loopback |

Both speak the same 20 verbs, the same command/result envelope and the same error codes, so a
verb means one thing whichever way it arrives.

**Mailbox.** `kwik exporter …` writes `outbox/cmd-<hex>.json`; the panel polls (~250 ms–1 s),
runs the verb, writes `inbox/cmd-<hex>.result.json` and deletes the command. Writes are
temp-file + rename, so a partial file is never observed. The panel also rewrites a `plugin.json`
heartbeat on every poll: **"the extension is available" means that heartbeat is under 30 s
old**, because the panel does not exist until it is opened (`loadEvent: "use"`).

There is no daemon: any invocation can write a command and wait for its result itself. A
blocking command removes its own command file on timeout, so a late panel cannot replay an
export the user was already told had failed.

**Photoshop is optional.** The panel is the only thing that must be running, and the CLI never
requires Photoshop to be up — it reports it. `kwik exporter launch` starts it (`--path` →
`KWIK_PHOTOSHOP_PATH` → the path remembered in the manifest → platform candidates), reusing the
Simulator's resolution shape — including its write-back rule: only a path **discovery** found is
remembered, because `--path` and the environment variable are per-invocation choices (§8). A
remembered path that no longer exists falls through to the candidates instead of failing the
launch. Under WSL all of this resolves on the Windows side (§12).

### 28.3 Commands

```
kwik exporter status [--json]
kwik exporter verbs  [--json]
kwik exporter ping   [--wait <s>]
kwik exporter run <verb> [--arg k=v ...] [--wait <s>] [--dry-run] [--json]
kwik exporter export <page>... [--images] [--code] [--thumbnails] [--all] [--wait <s>]
kwik exporter publish [--images] [--code] [--thumbnails] [--wait <s>]
kwik exporter code [--skip-scenes] [--wait <s>]
kwik exporter images [--selection-only] [--wait <s>]
kwik exporter result <id> [--json]
kwik exporter open <folder>          (Photoshop Files ▸ Open; a History entry is one)
kwik exporter history                (the History tab)
kwik exporter project open <root>    (Settings ▸ Select Folder)
kwik exporter project show [root|book]
kwik exporter project new <dest> [--orientation <o>] [--book <b>] [--with-sample]
kwik exporter book select <path>     (Solar2D Project ▸ Select Book)
kwik exporter book new <name>        (Settings ▸ New Book)
kwik exporter launch [--path <Photoshop.app>]
kwik exporter serve [--port <n>] [--json]
kwik exporter config                       (the folders the panel will open)
kwik exporter config write [--book <b>] [--psd <path>] [--root <path>]
kwik exporter config clear
                 [--data-dir <PluginData> | --storage <UXP/PluginsStorage>] [--json]
```

The last group is not new capability: it is the panel's own menus, reachable by
the name the panel gives them. Each is a thin alias onto a verb, because someone
who knows the panel should not have to learn verb names before the CLI is usable —
and someone who knows the verbs should not care that these exist. `open` covers a
History entry as well, because an entry *is* a psd folder path.

`run` is the general door: any verb in the catalog with `--arg k=v`, so a new panel capability
needs no CLI release. `--arg k=v` sends a string; `--arg k:=<json>` sends a parsed value, which
is the only way to express the booleans and arrays the verbs take — the catalog types each
argument, so using `=` for a non-string warns instead of passing silently. The named subcommands are the ones worth typing: `export`/`publish`/
`code`/`images` are `export.selections`, `export.code` and `export.images` with their arguments
filled in. `run` checks the catalog's own required arguments before writing anything, so a
missing `--arg` is a usage error here rather than a plugin rejection later.

`--wait 0` is **fire-and-forget**: the command is written with a real horizon and the
command returns at once, so the panel does not have to be open yet; `kwik exporter result
<id>` reads the answer later. Every other value blocks. A supplied-but-invalid `--wait` is a
usage error rather than a silent fallback to the default.

`export` needs page names **or** `--all`, and at least one of `--images`/`--code`/
`--thumbnails`: the CLI does not guess what a Publish click meant, because the panel's own popup
does not default either. `--all` is how a client reaches psd files it was never told about —
the panel publishes every selection it holds.

`status` reports the three independent prerequisites **separately** — Photoshop up, panel
polling, mailbox depth — because collapsing them into one boolean is what makes "it did not
work" unhelpful. `--json` is the machine-readable form of the same document.

`serve` runs the HTTP API. Its events (`listen`, `request`, `enqueue`, `answered`, `stopped`)
are printed by Lua, since the Go host owns the server but Lua owns the CLI's output; `--json`
emits them as NDJSON.

### 28.3.1 `config` — the file that breaks the chicken-and-egg

Everything above needs the panel to be loaded **and** polling. On a fresh Photoshop that is
circular: the panel opens on whatever folder its own picker last held, and a script cannot click
a picker. The panel therefore reads `kwik.json` from its own UXP data folder at startup (and
watches it every 2 s), and `config write` puts the file there before Photoshop is ever started:

```
kwik exporter config write           # this project → every panel folder found
# start Photoshop, open Window ▸ Extensions ▸ Kwik Exporter
```

The file (schema owner: `kwik5-exporter/src/exporter/protocol.ts`, `parseConfig`) is
`{version, updatedAt, root, psdFolder, book, bookFolder}`. **`root` is the only required field** —
the panel derives the two folders from it — and a path must be absolute, because UXP would
resolve a relative one against Photoshop's working directory. `config write` records what the
project can answer (`--book`, then the manifest, then `env.book` in `main.lua`, then the only
book on disk) and leaves a folder empty rather than guessing it.

The folder cannot be computed, only found: UXP stores plugin data at
`<PluginsStorage>/<HOST>/<app version>/<channel>/<plugin id>/PluginData`, keyed by Photoshop
version and install channel (`External` = Creative Cloud, `Developer` = UDT, `Internal` = Adobe's
own). A machine can carry several, so the CLI searches and writes **every** one that exists —
whichever Photoshop the user starts, the panel sees the file. `--storage` replaces the search
root (an unusual install; also how the specs stay off the real tree), `--data-dir` names the
`PluginData` folder outright, and a tree with no version at all is exit 12 with the hint to open
the panel once, because guessing a version would only hide that.

Two properties worth stating, because they are the difference between a handshake and a
foot-gun:

* **an explicit write wins where it can derive a value, and narrowing is refused** — a field the
  project cannot answer keeps whatever the panel recorded, and a key an outside writer added is
  carried through (the panel preserves unknown keys, so the CLI must too);
* **`--storage`/`--data-dir` replace the search rather than extending it**, so a mistyped path
  cannot make the command write into the user's real Photoshop storage.

### 28.4 Exit codes

SPEC §13, extended:

| Outcome | Exit |
|---|---|
| `status:"done"` | 0 |
| the panel rejected or failed the verb | 3 |
| the panel is not polling, or did not answer in `--wait` | 12 |
| Photoshop not found | 11 |
| no panel data folder to write `kwik.json` into | 12 |
| `config write` outside a kwik project | 9 |
| a protocol mismatch between panel and CLI | 12, with the update hint |

`require_panel` refuses **before** writing a command, so a refusal never leaves work in the
mailbox for a panel that turns up later. It checks the protocol first: a mismatch is reported as
a mismatch rather than as a vague "not connected".

### 28.5 Host primitives (Go → Lua)

| Lua | Behaviour |
|---|---|
| `kwik.exporter.paths(root)` | the mailbox layout, so the two sides cannot drift |
| `kwik.exporter.heartbeat(root)` | `plugin.json` plus derived `fresh` / `age_s`; `nil, err` when absent |
| `kwik.exporter.queue(root)` | `{outbox, inbox, stale, ids}` counts for `status` |
| `kwik.exporter.run(root, verb, args, timeout_s)` | write, wait, consume; a timeout is a **result**, not an error |
| `kwik.exporter.take_result(root, id)` | read-and-reap a result for a fire-and-forget command |
| `kwik.exporter.sweep(root)` | drop past-deadline commands and long-unread results |
| `kwik.exporter.serve_start/serve_wait/serve_stop` | the HTTP API; `serve_wait` drains events, so the HTTP goroutine never calls into Lua |
| `kwik.photoshop_candidates()` | platform defaults, newest first |
| `kwik.app_running(name)` | `pgrep` / `tasklist` |

### 28.6 Tests

* `host/exporter_test.go` — the mailbox round trip, the timeout-and-cancel rule, heartbeat
  freshness (including an unparsable stamp, which must not read as fresh), the sweep, and the
  HTTP API including `409 no_plugin` failing fast.
* `test/internal/exporter/` — the CLI surface offline: the wire layout and the command
  envelope asserted against literals (not against `paths()`, which would follow a rename and
  leave the real panel broken), status with no panel, a stale heartbeat, the queue counts, the
  catalog's argument metadata, the usage errors, the export argument rules, the
  protocol-mismatch hint, and — with a panel played by a shell loop in a separate process —
  the blocking round trip, a rejected verb (exit 3), a timeout that cancels its own command,
  and fire-and-forget plus `result`.

A test plays the panel with plain file I/O, which is exactly what the contract specifies, so a
passing test means the CLI speaks the documented protocol rather than speaking to one stub.

---

## 29. `kwik icon` — icon PSDs and every icon image

The detailed design is **`docs/ICONS.md`**; this section is the contract. Ports (and completes) the
template's `Photoshop/icon/` sample set plus the target matrix in
`kwik5-document/content/get_started/app_icon_launch_splash.md`.

**Status: implemented (2026-10-04), ROADMAP Phase 8.1–8.6.** Commands `lua/commands/icon.lua`,
catalog/plan/manifest `lua/lib/icons.lua`, install table `lua/lib/icon_install.lua`, bundled renderer
`share/create_icons.py`, host field `kwik.image.info(...).alpha`. Tests: `test/go/icons_test.go`,
`test/internal/icon/`.

### 29.1 Decision changes

| # | decision |
|---|---|
| **D-M** | The generated PSD is the **source of truth**, addressed by **reserved layer names**: `background`, `icon` (required), `foreground` (Android ≥26), `splash`; `_`-prefixed and hidden layers are ignored (guides). A missing `icon` layer is a diagnosed failure (**3**), never an empty image. |
| **D-N** | The **size catalog lives in Lua** (`lua/lib/icons.lua`), which writes a frozen manifest `<out>/icons.json`; the bundled Python only composites the layer roles at the sizes the manifest names. This is D-K applied a second time: still a wrapped tool, still no new host surface. |
| **D-O** | Deploying into `Solar2D/` is a separate idempotent **`install`** verb, not a flag on `new`. |

### 29.2 Surface

```
kwik icon [list] [--json]
kwik icon new <source> [--out <dir>] [--target <t>[,…]] [--fit contain|cover|stretch|none]
             [--padding <pct>] [--background <#rrggbb|none|<image>>]
             [--mask none|rounded|squircle|circle] [--radius <pct>]
             [--foreground <image>] [--splash <image>] [--splash-scale <pct>]
             [--adaptive-background color|image] [--ios-opaque|--no-ios-opaque]
             [--no-psd|--psd-only] [--force] [--dry-run] [--json] [--project <path>]
kwik icon render <dir|psd> [--out <dir>] [--target <t>[,…]] [--force] [--dry-run] [--json]
kwik icon check <dir> [--json]
kwik icon install <dir> [--project <path>] [--force] [--dry-run] [--json]
```

A bare `kwik icon` lists the catalog (the house rule for a bare noun). `new` needs a positional
source (`png`/`jpg`/`webp`/`psd`); `render`/`check`/`install` need a directory, `render` also takes a
`.psd` whose folder supplies the manifest.

### 29.3 Targets

| target | files |
|---|---|
| `ios` | `Icon-{40,58,76,80,87,120,152,167,180,1024}.png` + `Contents.json`; **all opaque** |
| `android` | `mipmap-{mdpi,hdpi,xhdpi,xxhdpi,xxxhdpi}/ic_launcher.png` 48/72/96/144/192; `ic_launcher_foreground.png` 108/162/216/324/432 (content pre-scaled into the **66/108** safe zone); `mipmap-anydpi-v26/ic_launcher.xml`; `values/values.xml` **or** `ic_launcher_background.png` |
| `launch` | `Launch.png` 512, `Launch@2x.png` 1024, `Launch@3x.png` 1536 |
| `splash` | `mySplashScreen.png` 1536×1536 |
| `desktop` | `desktop_icon-assets/icon_{16,32,48,64,128,256,512,1024}.png`, `icon.iconset/` (the ten `iconutil` names), `Icon-osx.icns`, `Icon-win32.ico` (16/32/48/64/128/256), `mac_icon.command`, `win_icon.bat` |
| `store` | `AppStore-1024.png`, `PlayStore-512.png`, `play-feature-1024x500.png` (opt-in, not in the default set) |

Default `--target` = `ios,android,launch,splash,desktop`; `--target all` is that; `store` is only
generated when named.

### 29.4 `new`

1. Validate the source (readable; short side ≥ 512, warn < 1024); a PSD source is composited by
   `psd_tools`. An **adopted** PSD (`new --source existing.psd`) whose layers are not the reserved
   names maps its full-canvas/first visible layer to `icon` and warns per unmapped layer (Q37).
2. Build the plan (§29.6) and print it; `--dry-run` stops here.
3. Write `<out>/icons.json` — the frozen plan: source, options, masters, and one `outputs[]` entry
   per file (`path`, `width`, `height`, `role`, `flatten`, `safeZone`, `alpha`).
4. Run the bundled `share/create_icons.py new` (via `kwik.resource.read`, like §27.4) to write the
   masters and every image; `--no-psd` skips the masters, `--psd-only` skips the images.
5. Verify natively: every planned path exists, every size matches, every `ios` file is opaque. A
   mismatch is **10** (a CLI bug), never a success message.

Reserved layers written into `icon.psd` (1024×1024): `background` (when the background is not
transparent), `icon`, `foreground`/`splash` (when given), and a hidden `_guides` group (66/108 rect,
72 dp circle, bleed). Options: `--fit` (default `contain`), `--padding` (default **10 %**),
`--mask` applied per output **never to the master** (iOS and the adaptive foreground are masked by
the OS), `--radius` (default 22.5 %), `--ios-opaque` default **on** (flatten onto the background, or
white, and strip alpha, with a warning naming the file).

### 29.5 `render`, `check`, `install`

* **`render`** re-reads `icons.json`, opens the named masters, composites the recorded roles, and
  rewrites exactly the planned outputs — same paths, sizes, masks, alpha policy. It never re-places
  the source. This is the refine loop: edit the PSD, `render`, `install`. No manifest → **3**;
  missing master or missing `icon` layer → **3**; toolchain → **8**.
* **`check`** is **native** (no Python) and validates the tree against its manifest: `missing`,
  `size`, `alpha`, `manifest`, `master`, `binary` (warn off darwin) findings; any finding → **3**,
  else **0**. `--json` → `{dir, ok, files[], findings[], counts}`.
* **`install`** copies per target into `Solar2D/` (`Images.xcassets/AppIcon.appiconset`,
  `AndroidResources/res/…`, `mySplashScreen.png`, `Launch*.png`, `Icon-osx.icns`,
  `Icon-win32.ico`). Identical files are `skipped`; differing ones are listed and **3** without
  `--force`. `values.xml` is patched **only** at the `ic_launcher_background` colour; everything
  else is preserved. Not a project → **9**.

### 29.6 Host additions

One field, **implemented**: `kwik.image.info(path)` returns **`alpha` (bool)** so the App Store
alpha rule is checked natively (shared pixel walk with `colours`; `colours=false` still reports it). Everything else reuses `kwik.resource.read`, `kwik.fs.*` and `shell.run`. No new Go file,
no new dependency, no new embedded binary.

### 29.7 Errors and flags

SPEC §13 unchanged: **1** usage, **3** conflict/finding, **8** Python/`psd_tools`/`Pillow`/`iconutil`
failure, **9** not a project, **10** post-generation verification mismatch. All four verbs take
`--json`; `new`/`render`/`install` take `--dry-run` and `--force`; `--project` is the usual path
override. `doctor`'s Python line names `kwik icon` too, and adds `iconutil` (darwin) as a warn.

---

## 30. The optional toolchain (`kwik doctor`, `kwik setup`)

Four tools sit outside the backend and outside a book build. None of them is a prerequisite, and
none is on the path to a finished book — but each is needed by *some* command, so both commands
name them instead of letting a command fail later. This section is the contract; the site-facing
wording is `kwik5-siteground/docs/guides/01-install.md` § "The toolchain `kwik setup` asks about",
and the rules are `media-requirements.md` REX.3c (the rule) and REX.3a (the boundary it must not
cross).

**Status: implemented (2026-11-24).** Command `lua/commands/setup.lua`, catalog + probes + install
plans in `lua/lib/toolchain.lua`, `kwik doctor` extended in place, `shell.which_path` added.
Tests: `test/go/toolchain_test.go` (pinned catalog, plans, block text), `test/internal/setup/`.

### 30.1 Decision changes

| # | decision |
|---|---|
| **D-P** | **A present-but-wrong tool is not ✓.** `ffmpeg -encoders` decides whether `ogv` is available (RVC.3b), so an `ffmpeg` without a theora encoder is reported as *wrong*, with the reason — never as "ffmpeg ✓". Doctor probes, it does not assume. |
| **D-Q** | **Setup never escalates privileges** (REX.3a applied to the toolchain). An "install it now" answer exists only where the install needs no privileges — Homebrew, `winget`, and Python into `~/.kwik/venv`. Where it would need root (`apt`, `dnf`, `pacman`) the exact block is **printed** and the run stops there: no menu entry executes it, no password is asked, nothing is piped to a shell, and the check is not retried. |
| **D-R** | **`~/.kwik/venv` is the only Python kwik installs into.** Never `pip --user`, never the system interpreter; `doctor` prefers the venv over `PATH` and says which one it used. |
| **D-S** | **A missing tool is always skippable.** No tool here is needed to build, render or run a book, so `skip` is a first-class answer even on a locked-down machine. That asymmetry with a missing *model weight* (which fails a locked-down setup, REX.3b) is deliberate. |

### 30.2 The catalog

`lua/lib/toolchain.lua` `M.TOOLS`, in this order — doctor prints it in this order and setup asks in
this order.

| tool | what it gates | probe | without it |
|---|---|---|---|
| **ffmpeg** | `kwik record`, `ogv` output | `command -v ffmpeg`, `ffmpeg -version`, **`ffmpeg -encoders`** for `theora` | `record` exits 3 with the frames kept; `ogv` refuses |
| **ffprobe** | durations in the `kwik asset` HTML report | `command -v ffprobe`, `ffprobe -version` | the report omits durations, with a warning |
| **python3** + `psd-tools pillow pyyaml numpy` | `kwik psd new`, `kwik icon` | `~/.kwik/venv/bin/python3` (**preferred**), else `python3`/`python` on `PATH`; `<interp> --version`; one `-c "import <module>"` per package | both exit **8** with the pip line to run |
| **iconutil** (macOS only) | the `.icns` half of `kwik icon` | `command -v iconutil` | the iconset is kept and the `.icns` is skipped |

A probe entry is `{ id, status, reason, path, version, source, theora, missing_packages, gates }`
with **`status` ∈ `ok` | `missing` | `wrong`**. `wrong` is what REX.3c is about, and its `reason`
says why: `no-theora`, `no-packages`, or `no-run` (on `PATH` but did not run). Python also reports
`source = "venv" | "path"`, which is the "say which interpreter you used" half of D-R.

### 30.3 `kwik doctor` (read-only)

Doctor installs nothing. Each tool is one check row, printed beside the command it gates
(`gates:` is a note), and a warn rather than a fail: no tool here is a prerequisite, so the exit
code stays reserved for things that really fail (`git`, the Simulator, the project, the release).
The `python3` row keeps its name, and `ffmpeg`, `ffprobe`, `iconutil` are added to it — one block,
extended, not a second parallel one.

`--json` carries them twice, both additive to the existing document:

* `checks[]` — the usual `{name, status, message, notes}`, one per tool;
* `tools[]` — `toolchain.report(...)`: the precise `{id, status, reason, path, version, source,
  theora, missing_packages, gates}`, where `status` is `ok`/`missing`/`wrong` and not doctor's
  warn. `ok = false` and `failures` are unchanged, so a theora-less ffmpeg does not turn a
  healthy install into exit 2.

### 30.4 `kwik setup`

```
kwik setup [--tools=install|print|skip] [--print-install] [--json]
```

`ask` is the default. It probes, reports what is fine, and asks about each tool that is not — one
question per tool, the site's wording:

```
  ffmpeg is not installed — `kwik record` and `ogv` output need it.

  ▸ 1  install it now    brew install ffmpeg-full          (no sudo)
    2  print the command, I'll run it
    3  skip — record and ogv stay unavailable; everything else works
```

* **`install it now` exists only for an executable plan.** `M.install(id, platform, …)` returns
  `kind = "exec"` (`steps` may run) or `kind = "print"` (`steps` is empty and nothing runs):
  `brew install ffmpeg-full` (darwin), `winget install Gyan.FFmpeg` (windows), and
  `python3 -m venv ~/.kwik/venv && ~/.kwik/venv/bin/pip install psd-tools pillow pyyaml numpy`.
  Linux, and darwin/windows without their manager, are print-only.
* **The root block is printed, not run** (REX.3a), exactly:

  ```
  ffmpeg is not installed, and installing it here needs root.
  Run this, then `kwik doctor` will see it:

      sudo apt install ffmpeg
  ```

  The manager is the one on `PATH` (`apt-get` → `sudo apt install ffmpeg`, `dnf`, `pacman`).
  `toolchain.block()` is the single source of that text and `test/go/toolchain_test.go` pins it
  byte for byte — the block that is printed is the block we test.
* **`skip`** installs nothing, says what degrades (the catalog's `skip` line), and the command
  that needs the tool fails exactly as documented. Nothing else changes.
* **`--print-install`** is `--tools=print`: every block, nothing run, exit 0. Combined with
  `--tools=install` it is a usage error (**1**) rather than a silent choice.
* **`KWIK_NO_DOWNLOADS=1` means `skip`**, whatever the flag said (`--tools=install` is downgraded
  with a warning). A machine that cannot answer (`stdin` at EOF) skips too.
* **One question per install, not per tool.** ffprobe ships with ffmpeg and the Python packages
  come with the venv, so an identical command is asked once; the other tool is reported `covered`.
* `--json` returns `{mode, platform, venv, present[], tools[], installed, printed, skipped, failed,
  covered, exit}`: `present` holds the ids that needed no question, `tools[]` the ones that did.
  Each record is `{id, status, reason, action, command, kind, path, version, block?}`, and `block` is
  the printed text (so `--json` keeps stdout to the document alone).

Exit codes (§13): **0** done (including "everything was skipped"), **1** usage — and
`--tools=install` on a machine whose installs all need root, which prints the block instead of
running it, the same "printed, nothing run" answer `setup --docker` gives (REX.3a) — **8** when an
install step failed (the failing step and its output are printed; the tool stays missing).

**Scope note.** This section is the toolchain half of `setup` only. The backend half (Guaardvark /
ComfyUI, `--native`/`--docker`, the weight menu, `--cloud-only`, `--remove`) is specified in
`media-requirements.md` REX.3–REX.6 and is **not built**: `kwik setup` with no backend flags asks
about these four tools and nothing else, and `--tools`/`--print-install` are the only flags it
takes until that lands.

### 30.5 Host additions

None. The probes reuse `kwik.exec` and the file system; the one library change is
`lib.shell.which_path(name)` (the path, not just a boolean) so doctor can name the interpreter and
the plans can quote the binary they run.

### 30.6 Tests

`test/go/toolchain_test.go` — pinned: the catalog and its order; the venv path; a theora-less
ffmpeg as `wrong`/`no-theora`; python packages as `wrong`/`no-packages` with the missing names;
iconutil only on darwin; the seven platform plans (exec vs print, and that a print-only plan has no
steps); the root block's exact text; the print-only menu has no "install it now"; the venv command
never touches the system interpreter; and, at the command level, `--print-install`, the linux
`--tools=install` exit 1 with nothing executed, brew actually run when it may be, exit 8 on a
failed step, `KWIK_NO_DOWNLOADS=1`, and the `--json` document. `test/internal/setup/` covers the
command surface through the real dispatcher. The apt/winget branches are driven on any host through
`KWIK_TEST_TOOLCHAIN_PLATFORM` (the same pattern as `KWIK_TEST_RELEASE_API`).

## 31. The book's seal (`kwik provenance`, `kwik verify`)

Status: **implemented, local only** (2026-11-25) — `lua/lib/seal.lua`,
`lua/commands/provenance.lua`, `lua/commands/verify.lua`, `host/crypto.go`,
`host/hashtree.go`, `test/internal/provenance/`. The cloud half (`attest`, `anchor`) is
**refused with exit 1 and a next command**, not stubbed.

Design: `kwik5-siteground/docs/provenance-plan.md` (phases R0–R5) and
`docs/guides/08-provenance.md`. Vocabulary: the file is a **provenance document**, each
signature is an **attestation**, and *seal* is what we call the result. Never "receipt" —
that asserts a transaction between two parties, collides with 領収書, and the local
signature has no counterparty.

### 31.1 The three local verbs

| verb | does |
|---|---|
| `build [<dir>] [--out <file>] [--include <glob>] [--exclude <glob>] [--no-sign] [--json]` | hash the tree, write `<dir>/book.provenance.json`, sign with the device key |
| `verify <file> [--dir <root>] [--no-files] [--json]` (also `kwik verify <file>`) | re-hash what is on disk, check the signature, report per artifact |
| `link` / `unlink` `[<dir>]` | add or remove `holder` — a **public key**, never a name — and re-sign |
| `attest` `[<dir>] [--endpoint] [--key] [--json]` | POST the *subject* payload to `/v1/attest`, write `book.provenance.cloud.json`, record it in the local document's `attests`, re-sign (§31.8) |
| `anchor` `[<dir>] [--endpoint] [--key]` | submit the one 32-byte leaf to `/v1/anchors/leaf`; the only bytes that ever leave |
| `colophon` `[<dir>] --name <credit> [--title] [--imprint] [--edition]` | write `page/colophon.{json,txt}` and journal it as an `assembly` artifact — opt-in, because it prints a name into the book (§31.9) |

### 31.2 The document

```json
{ "v": 1, "book_id": "bk_…", "issued_at": "…", "issuer": "kwik",
  "pipeline": { "kwik": "0.10.0" },
  "scope": { "exclude": ["..."] },
  "artifacts": [ { "role": "Solar2D/main.lua", "sha256": "…", "bytes": 12, "source": "assembly" } ],
  "seal": { "alg": "ed25519", "kid": "local-…", "pub": "…", "sig": "…" } }
```

- **`seal.pub` travels inside the document.** That is why a seal verifies on another machine with
  no key store, no account and no network; `kid` is derived from the public key, so a new machine
  is a new kid and old documents still verify.
- **`scope`** records what the seal does *not* cover. A document that silently skipped files would
  be weaker than none; the count is only meaningful beside the patterns.
- **`book_id`** is deterministic: `sha256` over the `role:sha256` lines in role order, truncated.
  Re-sealing the same bytes yields the same id, so an anchor stays meaningful.
- **Never** a manuscript, prompt, scene text, cast name, email or wallet: only hashes, roles,
  versions, a timestamp and (opt-in) a public key.

### 31.3 What is signed

The **canonical form** (`kwik.json_canonical`, RFC 8785 subset) of the document *without* `seal`
and `anchor`. Not the file bytes: a seal that has been pretty-printed by an editor must still
verify, and the same canonical bytes must be reproducible in another language.

### 31.4 The device key

`<support dir>/keys/device.json`, mode 0600, created on first `build`, never uploaded. No
passphrase and no keychain: the threat model is "did this book change after it was built", not
"who stole the laptop". There is no revocation story, because there is no authority — a self-signed
document says so on every verify (`issuer kwik`).

### 31.5 Two limits worth knowing

- **Not reproducible-by-rebuild.** The document says where the bytes came from; it does not promise
  a second build produces identical bytes (PSDs carry timestamps).
- **A seal is not authorship.** `verify` prints that sentence on purpose: the hash is evidence about
  production, not ownership.

### 31.6 Exit codes

`0` verified · `1` usage or an unbuilt verb · `4` `--anchor` (the daily manifest is the cloud's,
phase R4) · `11` verification found a problem (a hash differs, a file is missing, the signature is
invalid, or the document was edited after sealing). §13 carries `11`.

### 31.8 The two documents, and why the order matters

`attest` sends the *subject payload* (`lib/seal.lua` `subject_payload`: the document without `seal`,
`anchor` **and** `attests`), because `attests` is derived state added after the cloud answers —
including it would make the binding circular. The cloud signs a document carrying
`subject.doc_sha256` = the digest of exactly that payload; the CLI checks it before writing, adds
`attests = [{doc_sha256 = <digest of the cloud document>}]` to the local document and re-signs.
`kwik verify` then checks both directions: the cloud's subject must be this document, and every
render row the cloud signed must appear here with `source = "render"` and the same digest.

Two algorithms, both required: the local issuer signs **Ed25519** (Go), the cloud signs **ES256**
(WebCrypto, raw `r‖s` — not DER). `verify_seal` dispatches on `seal.alg` and refuses an unknown one.

### 31.9 Anchors

`anchor` submits `sha256("kwik-provenance/v1" ‖ canonical payload)` — one leaf, 32 bytes, and the only
thing that leaves the machine. `verify --anchor --base-url <deployment>` fetches
`/.well-known/kwik-anchors/<day>.json` for the document's issue day, the two days before it and the
seven after (a leaf submitted today lands in the *next* nightly manifest, and a book sealed just
before midnight can land in the previous one), **recomputes** the RFC 6962 root from the manifest's own
`leaves`, and compares it to the manifest's `root` before looking for this leaf. Exit `0` when found,
`4` when no fetched day contains it — never `0` for a timestamp that could not be checked, and a
manifest whose root does not recompute is a verification failure (`11`: "do not trust that day").

The manifest is built by the cloud's own cron and written through its bucket binding
(`api/src/anchor.ts`); `ots` remains the only external step, and it is the timestamp rather than the
manifest.

### 31.7 The registry constraint that shaped the host surface

A Lua walk that called three host primitives per file overflowed gopher-lua's registry at about
2,700 files — an ordinary size for a book with page assets — and the same happened to a Lua loop
building the `book_id` over that many artifacts. So `kwik.fs.hash_tree`, the `key` it returns and
`kwik.crypto.tree_key` exist: the traversal and the identity computation are one host pass each,
and the Lua side keeps only policy (which patterns, what `scope` records, how the document is
assembled and signed). `--include 'dir/**'` is the one glob form a seal needs.

---

## 32. `kwik script` — the embedded script set (D19)

`kwik` ships the book pipeline. The 24 `.py` programs and the 23 `.lua` templates live in
`share/scripts/` inside the binary, indexed by `share/scripts/manifest.json`, and **a project
contains none of them**: the template ships no `Scripts/`, and `kwik` never looks for one. A project
is data — `book.yaml` at the root, `Photoshop/`, `Solar2D/`, `UXP/`, `BookServer/` — and every
executable comes from the CLI.

```
kwik script list  [--json]                     the set, with digests and requires:
kwik script which <name> [--script <path>]     where a name resolves, and why
kwik script run   [--project <dir>] [--script <path>] [--dry-run] [--json] <name> [args…]
kwik script diff  <name> [--script <path>]     embedded vs a working copy
```

### 32.1 How a run works

1. **Read the manifest** (`share/scripts/manifest.json`, generated by
   `tools/gen_scripts_manifest.py —check` verifies it).
2. **Verify every digest first.** All files are read out of the bundle and compared with the
   manifest *before* anything is written or executed; a mismatch is **10**, naming the file, the
   expected digest and the actual one. A set that does not match its index is a packaging bug, not a
   book bug, and it must not run.
3. **Materialise the set** into one temporary directory
   (`$TMPDIR/kwik-scripts-<time>-<cpu>-<n>`, unique per process so two parallel runs cannot see each
   other), because the set imports itself: `video_stories` imports `chroma_key`,
   `create_layered_psd` and `fountain2pages`; `render_layered` imports `render_pages`.
4. **Check the packages**: every distribution in the entry's `requires:` must import in the
   interpreter that will run it. Missing ones are **8** with the `pip install` line for the venv —
   never a traceback (`psd-tools`, `pillow`, `pyyaml`, `numpy` are the four).
5. **Run** `<venv>/bin/python3 <temp>/<file> <args…>` with `PYTHONPATH=<temp>` and `cwd=<project>`,
   so `book.yaml`, `book.fountain`, `Photoshop/` and `Solar2D/` resolve from the book. The temp
   directory is removed afterwards, including on failure.

The interpreter is `~/.kwik/venv`'s when it exists and `python3` on `PATH` otherwise (§30, REX.3c);
`kwik doctor` reports the same choice. The system Python is never modified.

### 32.2 The flag/name split

**Everything after `<name>` is the script's, verbatim** — flags included — so a pipeline tool keeps
its own `--check`, `--project` and `--json`:

```
kwik script run chroma_key key clip.mp4 --color '#00B140'
kwik script run create_layered_psd --check page.layers.yaml
```

CLI flags therefore go before the name. `list`, `which` and `diff` run nothing and accept them on
either side.

`Scripts/` in the template held 26 `.py`; 24 ship. The other two are reduced copies of the same PSD
writer — `create_layered_psd_simple.py` (90 lines) and `create_scene_psd.py` (188 lines, the "older,
standalone scene tool" per the template's `docs/PIPELINE.md`) — and neither ships. Only
`create_layered_psd.py` (752 lines) writes a PSD: it is the one that does `fit_to`, `extend` and the
caption scrim, and a set with two writers is how every book silently lost its overscan
(docs/script-coverage.md §6.1, D19: one copy, never two).

### 32.3 Templates are not runnable

An entry with `kind: "template"` (the 23 `.lua`: `background`, `create_btree_scene`,
`btree_templates/*`, the eight `kwikEditor*` scaffolding files) is a file to materialise into a
project, not a program: `kwik script run background` is **1** with that reason. `list` marks them
`tpl`.

### 32.4 What it replaces

`kwik psd new` is a wrapper over `kwik script run create_layered_psd` (§27.4). The other wrappers
arrive with the commands they belong to — `kwik build` (D18), `kwik render --local` (D14),
`kwik cloud tts` (D15) — and all of them use this one path, so there is exactly one way a script is
found, verified and run.

`--script <path>` remains the developer escape hatch: the file is run where it lives, with its own
directory on `PYTHONPATH`, and `kwik doctor` reports that an override is in use. `kwik script diff
<name> --script <path>` compares that file with the embedded digest.

### 32.5 Exit codes

| code | meaning |
| --- | --- |
| 0 | the script ran and returned 0 |
| 1 | usage: unknown verb, unknown name, or a template asked to run |
| 3 | `--project` / `--script` names something unreadable |
| 8 | no interpreter, a missing package, or the script itself failed (its own exit code is printed) |
| 10 | the embedded set does not match its manifest — a CLI packaging bug |
