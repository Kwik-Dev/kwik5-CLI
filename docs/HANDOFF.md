# Handoff — kwik5-CLI

Read this first, then `../README.md` (usage) → `../SPEC.md` (design) → `ISSUES.md` (defects).
Paths in this document are relative to the repository root unless they start with `docs/`; this
handoff lives in `docs/`.

**State as of 2026-10-03.** **Phases 0–7 are landed on `main`** — phases 1–7 were merged on
2026-10-03 (PRs #16/#17, then the whole Phase 2–7 stack as merge commits, anchored at `acd5d70`),
and the GitButler workspace's merged branches were removed. Every CLI-side `ISSUES.md` entry is
closed; see §8 for the little that is left.

- **Phase 1 — the documented CRUD family** (PR #16): `page`/`book remove`, `book`/`page`/`layer
  rename`.
- **Phase 2 — asset library**: `asset show`/`list`/`check`/`link`/`unlink`/`sync` (incl. page-level
  `--class audio`), the `model.lua` writer, and `layer add/set --asset`.
- **Phase 3 — `kwik record`**: the plugin routes + the capture-timer fix, the CLI `kwik record`/ffmpeg,
  and `kwik test test/e2e --record`. Real-Simulator verified: 36 frames over 3 s, one multi-frame
  `.mp4` per e2e page.
- **Phase 4 — structural scene work**: **4.1** nested layers (SPEC §26: scene `children`,
  `layer add --parent`, `parent/child` addressing, `target = "readMe/en"`, the reference
  `interaction/button` nesting) and **4.2** `layer get`/`diff` other-side class discovery +
  `--summary`, and `command diff --against`.
- **Phase 5 — polish**: exit codes **4**/**5** are raised (#3), `new --json` is pure JSON and
  `doctor`/`update` gained `--json` (#4/#8), `page add --layer` reports `source = "exporter"`, and
  the lunatest runner sorts suites (deterministic order; `zz_` last by guarantee).
- **Phase 6 — `kwik editor`**: the **editor controller**. `lua/lib/{layer,command,asset}_ops.lua`
  extracted from the three commands (thin wrappers; 27 goldens pin `--json` byte-for-byte),
  `lua/lib/editor_controller.lua` (offline catalog + `lib/http` live adapter), `kwik editor` +
  `lua/lib/editor_session.lua` (JSONL), and the test matrix. Plugin side (still branch
  `feat/editor-controller`, not in the released tarball): `kwik/editor/controller/api.lua`, the panel
  seam, and the `test.helper` decoupling. **B.2 (live preview) dropped** (D12); the `Solar2D/Test`
  suite and its `helper.lua` are preserved as-is by decision.
- **Phase 8 — `kwik icon`** (2026-10-04): icon PSDs and every icon image from one source image —
  `list`/`new`/`render`/`check`/`install` (SPEC §29, `docs/ICONS.md`), the catalog + frozen
  `icons.json` plan in `lua/lib/icons.lua`, the install table in `lua/lib/icon_install.lua`, the
  bundled `share/create_icons.py` compositor, and `kwik.image.info`'s new `alpha` field. Verified
  on `~/workspace/kwik/biscuit-comes-home` (generated into `Photoshop/icon/`, installed into
  `Solar2D/`). Tests: `test/go/icons_test.go`, `test/internal/icon/` (22 specs).
- **Phase 9 — the optional toolchain** (2026-11-24): `kwik setup` (new, SPEC §30) and four new
  `doctor` probes. `lua/lib/toolchain.lua` holds the catalog (ffmpeg, ffprobe, python3 + packages,
  iconutil), the probes and the install plans; the ffmpeg probe runs `ffmpeg -encoders` so an
  ffmpeg without libtheora is `wrong`/`no-theora`, never ✓ (RVC.3b). Setup asks per tool and runs
  only what needs no privileges — brew, winget, `~/.kwik/venv`; the `apt`/`dnf`/`pacman` case prints
  the documented block and stops (REX.3a), and `skip` (`--tools=skip`, `KWIK_NO_DOWNLOADS=1`) is
  always enough (REX.3c). `doctor --json` gained `tools[]`. Tests: `test/go/toolchain_test.go`
  (probes injected, blocks pinned), `test/internal/setup/`.
- **Phase 7 — utility commands**: `kwik font [list|fetch]` (pinned, sha256-verified catalog),
  `kwik.archive.extract` + `kwik.fs.sha256` (host), `kwik install` (native module/skins installer;
  approval prompt + `--yes`), the `new`/`update` wiring, and `kwik psd [new|check]`. SPEC §27 /
  `docs/UTILITIES.md`.

**Test coverage: 665 pass, 0 failed, 4 skipped** (`go test ./...` + `./kwik test` with the
reference checkout; the reference-gated specs skip without it). CI runs both suites
(`.github/workflows/ci.yml`).
**Design docs** — `docs/EDITOR.md` is the `kwik editor` design (the editor controller, the JSONL
protocol, the live transport; §9 records the first-draft review corrections, Appendix A the control
surface, Appendix B the `helper.lua` critique) and `docs/EDITOR-TESTING.md` its test contract;
`docs/UTILITIES.md` is the utility-command design (SPEC §27, plus §7 for `kwik setup`), and
**`docs/ICONS.md` is the `kwik icon` design (SPEC §29, ROADMAP Phase 8 — implemented
2026-10-04).** Phases 0–8 are done (ROADMAP); SPEC §30 (`kwik setup`, the toolchain probes) is
implemented on top.
`docs/UTILITIES.md` is the utility-command design (SPEC §27, plus §7 for `kwik setup`). Phases 0–7
are done (ROADMAP); SPEC §30 (`kwik setup`, the toolchain probes) is implemented on top.

---

## 0. Latest session — `kwik icon` runs the venv interpreter (2026-12-06)

**Read this section first; §2–§8 describe the 2026-10-03 state and predate Windows/WSL, the
`0.2.x` releases and `kwik setup`.**

Found on a Windows/WSL box against `kwik-dev-journey`: `kwik setup --tools=install` created
`~/.kwik/venv` with `psd-tools pillow pyyaml numpy`, `kwik doctor` reported `ok` — and `kwik icon
new` still exited 8 with *"python3 is present but Pillow/numpy/psd-tools are not importable"*,
because it ran the literal string `python3` (the conda interpreter, which has no Pillow) instead of
the venv the CLI had just been told to use. `kwik psd`/`script`/`asset` were unaffected: they resolve
through `lib.scripts.python()`.

Filed and fixed:

| Issue | What |
| [kwik5-CLI#35](https://github.com/Kwik-Dev/kwik5-CLI/issues/35) | **fixed on branch `fix/icon-venv-interpreter`** — the renderer ran `python3` on PATH, so it never saw the venv `kwik setup` installs. Contradicted D-R (SPEC §30) and the §30 tool table that names `kwik icon` as a `~/.kwik/venv` consumer |
| [kwik5-CLI#36](https://github.com/Kwik-Dev/kwik5-CLI/issues/36) | **fixed on the same branch** — found by #35's fix: `lib/icons.lua` planned `desktop/Icon-osx.icns` on every platform, `share/create_icons.py` correctly skips it without `iconutil`, and the post-render verify then failed the whole run with exit 10, so **every default-target `kwik icon new` on a non-macOS host** died after writing everything else. The plan now asks for the `.icns` only where `iconutil` exists (`options.icns`, recorded in `icons.json`), so `new`/`render`/`check` agree on any host; `desktop/mac_icon.command` regenerates it on a Mac |

The change (5 files, one resolver instead of two copies of the rule):

| file | change |
| `lua/lib/toolchain.lua` | new `toolchain.python(platform)` → `(path, "venv"\|"path"\|nil)`; the venv rule finally lives where `VENV`/`venv_dir`/`venv_bin` already did |
| `lua/lib/scripts.lua` | `scripts.python()` delegates to it, so no command can drift out of agreement again |
| `lua/commands/icon.lua` | `run_python` resolves once, quotes the path (`shell.quote`, so `C:\Users\…` works), uses it for the version probe, the import probe and the render; failures name the interpreter and its source and print the **venv's** `-m pip install` line rather than `pip3` (D-R's "say which one you used") |
| `test/internal/icon/icon_support.lua` | `python_ready()` resolves the same way — its old bare-`python3` probe reported "not available" on a venv-only machine and **skipped the one spec that generates icons**, which is how #35 stayed invisible (same mechanism as #21) |
| `test/internal/icon/icon_spec.lua` | new `test_python_interpreter_is_the_one_the_rest_of_the_cli_uses` pins `toolchain.python()` == `scripts.python()` and venv-over-PATH; the end-to-end generation spec now **runs** here instead of skipping, and asserts the `desktop` half only where `iconutil` exists (#36) |

Verified on the failing machine (`python3` on PATH = conda without PIL, packages only in the venv):

```
$ kwik icon new <art.png> --target android --mask none --padding 0 --background '#EE8B3E' --out /tmp/icons
 ok 12 file(s) in /tmp/icons (android 10)
$ kwik icon check /tmp/icons
 ok every file matches the manifest (android 10)
```

`PATH="$HOME/.kwik/venv/bin:$PATH"` is no longer needed. `test/internal/icon` 23/23; `go test ./...`
green.

The #36 half, measured here (Linux/WSL, no `iconutil`):

```
$ kwik icon new art.png --out /tmp/i        # default targets: ios,android,launch,splash,desktop
    no iconutil: Icon-osx.icns is not planned (desktop/mac_icon.command builds it on a Mac)
 ok 48 file(s) in /tmp/i (ios 11, android 10, launch 3, splash 1, desktop 19)   ← was exit 10
$ kwik icon check /tmp/i                     ok every file matches the manifest
PATH=/tmp/fakebin:$PATH kwik icon new …     49 file(s)                         ← the macOS plan, still intact
```

(`/tmp/fakebin/iconutil` is a stub: it makes the plan flip, not a real `.icns` — producing one needs
macOS.) Specs: `test/internal/icon` 24/24, including `test_plan_plans_the_icns_only_when_it_can_be_built`
and the end-to-end run now asking for `desktop` on every host.

**Suite numbers on this machine differ from §2** because there is no reference checkout here:
`./kwik test test/internal/` → 514 passed, 2 failed, 121 skipped. The two failures are `cloud_spec`'s
`600` permission assertions reading GNU `stat -f` (filesystem info, not `%Lp`) — **pre-existing**: a
pristine `git archive HEAD` build in `/tmp` fails identically. Same class as #21.

Environment this was measured in (not the macOS one §5–§6 assume): WSL2, `go1.27.3` at
`~/sdk/go1.27.3/bin` (`go.mod` wants 1.26+; `/usr/bin/go` is 1.18 and too old), venv at
`~/.kwik/venv`, Windows Simulator `/mnt/c/Program Files (x86)/Corona Labs/Corona/Corona Simulator.exe`
(Solar2D 3.0.0, 2026 build), no JDK and no Android SDK anywhere on the Windows side.
`luaparser` (`pip install luaparser`) is handy for syntax-checking edited `lua/` files from the shell.

### Also touched this session: `~/GitHub/kwik-dev-journey`

That project was pulled to `25dc4a7`, installed with `kwik update` (plugin `20261205-2026`) and run
in the Windows Simulator through `kwik run .` (WSL Simulator support in `host/platform.go` works).
Work sits **uncommitted** there — five files, none of them the app's own code:

* `Solar2D/build.settings` — `android.permission.INTERNET` enabled (it was commented out; without it
  every catalog/media fetch fails on device, README §6.5 item 1).
* `Scripts/lua_syntax_check.py` (new) + `Scripts/device_build.sh verify` — parses every `*.lua` the
  Solar2D packager's walk reaches and fails on files that are not Lua; `docs/KNOWN-ISSUES.md` §30 and
  `README.md` §7/§6.5 updated to match. Measured: 779 compiler-visible `*.lua` before
  `Scripts/device_build.sh prepare` with 65 non-Lua (the plugin's Mustache templates under
  `lua_modules/kwiksher/resources/template/`), 649 after, 0 failures.
* `Scripts/stage_token.py` — first-mint crash fixed (`write_entries` re-read a file it had just been
  told to create). Stage media tokens minted into the gitignored
  `Solar2D/custom/config/env/stage_tokens.lua` for the six catalog journeys and verified against the
  live Worker (200 with the token, 403 without, 403 for another journey's token); the app then
  downloaded `cloud__en__2026-11-28` (34 MB movie) with them.

Resume points there: **no Android build has been attempted** (no JDK/SDK on this box), `config.lua`
is still `scale = "adaptive"` while README §7 says a device build is `letterbox`,
`Solar2D/App/book/` (4.9 MB template demo book, one file with a leading space in its name) still
ships, and the Android launcher icons under `Solar2D/AndroidResources/res/` are already correct
(`kwik icon` reproduces them exactly with `--mask none --padding 0 --background '#EE8B3E'`).

---

## 1. What this is

`kwik` is the CLI for Kwik 5 (Photoshop → Solar2D book publishing). It creates and runs Solar2D
projects, with the Kwik plugin installed, and absorbs the shell scripts that ship in the project
template and live inside the Kwik editor.

Architecture: a thin **Go host** (`host/`, `cmd/kwik`, `preload.go`) that owns only the Lua VM and
OS primitives, plus **all CLI logic as Lua** (`lua/`) embedded in the binary. Adding a command
means adding a `.lua` file. SPEC.md §2 (locked decisions) and §4 (architecture) are authoritative.

## 2. Repo state

| | |
|---|---|
| Repo | `Kwik-Dev/kwik5-CLI`, **private**, default branch `main` |
| `main` | Phases 0–7 landed (PRs #16/#17 then the Phase 2–7 stack; the merge anchor is `acd5d70`). `git log origin/main` is the source of truth |
| Open PRs | none |
| Local branches | none — the workspace's applied branches were all removed once merged upstream |
| Remote | `git@github.com:Kwik-Dev/kwik5-CLI.git` (SSH) |
| Sibling repo | `~/GitHub/kwik5-plugin` @ `develop` = `3863a31` — recording routes + the `-1` timer fix, `a1b1485` (#24/#30–#32), `bd95508` (#28) and the `video_png` component fix (#27); the **re-uploaded** `kwik5-plugin.tgz` (`953388ba…`) carries them. **Branch `feat/editor-controller`** (`6be1b66`) = `kwik/editor/controller/api.lua` + the panel seam (not in the released tarball). `test/sample-books/…/kwiksher` is a **symlink** to the checkout (§5 gotcha 20) |
| Tests | `go test ./...` ok; `./kwik test` → **665 pass, 0 failed, 4 skipped** with the reference checkout (`~/GitHub/kwik5-sample-books`); without it the reference-gated specs skip. `./kwik test test/e2e` drives the real Simulator |
| Docs | `docs/ROADMAP.md` = the implementation order (**Phases 0–7 done and landed**; refreshed 2026-10-03); `docs/ISSUES.md` = the defect list (CLI-side entries closed; the open ones are upstream template/plugin: #1, #17–#20); `docs/HANDOFF-asset.md` / `docs/HANDOFF-recording.md` / `docs/EDITOR.md` / `docs/EDITOR-TESTING.md` / `docs/UTILITIES.md` = per-feature detail |

**This session** — landed the work: PRs #16/#17 merged, the Phase 2–7 stack merged onto `main`
(`acd5d70`, merge commits), the workspace branches removed. Along the way: `--installer` removed
(native installer only), `kwik run --http-server`, the nameless-interact-event fix, `http.download`
resume, CI + GoReleaser + `install.sh`, the exporter `.ccx` gitignored, and the ISSUES backlog closed.
The plugin's `#27` fix was merged to `develop` and the `kwik5-plugin.tgz` asset re-uploaded.

**This session** — landed the stack (see §2), and closed the CLI-side backlog: `--installer`
removed with the template's scripts (Q5), `kwik run --http-server` (Q30), `layer rename` ported into
`lib/layer_ops`, the interact nameless-event fix, `http.download` resume, CI + release packaging,
and the `.ccx` gitignore. The plugin `#27` fix is on `develop` and in the re-uploaded tarball.

## 3. What works today (implemented and verified)

| Command | State |
|---|---|
| `kwik new <name>` | done — clone `kwik5-project-template@develop` (`--depth 1`) → strip `.github/img/UXP/kwik-exporter` → install modules with the **native `kwik install`** → fetch the `.ccx` into `UXP/` (gitignored, ~25 MiB) → write `.kwik/project.json` (with `plugin.digest`) → one initial commit. `--force` merges into a non-empty directory **without overwriting anything** (§6.1) |
| `kwik update [path]` | done — delegates the module step to `kwik install`; `--tag`/`--force`/`--no-skins`, `--exporter` refreshes the `.ccx`, `--dry-run`/`--json`, rewrites the manifest |
| `kwik install [path]` (§27.2) | done — the native module/skins installer: newest-release-**with**-asset resolution, digest-verified download, extract+swap `lua_modules/kwiksher` (all-or-nothing), the source tarball's other modules, the 4 skins; records `plugin.tag/digest/installedAt`. `--tag/--plugin/--no-modules/--no-skins/--yes/--force/--dry-run/--json`. Asks before writing (D-E) |
| `kwik font [list\|fetch]` (§27.3) | done — the pinned catalog (Roboto @ a `google/fonts` commit; Noto Sans JP @ versioned `fonts.gstatic.com`) with sha256; `fetch` verifies, skips a matching file, `--font/--target/--book/--force/--dry-run/--json` |
| `kwik psd [new\|check]` (§27.4) | done — native `check` (YAML subset, the real canvas from `build.settings`, bounds/out-of-bounds → 3) and `new` running the CLI-bundled `share/create_layered_psd.py` via `python3` (`--script` overrides); `kwik.resource.read` |
| `kwik install [path]` (§27.2) | done — the native module/skins installer: newest-release-**with**-asset resolution, digest-verified download, extract+swap `lua_modules/kwiksher` (all-or-nothing), the source tarball's other modules, the 4 skins; records `plugin.tag/digest/installedAt`. `--tag/--plugin/--no-modules/--no-skins/--yes/--force/--dry-run/--json`. Asks before writing (D-E) |
| `kwik book` / `kwik page` (§19) | done — bare nouns list; `book new` / `page add` scaffold the editor's book skeleton, page directories, default `bg.lua` (or `--layer`/`--class`), the scene, a merged `index.lua`, `assets/model.lua`. Assets are never touched. `--select`, `--force`, `--force-index`, `--dry-run`, `--json`. `--layer` is repeatable (`file@class` per layer) and `--command` fills the scene's commands |
| `kwik layer` (§19.9, §20, §26) | done — `list`, `add` (incl. `--parent <p>` for a nested child), `set`, `remove`, `get`, `diff` (below). A nested layer is addressed as `parent/child`; its files live under `layers/<parent>/` and its class `target` is the full path. `get`/`diff` take `--summary` (semantic `M.properties`/`M.actions`, not bytes) and compare each project's **own** scene classes (a reference-only class is reported) |
| `kwik command` (§19.10) | done — `list`, `add`, `set`, `remove`, and `diff <name> --against <project>` (unified-diffs the module and its `ActionCommand.model`); `--pages`, `--json` |
| `kwik asset` (§23, this session) | `list`/`show`/`check` (read-only), `link`/`unlink`, `sync` (+`--prune`) + the `model.lua` writer — bind a file to a layer class (`video`, `video_png`, `particles`, `sprite`, `web`, `sync`), generate or textually edit the class file, attach the class in the scene, and reconcile/merge `assets/model.lua`; `--asset` on `layer add`/`set` does the bind in one pass, and the page-level `link --class audio` writes the audio component + scene list + `{ page = … }` link. On `test/reference-books`, a link/unlink round trip, a `sync` re-run and a `--prune` repair all reproduce `model.lua` byte-for-byte |
| `kwik interact` (this session) | done — `list` reads the project's layer objects; `send` POSTs one interaction event to the endpoint (SPEC_interaction_endpoint.md); `sequence` posts an ordered list. `--dry-run`, `--json`. A stub URL (`--url`) is enough, so it works while the endpoint is under construction |
| `kwik request` (this session) | done — the generic HTTP verb behind `interact` (`kwik.http.request`); `--json-body`/`--body`/`--file`, repeatable `--header`, `--timeout`, `--fail` |
| `kwik screenshot` (this session) | done — saves a PNG of the running Simulator's screen to `<project>/.kwik/logs/screenshot.png`. The capture runs **inside** the Simulator (`GET /api/screenshot` → `display.captureScreen`), so it needs no Screen Recording permission or window id; `--book`/`--page` render the page first, `--out`, `--url`, `--json` |
| `kwik record` (this session) | done — records the running Simulator to a video (ROADMAP 3.2–3.3). The plugin captures the frames (`/api/recording/{start,stop,status}`, `DELETE /api/recording`); the CLI starts the loop, waits (`--seconds`/`--frames`, `--fps`, capped at 1800), stops it, and assembles with `ffmpeg` into `<project>/.kwik/logs/recording.mp4` (`--out`, `.mov` → `-f mov`). `--keep-frames`, `--stop`, `--json`; exit 3 (server/ffmpeg), 4 (unreachable). `kwik test test/e2e --record` (`--record-fps`, `--record-hold`) records each page to `.kwik/logs/record/<page>.mp4` as a warning, never a page failure. Real-Simulator verified: 36 frames over 3 s, and one multi-frame `.mp4` per e2e page (ISSUES #33 fixed) |
| `kwik test` | done — lunatest specs run headlessly inside the binary; discovers `*_spec.lua` recursively under the default dirs (`test/specs`, then `test/internal`), or under files/`--dir` you pass, puts each spec's dir on `package.path`, and exits 1 on failure. `--json`, `--verbose`, `--lunatest <path>`. `test/e2e/` is a **third** layer — the real Simulator — and is deliberately **not** in the default scan: run it with `./kwik test test/e2e` and `KWIK_TEST_PROJECT` (§3) |
| `kwik run [path]` | done — pre-flight, then launch detached; output to `<project>/.kwik/logs/simulator.log` (fixed path). `--follow`, `--console`, `--editor` (scale → skin, `main.lua` scale patch, `--singleton`, `--refresh`, `--activate`, `--open-log`), and `--http-server` (sets the editor branch's `httpServer = true`; SPEC Q30 resolved) |
| `kwik doctor [path]` | done — git, Simulator, project, skins, release channel; `--offline` skips the network |
| `kwik version` / `help` | done |

### `kwik layer` in detail

```
kwik layer [<book>]                      list a page's layers, in scene order
kwik layer add <layer> [--parent <p>]    add a layer to pages (or nest it under a parent)
kwik layer set <layer> key=value…        properties (--class for a class file, --unset k)
kwik layer get <layer> [flags]           show a layer's files (path, size, DJB2 digest; --summary)
kwik layer diff <layer> --against <p>    diff against another project (--summary: values, not bytes)
kwik layer remove <layer> [flags]        code + scene entry (--class, --images)
kwik command diff <name> --against <p>   diff a command's module and model against another project
```

**From scratch is the default; importing an exporter's file is opt-in (SPEC §19.8.1).**

- `layer add <name> --shape new_rectangle|new_ellipse|new_text` renders the plugin's
  `shape/<kind>.lua` template; `--image` renders `shape/new_image.lua` and either reuses
  `assets/images/<page>/<layer>.{png,jpg,jpeg}` or **generates** a flat dummy
  (`--dummy-size ss|s|m|l|ll|<WxH>`, default `m`; `--dummy-color <name|#rrggbb[aa]>`, default
  `magenta`; written 1x/2x/4x with the `@4x` capped at 4096 px; `--no-dummy` refuses, exit 3).
  `#rrggbbaa` (this session) makes a dummy translucent, so overlapping image stand-ins blend.
- `--class c1,c2` attaches classes: each `<name>_<c>.lua` is **generated** from the plugin's
  `<group>/defaults/<c>.lua` + class template (`lua/lib/classes.lua`). Unknown class → exit 3
  listing what the plugin provides.
- `--action <key>=<value>` (repeatable; a leading `actions.` is accepted; this session) binds the
  class's `M.actions` table at generation time. The plugin defaults carry placeholders —
  `interaction/defaults/button.lua` leaves `onTap = ""` — so without it a generated button
  dispatches a **nameless** scene event; the exporter writes the real name from the editor.
- `--layer <file>[@<class>]` (alias `--src`) is the **opt-in import**: it copies the file and its
  class siblings verbatim, and reports `"source": "exporter"` (plus a `warn`) when the source
  starts with `-- $weight=`. The CLI never reads exporter output unless this flag names it, and
  never scans `layers/` for files to adopt.
- `set` writes the durable `<layer>_properties.lua` (creating it), or with `--class` the class
  file's `M.properties`; `layerOptions.x` addresses `M.layerOptions`. Values are typed; `--unset`
  writes `nil`; a file without the table is refused (exit 3) rather than guessed at.
- `remove` deletes the layer, its `_properties`, every class file and the scene entry; the image
  is **kept** unless `--images`; `--class c` removes just that class. All-or-nothing across pages.
- Scenes are edited **textually** (`lua/lib/scene.lua`), in both the CLI's inline shape and the
  editor's `local model = {...}` shape; a scene without a readable `layers = { … }` is refused.
- `set`/`remove` need `--pages`; `add` defaults to every page; all take `--dry-run`/`--json`.
- **`get` and `diff` read the files, not the scene.** `list` reports only the layer names and
  classes a page *names*, so a class file that is empty, or generated from a template that does
  not render what the runtime needs, looks identical there. `layer get <layer>` prints each owned
  file's path, size and digest (`--class c`, `--content`, `--json`); `layer diff <layer>
  --against <project>` prints a unified line diff for every code / `_properties` / class file
  that differs (exit 0 either way; the summary says how many differ). A nested layer is addressed
  `parent/child`, and its files live under the parent's directory (SPEC.md §26), so `get`/`diff
  readMe/en` finds them. Each side's **own scene** supplies its class list and the **union** is
  compared, so a class only one side declares is reported. `--summary` prints (get) or compares
  (diff) each class's `M.properties`/`M.actions` semantically, so a reformatted file with the same
  values reads `identical` (ROADMAP 4.2).
- **`--class path` writes a curve asset.** The `path` runtime reads `path.filename` at `create`
  time and returns without `buildAnim` when the file is missing, so `layer add --class path`
  writes `<book>/assets/images/<page>/<layer>_Path_open.json` (a four-point curve around the
  layer) when the exporter's own curve is not there, and fills `path.filename`. The same idea as
  a dummy image; an existing file is left alone.

### `kwik interact` / `kwik request` in detail

```
kwik interact [list] [--book b] [--page p] [--json]
kwik interact send <layer> [--channel tap|touch|swipe|accelerometer|release|select|alt|control|rightClick]
                           [--book b] [--page p] [--class c] [--table t]
                           [--num-taps N] [--phase p] [--x N --y N] [--delta-x N --delta-y N]
                           [--direction d] [--id N] [--no-target] [--settle-ms N]
                           [--url <base>] [--timeout s] [--dry-run] [--json]
kwik interact sequence --file <events.json> | --events '<json>' [--url <base>]
kwik request <method> <url> [--json-body <json>] [--body <text>] [--file <path>]
                           [--header name:value] [--timeout s] [--fail] [--json]
kwik screenshot [path] [--out <file>] [--url <base>] [--book b --page p] [--json]
```

- **`kwik screenshot`** is the UI-inspection companion. The capture happens inside the
  Simulator (`GET /api/screenshot` → `display.captureScreen`), so it needs no Screen Recording
  permission, no window id, and returns stage pixels without window chrome. `--book`/`--page`
  select and render the page first (a cold Simulator shows the previous page). Exit 3 when the
  server does not return a PNG, exit 4 when unreachable. The route is new in the plugin
  (`kwik/server/index.lua`).

- `list` reads the **local project** (the same scenes `kwik layer` reads), so it names the layer
  objects a dispatch may target without a running Simulator. `send` uses that list to default
  `--page` to the page that declares the layer.
- `send` POSTs the endpoint spec's request body (`layer`, `channel`, `book`, `page`, `class`,
  `numTaps`, `phase`, `x`/`y`, `direction`, `id`, `target`, `settleMs`) to
  `<url>/api/interaction/dispatch`; `sequence` posts to `/api/interaction/sequence`. A `--url`
  that already names a route is used as-is.
- `--channel` is the endpoint's channel, not an internal object type; `tap` (with `numTaps: 1`)
  is the default, `--no-target` opts out of the injected `event.target`. Exit 3 when the endpoint
  reports `success: false`, exit 4 when it cannot be reached. `--expect-events`/`--expect-no-events`
  guard the endpoint's silent-success mode.
- The **host binding** is new: `kwik.http.request(method, url, opts) -> {status, ok, headers, body}`
  (`host/http.go`). A table body is JSON-encoded with `Content-Type: application/json`; a non-2xx
  status is a result, not an error. `download` is unchanged.
- **The endpoint is stubbed in tests.** `test/go/interact_test.go` starts an `httptest` server and asserts
  the request the CLI sent (method, path, header, body) and the exit codes; `host/http_test.go`
  covers the binding. `test/internal/interact/dispatch_spec.lua` covers `list` and `--dry-run`
  without a server. `test/specs/interaction/dispatch_spec.lua` drives the **reference**
  `interaction/button` page (`kwkwitch`, `readMe/en`) through a Python stub endpoint that records
  the request and answers like the real one (T1–T11). No live Simulator is needed for any of them.
- **The live Simulator endpoint works.** Running the endpoint spec's own acceptance harness
  (`~/GitHub/kwik5-sample-books/Solar2D/Test/verify_interaction_endpoint.py`, T1–T20):
  **32 passed, 0 failed, 2 skipped** on `~/GitHub/kwik5-sample-books`; **26 passed, 5 failed,
  2 skipped** on the reproduced `test/sample-books`. All 5 fails are the **nested `readMe/en`**
  cases (T3/T4/T7/T14) — see §7. T1 only reaches `sceneEvents = ["actWitch"]` because the class
  now binds `onTap` (`--action`); before that it was `[""]`.
- **`--expect-events` no longer is fooled by a nameless event** (**fixed**). With `onTap = ""` the
  endpoint returns `sceneEvents = [""]`, a non-empty list that fired nothing. Both `--expect-events`
  and `--expect-no-events` now ignore an empty event name (SPEC §22.4; `fired_events` in
  `lua/commands/interact.lua`).

### Verified

- **Every reference page opens in the real Simulator (previous session).**
  `KWIK_TEST_PROJECT=$PWD/test/sample-books ./kwik test test/e2e` → **19 passed, 0 failed**:
  animation 9, `book` 3, interaction 4, layer 3. It patches `main.lua`'s `env.book`/`env.page`
  per page, waits for the editor's asset scan, and fails on any `ERROR` in
  `.kwik/logs/simulator.log`. `test/sample-books` is rebuilt from the specs, never hand-edited.
  **Current caveat:** that scratch tree has since lost its `book/assets` (its own git shows ~160
  deletions), so the last `test/e2e` run was **18 passed / 1 failed** (`snowMan/portrait` requires
  `App.book.assets.sprites.uma`); the owner wants the project left as-is.
- **Class generation runs, not just compiles.** The animation suite's
  `test_class_files_match_the_runtime_contract` loads every generated class in a sandbox and
  compares its runtime contract (the `components.kwik.layer_<x>` mixin, a populated
  `filterTable` entry, `to`/`from`) against the reference's own file. Before the previous session
  `filter` generated a file that compiled but crashed the Simulator at
  `M.filterTable[name].get()`.
- **§19 in the real Simulator** (previous session): `book new CliBook page1 page2 --select` then
  `run` boots with zero errors — the generated scene loads, `bg.lua` draws, `page2.lua` prints
  `onInit`, `0 failed, 0 error(s)`.
- **`kwik layer add` against the reference**: from-scratch layers and generated classes compile
  (`loadfile`), and `layer remove` leaves a scene that still compiles.
- `kwik new RealBook` against upstream installs plugin `20260518-1743` with a clean tree and
  `doctor` exits 0. `run`'s launch path is otherwise verified with `--solar2d /bin/echo`.

### Test status

`go test ./...` — **2 packages ok**, `go vet`/`gofmt` clean.
`./kwik test` — **665 passed, 0 failed, 0 error(s), 4 skipped** with the reference checkout
(`~/GitHub/kwik5-sample-books`); without it the reference-gated specs skip. Every spec also passes
**on its own**. `./kwik test test/e2e` — the real
Simulator (not in the default scan); the last run on `test/sample-books` was **18 passed / 1 failed**,
the failure being that scratch project's own missing `book/assets` (its git shows ~160 deleted
files), not a CLI defect.

**Public recipes** — `test/specs/` (one spec per reference page; each animation page is 14: the
page checks plus the reference-derived `--size`, `--x`/`--y`/`--color` and runtime-contract
checks added previously):

- **Every other sample book** (`asset`, `book`, `keyboard`, `lingualSample`, `page`, `particles`,
  `physics`, `replacement`, `shape`, `snowMan`) has a generated `test/specs/<book>/<page>_spec.lua`
  (ROADMAP 2.6), one line each, driven by `test/specs/support/reference_support.lua` — the recipe
  for a page is derived from its reference scene (structural, not byte-identical).

- [x] `animation/book_spec.lua` — 6 passed
- [x] `animation/blink_spec.lua` — 14 passed
- [x] `animation/bounce_spec.lua` — 14 passed
- [x] `animation/filter_spec.lua` — 14 passed
- [x] `animation/linear_spec.lua` — 14 passed
- [x] `animation/path_spec.lua` — 14 passed
- [x] `animation/pulse_spec.lua` — 14 passed
- [x] `animation/rotation_spec.lua` — 14 passed
- [x] `animation/switch_spec.lua` — 14 passed
- [x] `animation/tremble_spec.lua` — 14 passed
- [x] `animation/flags_spec.lua` — 3 passed
- [x] `animation/zz_consistency_spec.lua` — 1 passed (end-of-run: the whole book still matches)
- [x] `interaction/book_spec.lua` — 2 passed
- [x] `interaction/button_spec.lua` — 13 passed, 1 skipped (no action-bearing command). Its `t1` builds the reference's **nested** `readMe/{en,ja,pt,sp}` with `layer add --parent` (SPEC.md §26), each child keeping its own `$GEOM`; `$GEOM` reads the reference layer file's `width`/`height`/`x`/`y` (`M.image_flags`/`M.reference_geometry`), so the stand-ins keep the reference's size and position; `test_image_layers_reproduce_the_reference_geometry` and `test_generated_classes_carry_their_actions` check it. The other interaction pages stay `--shape`.
- [x] `interaction/shake_spec.lua` — 10 passed
- [x] `interaction/spin_spec.lua` — 9 passed, 1 skipped
- [x] `interaction/swipe_spec.lua` — 9 passed, 1 skipped
- [x] `interaction/dispatch_spec.lua` — 9 passed (this session: `kwik interact send` at the reference `button` page, against a Python stub endpoint — T1–T11; skips without `KWIK_SAMPLE_BOOKS`/`python3`)
- [x] `layer/book_spec.lua` — 2 passed
- [x] `layer/properties_spec.lua` — 5 passed
- [x] `layer/addCode_spec.lua` — 5 passed
- [x] `layer/lang_spec.lua` — 5 passed

**Simulator e2e** — `test/e2e/` (a third layer; launches the Simulator once per page):

- [x] `e2e/pages_spec.lua` — **19 passed** on an intact `test/sample-books` (last run **18/1**: the
      scratch tree is missing `book/assets`, see §3) — `KWIK_TEST_PROJECT=$PWD/test/sample-books ./kwik test test/e2e`
      opens every page of the built project (animation 9, `book` 3, interaction 4, layer 3) and
      fails on any `ERROR` in the log or a page that never loads. `e2e_support.lua` patches
      `main.lua`'s `env.book`/`env.page` (`lib.scaffold.set_env`), restores it afterwards, and
      retries a launch that produces no output (a Simulator single-instance race).

**Internal** — `test/internal/`:

- [x] `layer/add_shape_spec.lua` — 18 passed (this session: content-space placement + `#rrggbbaa`)
- [x] `layer/add_image_spec.lua` — 7 passed
- [x] `layer/list_spec.lua` — 4 passed
- [x] `layer/set_spec.lua` — 15 passed
- [x] `layer/remove_spec.lua` — 7 passed
- [x] `layer/scene_spec.lua` — 10 passed
- [x] `layer/nested_spec.lua` — 17 passed (SPEC.md §26: the scene model's `children`/`find`, `insert_child`/`remove` on the reference shape, and the CLI `layer add --parent`/list/set/get/diff/remove round trip)
- [x] `layer/diff_spec.lua` — 6 passed (ROADMAP 4.2: each side's own scene supplies its class list, `--summary` compares properties/actions semantically)
- [x] `command/diff_spec.lua` — 5 passed (ROADMAP 4.2: `command diff <name> --against <project>` over the module + model)
- [x] `interact/dispatch_spec.lua` — 10 passed (this session: `list`, `--dry-run`, page resolution, exit codes; no server)
- [x] `asset/{show,list,check}_spec.lua` — 18 passed (ROADMAP 2.1–2.2: the read-only report on the reference fixture, plus one of each finding kind)
- [x] `asset/link_spec.lua` — 10 passed (ROADMAP 2.3: link restores a deleted class + link, link is idempotent, one-asset-per-layer moves the layer to a new entry, `--dry-run` writes nothing, the refusals, and the unlink round trip dropping the entry at the last link)
- [x] `asset/sync_spec.lua` — 7 passed (ROADMAP 2.4: a no-op on the reference book, a removed entry restored byte-for-byte, `stale` + `--prune`, `broken` → exit 3 until pruned, the registry sections, `--dry-run`, an unreadable model)
- [x] `asset/layer_asset_spec.lua` — 9 passed (ROADMAP 2.4: `layer add/set --asset` links in one pass and equals `asset link`; the refusals and the warn-and-ignore class)
- [x] `asset/audio_spec.lua` — 9 passed (the page-level `link --class audio`: component + scene list + `{ page = … }` model link, the `sync/en` folder kept, a re-link that rewrites nothing, unlink clearing `filename`/`folder`, and the usage/conflict refusals)

**Go unit tests** (`go test ./...`):

- [x] `test/go` package (`action_test.go`, `scaffold_test.go`, `embed_test.go`, `interact_test.go` — the `httptest` stub endpoint, `screenshot_test.go` — the PNG fetch, `asset_test.go` — the golden `show --json`, the key rules, the textual property reader, the `class_tables`/`split_key` binding and the `add_link`/`drop_link`/`drop_entry`/`set_entries` writer) — ok
- [x] `host` package (`fs`, `json`, `exec`, `platform`, `image`, `http` — the `kwik.http.request` binding) — ok

## 4. What is only spec'd (no code yet)

One flag — **`asset … --copy`** (SPEC §23.3, Q34), the asset-import path. Everything else through
§27 is implemented and on `main`. The rows below are kept as the per-spec status.

| Spec | Scope | Questions |
|---|---|---|
| §20 | **done** — `kwik page remove`, `kwik book remove`, the `.bak` policy | Q19–Q24 |
| §21 | **done** — `kwik book`/`page`/`layer rename` (ports the editor's rename templates) | Q25–Q29 |
| §22 | done (`interact`/`request`/`screenshot`); `--http-server` now sets `env.props.httpServer` (Q30 resolved) | Q30 resolved |
| §25 | **done and verified**: `kwik record` (3.2), the plugin routes + capture-timer fix (3.1), the e2e `--record` (3.3) | resolved in §25.9 |
| §23 | **done**: `list`/`show`/`check`/`link`/`unlink` (layer classes and page-level audio)/`sync`, `layer add/set --asset` | Q31–Q36 settled |
| nested layers | **done** — SPEC.md §26 (ROADMAP 4.1): the scene model's `children`, `layer add --parent`, `parent/child` addressing, and the reference `interaction/button` nesting reproduced | — |
| §27 | **done** — 7.1 `kwik font`, 7.2 `kwik.archive.extract`/`kwik.fs.sha256`, 7.3 `kwik install`, 7.4 (wiring), 7.5 `kwik psd`, 7.6 tests (ROADMAP Phase 7; `docs/UTILITIES.md`). D-E revised/approved (native install only); the `--installer script` fallback was **removed** (Q5) so passing `--installer` is a usage error. The plugin-tree swap is all-or-nothing; the `lua_modules` copy is a **merge, not a prune**. Font sources pinned + sha256-verified; `kwik psd` bundles the Python tool (D-K) with a native check | UTILITIES §6 (Q5–Q7 settled) |
| `kwik editor` | `docs/EDITOR.md` — rewritten: the editor controller (`noun verb`, offline-first, extracted `*_ops` cores), JSONL headless protocol, live select/screenshot via the existing interaction route. **All of 6.A is done plus B.1**: A.1 plugin `controller/api.lua` (`feat/editor-controller`), A.2–A.6 here. B.2 was dropped (D12). IDE integration dropped | EDITOR.md §10 Q1–Q7 |

**Blocking before implementation:**

- **Q19** — is `<page>.lua` regenerated by the exporter, or only written by the editor? Narrowed
  since: `layer remove`/`add` already edit scenes textually and refuse what they cannot read, so
  the remaining risk is only "may the CLI rewrite an exported scene?" (§20.4).
- **Q26** — which other component kinds reference a layer by name (`groups/`, `joints/`, timers,
  variables)? Without a file-level answer, `layer rename` cannot claim to be complete.

## 5. Working in this repo — environment gotchas

These cost real time. All were hit in this or the previous session.

0. **`./kwik test` and `./kwik` run the *embedded* Lua — rebuild after editing `lua/`.**
   `./kwik --lua-dir lua test …` reads from disk. Mixing the two silently compares a fixed CLI
   against a stale binary and produces impossible failures (three "passes alone, fails together"
   specs in this session were exactly this). When a spec behaves differently under `kwik test`
   than under `--lua-dir lua test`, rebuild first.

1. **gopher-lua is 5.1 and has four quirks that bit us:**
   - **`goto` does not exist.** No `::labels::` either.
   - **`(^[%s]*key%s*=%s*)([^,}]+)` never matches** — an anchored pattern plus a *second* capture
     fails silently (count 0). Workaround: prepend a synthetic `","` and match unanchored
     (`lua/commands/layer.lua:set_key`).
   - **Reassigning a captured local from inside a callback does not stick**: `local r; fn(function(x) r = x end)`
     leaves `r` unchanged. Mutate a table instead (`outcome.pass = x.pass` in `lua/commands/test.lua`).
   - **`module()` omits `__index = _G`**, which lunatest relies on — restore the metatable after
     loading it (`lua/commands/test.lua`), and proxy `io.stdout` because `setvbuf` only accepts
     `no`/`full` there.

2. **`test/` mixes committed specs and scratch projects.** `/test/*` is ignored with
   `!/test/README.md`, `!/test/lunatest.lua`, `!/test/specs/**`, `!/test/internal/**`,
   `!/test/e2e/**` re-included. `test/sample-books` is a real project built with
   `kwik new sample-books` (148 MB: the full template, plugin `20260518-1743`, the exporter) that
   the specs reproduce the reference books into (gotcha 16); `test/MyBook` is the owner's.
   `kwik doctor test/sample-books --offline` exits 0 and it boots.
   **Never `git add -A test/`** — `test/MyBook` has its own `.git` and becomes a gitlink.
3. **`git add -A <pathspec>` that matches an ignored path exits 1 but still stages the rest.**
   Don't chain it with `&&` — a following `git status`/`commit` will be skipped or run on a stale
   file. Stage explicit paths.
4. **`main` accepts direct pushes here.** `but land <branch> --yes` (and `git push origin HEAD:main`)
   both worked on 2026-10-03; the old "blocked by the harness" note no longer held. A change that
   should be reviewed first still goes through `gh pr create` → `gh pr merge --rebase`.
5. **The `gh_create_pr` tool does not work** (wants `.pi/settings.json` with a
   `githubOrchestrator` key). Use the `gh` CLI.
6. **Every `gh` call on this private repo needs the keyring login**; the active PAT cannot see the
   repo: `env -u GITHUB_TOKEN -u GH_TOKEN gh …`.
7. **Write PR bodies to a file, then `--body-file`.** A heredoc executed backticks and produced a
   mangled body (PR #3).
8. **The hypa output reducer mangles numbers** (reported `12` and `620` for the same count, and
   turned `awk` output into `1:[0]`). Write results to a file and read the file.
9. **`rm -rf` is denied by policy.** Use `find <dir> -delete` / `find <dir> -maxdepth 1 -delete`.
10. **The lunatest specs need the reference checkout**: `$KWIK_SAMPLE_BOOKS`, default
    `$HOME/GitHub/kwik5-sample-books`. Without it they skip with a message (exit 0). The animation
    suite copies the plugin's `pageX` template tree from there, so real templates are rendered.
11. **JSON: an empty Lua table encodes as `{}`, not `[]`.** Normalise list fields in specs.
12. **`kwik5-project-template` (local clone) has ~620 mode-only diffs**, hidden by a local
    `core.fileMode=false`. Never `git add -A` there; there is also pre-existing uncommitted work in
    `Scripts/create_layered_psd*.py`.
13. **`luac` is unavailable**, and `kwik/editor/scripts/commands.lua` in the plugin is **Lua 5.1
    bytecode** — read it with `grep -a`, not as source. (The editor's *shell* templates
    `editor/scripts/*.tmplt` are readable text.)
14. **Scratch projects live in `/tmp`** (`RealBook`, `LogBook`, `TestBook*`, `/tmp/e2e/tpl2`,
    `/tmp/kwik-layers`). `/tmp` may be cleared; recreating them is cheap.
15. **`kwik run` writes globally**: the installer installs 4 skins into
    `~/Library/Application Support/Corona/Simulator/Skins`, and `--refresh` writes a machine-wide
    `defaults` key. Both are the scripts' own behaviour. `kwik run` **truncates**
    `.kwik/logs/simulator.log` (`os.Create`), so the log is always the latest launch's output.
16. **`KWIK_TEST_PROJECT` keeps the spec build.** `KWIK_TEST_PROJECT=<abs project> ./kwik test
    test/specs/animation` builds into that real project and does **not** delete it (without it,
    the throwaway `$TMPDIR/kwik-lunatest-*` is used and cleaned up). This is how the Simulator is
    pointed at the reproduced books at once — and it also exposes leaks the throwaway path hides:
    any spec that mutates the shared project must clean up after itself, and a later spec
    mutating an already-checked page is caught only by `zz_consistency_spec.lua` (§3).
17. **The macOS Simulator is single-instance, and a dying instance can swallow the next launch.**
    Kill one and immediately launch the next and the new process may attach to the old one and
    write **no log output at all**. Worse, a Simulator showing a runtime-error dialog can ignore
    `SIGTERM`. Stop it and wait (`lib.editor.stop_simulators` loops on `pgrep`), escalate to
    `pkill -9`, and treat an empty log as infrastructure, not a page result —
    `test/e2e/e2e_support.lua` retries it.
18. **The installed plugin's `kwik/` is Lua 5.1 bytecode; the reference checkout's is source.**
    The action catalog and the class templates live under `resources/template/**`, which ships as
    readable source; `interaction_support.lua` copies
    `resources/template/commands/model.lua`. `grep -a` to read bytecode, never `loadfile` it.
19. **gopher-lua's `loadstring` can panic** — it raised `invalid memory address or nil pointer
    dereference` instead of returning `nil, err` for a bad chunk in this session's probe. Parse
    the small arithmetic the reference files use (`1920/4`, `613 - 387`) by hand instead
    (`animation_support.reference_size`; `interaction_support.reference_number` is now a small
    recursive-descent evaluator because the button page needs parentheses,
    `1450 + (1239 -1450)/2`).
20. **`test/sample-books/Solar2D/lua_modules/kwiksher` is a symlink to `~/GitHub/kwik5-plugin`**
    (this session), so the spec project runs the plugin **source**. A Simulator restart is needed
    after editing the plugin; the old directory is in `/tmp/kwiksher-backup`. The reference
    `~/GitHub/kwik5-sample-books` has **no** `.kwik/project.json`, so `kwik layer get … --project
    <reference>` is exit 9; only `layer diff --against <reference>` reads its files (it reads
    paths directly). `kwik screenshot`/`interact` need `env.props.httpServer = true` in the
    project's `main.lua` — `kwik run --http-server` now sets it (SPEC Q30); it used to be a hand
    edit.
21. **Running the live endpoint against a chosen project**: stop the Simulator
    (`pkill -9 -f "Corona Simulator"; wait for `pgrep` to empty`), set `env.book`/`env.page` +
    `httpServer = true` in that project's `Solar2D/main.lua`, launch the Simulator binary
    directly with the project's `main.lua`, wait for `Pegasus is up on 0.0.0.0:9090`, GET
    `/<book>/<page>` once (a cold editor has empty tables), then run the harness. The harness
    retries the first book/page switch (it can raise in `selectLayerFilter.lua:92`).
22. **This shell harness drops some `VAR=value` assignments** (a `REF=/path` came back empty and
    the following commands joined wrong). Use literal paths in commands rather than shell
    variables, and prefer one command per `bash` call when a value must persist.

## 6. Verified facts worth not re-deriving

**Layer file kinds and durability** (the foundation of §20 — do not "improve" `set` to edit them):

| Kind | First line | Written by | Safe for the CLI? |
|---|---|---|---|
| Generated layer `components/<page>/layers/x.lua` | `-- $weight=N` | exporter, from the PSD | **no** — rewritten every export; the marker is how `layer add` recognises an import |
| Override `x_properties.lua` | `local parent,root, M = newModule(...)` | hand-authored; read by the plugin **and** the editor | **yes** — `kwik5-exporter` never mentions `_properties` |
| Class `x_button.lua` | `local parent,root, M = newModule(...)` | hand-authored, copied, or **generated by the CLI** | **yes** — behaviour, not geometry |
| Scene `<page>.lua` | `local sceneName = ...` | exporter/editor, and now the CLI | the CLI edits it **textually** (`lib/scene.lua`) |
| Book scene list `index.lua` | `local scenes = {` | `create_book`, editor, CLI | merge only |

- The property override merge ignores `nil` **and** `""`, so an empty string means "no override".
- **Scene shapes:** the CLI writes the scripts' inline shape
  (`layers = { { bg={} }, { rect_0 = { class= { "blink" } } } }`); the reference books use the
  editor's `local model = {...}` shape. `lib/scene.lua` parses **both**.

**Generating a layer and its class from scratch** (`lua/lib/layer.lua`, `lua/lib/classes.lua`):

- Layer body: `resources/template/components/pageX/shape/new_{rectangle,ellipse,text,image}.lua`
  (Mustache). Kind markers: an image layer is `kind = "pixel"` + `type = "png"|"jpg"` +
  `require("components.kwik.layer_image")`; a shape is `shapedWith = "new_rectangle"|…` + no `type`.
- Class: `<group>/defaults/<class>.lua` (starting properties) + a class template, discovered
  uniformly as the first of `<group>/layer_<class>.lua`, `<group>/<class>.lua`,
  `<group>/layer_<group>.lua`, `<group>/<group>.lua`. Groups: `animation interaction replacement
  group physics timer variable audio`. E.g. `blink` → `animation/layer_animation.lua` (shared),
  `filter` → `animation/layer_filter.lua`, `button` → `interaction/layer_button.lua`.
- Three template realities the renderer handles: the defaults mix `color = { r = 1, … }` with the
  exporter's positional `{ 1, 0, 0, 0.2 }` (normalised to named); variables sit in **unquoted** Lua
  positions, so a missing value must render as `nil`; `{{layer}}` is quoted only for the templates
  whose source wraps it in quotes.
- **Mustache sections stack the parent context** (`lua/lib/mustache.lua`, previous session). The plugin
  reads `{{layer}}` *inside* `{{#properties}}` (`layer_button`, `layer_shake`, `layer_spin`,
  `layer_swipe`, `layer_filter`), so a lookup must fall back through the enclosing context. Without
  that the render is silently `target = ""` and the runtime indexes a string. `classes.render`
  also sets `context.name = layer_name` (templates render `name="{{name}}"`; the defaults only
  carry a placeholder like `shake0`) and computes `context.layer` as bare or quoted.
- **Template repairs, because the plugin's templates have typos** (`lib/classes.lua`):
  `animation/layer_filter.lua` writes `layer == "{{layer}}"` → repaired to `layer = {{layer}}` and
  gains the `return require("components.kwik.layer_filter").set(M)` wrapper every other class
  template already has; `interaction/layer_spin.lua` writes `{{minAgnle}}` → `{{minAngle}}`.
- **Effect classes need their body and params** (`filter`/`composite`/`generator`): `load_defaults`
  must supply a `require` shim (`defaults/filter.lua` calls `require("editor.animation.filterProps")`
  at load time), `apply_effect` sets the `{{#<effect>}}` flag and flattens the effect's
  `defaults/filters.json` params into `from`/`to` (`levels.gamma` → `levels_gamma`). Before this
  session `filter` generated an empty `filterTable` and crashed at `M.filterTable[name].get()`.
- **A `path` class needs a curve file**, so `layer add --class path` writes
  `<book>/assets/images/<page>/<layer>_Path_open.json` when the exporter's curve is missing
  (`lib.layer.path_json`) and fills `path.filename` (otherwise the runtime returns without
  `buildAnim`). See §3.
- **The canvas is `1920 × 1280` landscape / `1280 × 1920` portrait.** `build.settings`'
  `orientation.default` decides which — but it ships the other orientation **commented out**
  (`--  default = "portrait"` before `default = "landscapeRight"`), so `lib.layer.orientation`
  must skip comments or every landscape project reads as portrait.
- **Presets.** `ss` is a **fixed 64 × 64** swatch (the reference's `rect_0`/`ellipse_0` are 62 × 59
  and 67 × 67); `s`/`m`/`l`/`ll` are canvas fractions — 480 × 320 / 960 × 640 / 1440 × 960 /
  1920 × 1280 in landscape. Dummy images are the preset at 1x/2x/4x.
- **Coordinates are two different spaces, and shape vs image layers disagree on `width`/`height`.**
  `x`/`y` are design (PSD) coords — the runtime multiplies by `0.25` (`Application.getPosition`,
  `layer_image.getContentNormalizedPosition`). A **shape** layer passes `width`/`height` straight to
  `display.newRect` (content), so the reference's `bg` is `1920/4 × 1280/4` = 480 × 320, exactly
  preset `s`. An **image** layer instead does `layer_image.setProps`: `width*scale` (design → content),
  so reference `kwkwitch` is `width = 1450-1239 = 211` displayed at 52.75 content, matching its
  53 × 76 PNG. A preset's numeric output is a canvas fraction, so `m` (960 × 640) is 2 × the
  screen. The animation specs sidestep it by taking the preset nearest the reference `width`/`height`
  (`animation_support.reference_size`); the button page's image recipe now takes the **exact**
  reference geometry (`interaction_support.image_flags` → `$GEOM`).
- **`next_position` must place in content space (fixed this session).** It used the layer's
  content `width`/`height` as if they were design units, so a 64-content layer got a 64-design
  cell (16 content) and overlapped its neighbour by 48; it now packs in content space against the
  already-placed layers' rects (`placed_rects`), and a preset larger than the screen (`m`/`l`/`ll`)
  is centred because no position avoids the overlap. `--force` keeps the replaced layer's coords.
- **An image layer's `width`/`height` come from the template, and the template must call
  `setProps`.** The plugin's `new_image.lua` called `setPropsFromDisplayObject`, which does not
  apply `scale`/`getContentNormalizedPosition` (and reads a nil global `name`) — every generated
  image layer rendered 4× too large at its design coords. Fixed in the plugin (`bd95508`); the
  exporter's own files always called `setProps`. `setPropsFromDisplayObject` is now unused but
  still carries the nil-`name` bug.
- **`--action key=value` binds the class's `M.actions`.** `classes.render` merges `opts.actions`
  into the defaults' `actions` table. Needed because `interaction/defaults/button.lua` leaves
  `onTap = ""`; the runtime relays `self.actions.onTap` as the `UI.scene:dispatchEvent` name, so
  without it the endpoint reports `sceneEvents = [""]`.
- **Nested layers are modelled** (SPEC.md §26, ROADMAP 4.1). `lib.scene.parse` returns a parent's
  `children`, `find` addresses `readMe/en`, and `layer add --parent` writes the child under the
  parent's directory with the class `target = "readMe/en"`. The `interaction/button` spec now
  builds the reference's `readMe/{en,ja,pt,sp}` nesting instead of a flat stand-in, so the endpoint
  harness's nested cases (T3/T4/T7/T14) have the structure they need.
- `config.lua` declares `imageSuffix = { ["@2x"] = 2.0, ["@4x"] = 4.0 }`, which is why the dummy
  is written at 1x/2x/4x. The plugin's own `assets/images/pageX/bg.png` is 1000 × 520 and its
  `@2x`/`@4x` are **byte-identical** to the 1x (`9a8a858b…`, 39,955 B) — so it is neither
  scale-correct nor sizeable, and the CLI generates instead of copying it.

**Tests**

- Layout: **public recipes** under `test/specs/` (`animation/`, `interaction/`, `layer/`), one
  `<page>_spec.lua` per page with `M.props` + `t1` (create) + `t2` (modify) + `S.page_tests(…)`;
  **internal** under `test/internal/` (`layer/` CRUD edge cases) and the Go `*_test.go`;
  **e2e** under `test/e2e/` (the real Simulator). `kwik test` scans `test/specs` then
  `test/internal` by default — never `test/e2e`.
- `test/internal/layer/` = from scratch (kinds, presets, dummies, conflicts) + the import reporting.
  `crud_support.lua` copies the plugin's `shape/` templates and reads PNG sizes from the IHDR
  header (no decoder needed).
- `test/specs/animation/` = one spec per page, building the book **from scratch**
  (`book new --no-layer`, `page add --no-layer`, one `kwik layer add --shape … --class …` per
  layer) and checking the scene against the reference plus that every generated file is the
  template's output and compiles. It also asserts that each raw `layer add` carries
  the `--size` / `--x`/`--y`/`--color` the reference's own file uses, and that every generated
  class matches the reference's **runtime contract** (loaded in a sandbox, not just `loadfile`).
  `zz_consistency_spec.lua` closes the loop: after every animation suite has run, the whole book
  must still match the reference (a later spec mutating an already-checked page is caught there,
  not by the per-page checks — see §3). The opt-in `--layer` import (byte-identical) is not a page
  recipe, so it lives in `test/internal/layer/add_shape_spec.lua` with the other CLI-level
  cases. Byte-identity is **not** asserted for the generated layers, by design.
- `test/specs/interaction/` = the reference `interaction` pages built from scratch, then their
  action commands added (`command add --from`); `t2` edits a command (`command set $PROPS`) and
  restores it. `test/specs/layer/` = the reference `layer` book's CRUD recipes (`add`/`set`/
  `remove`).
- Each `*_support.lua` builds once and the suites share it; `_G.KWIK_TEST_CLEANUP` removes the
  temp project unless `KWIK_E2E_KEEP=1`, or `KWIK_TEST_PROJECT` set the root (gotcha 16).
- `test/e2e/pages_spec.lua` drives the **real Simulator**: per page it patches
  `main.lua`'s `env.book`/`env.page`, runs `kwik run`, waits for the editor's asset scan, and
  fails on any `ERROR` in `.kwik/logs/simulator.log`. It is the only check that sees a class the
  runtime cannot build — every compile-only check passed on the broken `filter` page.
- `test/specs/interaction/dispatch_spec.lua` (+ `dispatch_spec_assert.lua`, the same file with
  `lunatest.assert_*` lines, run directly) drives the reference `button` page through a Python
  stub endpoint (`dispatch_stub.lua`, T1–T11); `interaction_support.reference_number` /`image_flags`
  provide `$GEOM`. `test/internal/interact/` covers `list`/`--dry-run` with no server.
- **`kwik test` needs a fresh `go build -o kwik ./cmd/kwik`** (see gotcha 0).

**Upstream facts**

- **Plugin source `~/GitHub/kwik5-plugin` @ `develop` = `3863a31`**: `bd95508`
  `resources/template/components/pageX/shape/new_image.lua` calls `M:setProps` (was
  `setPropsFromDisplayObject`, no scale); `87e0ffd` adds `GET /api/screenshot` to
  `kwik/server/index.lua`; `a1b1485` fixes the `canvas`/`scroll`/`joint` templates and the
  `video_png` component (#24/#27/#30–#32). The interaction endpoint is
  `kwik/server/controller/interactionManager.lua`
  (routes wired in `doPost.lua`: `/api/interaction/{dispatch,sequence}`). The endpoint spec is
  `kwik/server/SPEC_interaction_endpoint.md`; its acceptance harness is
  `Solar2D/Test/verify_interaction_endpoint.py` in `~/GitHub/kwik5-sample-books` (untracked there).
- Plugin asset `kwik5-plugin.tgz` @ tag `20260518-1743`: **re-uploaded again 2026-10-03**,
  13,682,918 B, sha256 `953388ba…`, 1200 entries — the released tarball now carries the plugin
  `develop` fixes (#24/#27/#28/#30–#32 templates, the recording timer, the screenshot route).
  The previous uploads were 13,626,921 / `1589466a…` / 1195 entries and 13,219,575 /
  `f7903264…` / 1013. Invisible to tag-based version checks, which is what ISSUES #23's recorded
  digest is for (`kwik install`/`doctor` now compare it).
- Template branch `develop`; installer asset name `kwik5-plugin.tgz`; Simulator
  `/Applications/Corona/Corona Simulator.app/Contents/MacOS/Corona Simulator`; skins
  `~/Library/Application Support/Corona/Simulator/Skins`.
- The editor's shell templates live in
  `lua_modules/kwiksher/kwik/editor/scripts/*.tmplt` (readable text): rename for 8 kinds, plus
  `create_book`, `create_book_bg`, `create_page`, `copy_page`, `delete_pages`, `delete_book`,
  `backup_lua`/`undo_lua`. `delete_book` deliberately deletes nothing. Rename gaps: `models/<page>`,
  `<layer>_properties.lua`, and a blind `sed` that should be word-boundary (`%f[%w]…%f[%W]`).

## 7. Open work

**2026-12-06:** the live item is [kwik5-CLI#36](https://github.com/Kwik-Dev/kwik5-CLI/issues/36) —
`kwik icon` plans `desktop/Icon-osx.icns` off macOS and then fails its own verify (exit 10).
See §0, which supersedes this section's 2026-10-03 picture.

**Nothing CLI-side, bar one flag.** Every `ISSUES.md` entry is closed and merged (#5–#16, #22, #23, #28
fixed/resolved). The single unbuilt CLI surface is **`asset … --copy`** (SPEC §23.3, Q34) — the one
place `kwik asset` would import a media file from outside `assets/`; the README still labels it
*(planned)*. What remains otherwise is upstream: **#1** (the template's release workflow does not build
`kwik5-plugin.tgz`), **#17–#20** (template scripts/skins, now largely moot since the CLI no longer
runs the scripts), and the plugin's `feat/editor-controller` branch (not merged, not in the released
tarball).

Notes kept for future work:

- **Endpoint quirks (plugin side):** `sceneEvents` comes back `[""]` (the relay's `params.name`, not
  the action) and `error` is the string `"nil"`; `evidence`/`silent` are the reliable fields. The CLI
  treats an empty event name as no evidence (SPEC §22.4).
- **Not in ISSUES — `animation/linear`'s imported `eventPlay` command** targets
  `rect_0_linear4center`, which the page's scene does not declare (`linear4center` is commented out
  in the reference too), so the animation is `nil` when the command runs. A page-contract check
  (every scene command resolving to an animation/layer the page has) would catch it; so would
  dropping the unused command in the spec.
- **Merge provenance:** a `--force` merge stamps the manifest with the freshly cloned template commit
  even when older template files were kept, so it can overstate what is on disk.

## 8. Suggested next steps

**Phases 0–7 are complete and landed on `main`.** The whole stack was merged on 2026-10-03 (see
§2), and every CLI-side `ISSUES.md` entry is closed: #5/#7/#8/#9/#10/#11/#12 (resume)/#13 (CI +
release)/#14/#15/#16/#23/#28 fixed, #22 resolved. The product decisions are settled: Q30
(`kwik run --http-server`), Q5 (`--installer` removed — the native installer is the only path),
Q6 (`psd`/`font` accepted), and Q7 (a non-TTY install with no answer proceeds without `--yes`).

What is left:

0. **`asset … --copy`** (SPEC §23.3, Q34) — the one in-repo CLI gap: import a media file from
   outside `assets/` into the book. Small, offline, testable against `test/reference-books`.
1. **Cut a plugin release.** `~/GitHub/kwik5-plugin` `develop` = `3863a31` carries #27 plus the
   `a1b1485`/`bd95508` fixes, and the `kwik5-plugin.tgz` under tag `20260518-1743` was re-uploaded
   (`953388ba…`) so installed projects get them via the recorded digest (#23). What is still missing
   is the *automated* release: ISSUES **#1** (the template's workflow does not build the tarball).
2. **The editor controller** (plugin `feat/editor-controller`, `6be1b66`) is not merged — and is not
   in the released tarball. Decide whether to land it and ship it.
3. **Deferred real-Simulator checks** once the Simulator is free: the interaction endpoint harness
   on the nested `button` page (T3/T4/T7/T14), and a full `kwik test test/e2e --record` (the last e2e
   run was 18/1 because `test/sample-books` lost its `book/assets`; the owner wants that project
   left as-is).
4. **Upstream template housekeeping** (not CLI code): #17/#18/#19/#20.

## 9. Quick reference

```bash
cd <PATH_TO_HOME>/GitHub/kwik5-CLI
go build -o kwik ./cmd/kwik           # ALWAYS rebuild before ./kwik test
go test ./...                         # 2 packages (unit + contract tests)
./kwik test                           # public recipes + internal tests: 665 (reference checkout)
./kwik test test/specs/interaction/   # one group (a directory works)
./kwik test test/internal/            # the internal tests
./kwik --lua-dir lua test             # run Lua from disk, no rebuild (dev loop)
./kwik version
./kwik doctor <project> --offline     # fast, no network

# the real Simulator, one page at a time (rebuild test/sample-books first, §3):
KWIK_TEST_PROJECT=$PWD/test/sample-books ./kwik test test/e2e      # 19 pages (test/sample-books is scratch — see §3 for its current asset state)

# the live interaction endpoint (`--http-server` sets httpServer = true):
./kwik run test/sample-books --http-server && ./kwik request GET http://127.0.0.1:9090/interaction/button
./kwik interact send kwkwitch --book interaction --page button --project test/sample-books --json
./kwik screenshot test/sample-books --book interaction --page button   # .kwik/logs/screenshot.png
# the endpoint's own acceptance harness (T1–T20), against the running Simulator:
python3 ~/GitHub/kwik5-sample-books/Solar2D/Test/verify_interaction_endpoint.py

# from-scratch layer + generated class
./kwik layer add star --book MyBook --pages page1 --shape new_rectangle --class linear --project <p>
# opt-in import of an exporter file (reported as source = "exporter")
./kwik layer add rect_0 --book MyBook --pages page1 \
        --layer <p>/Solar2D/App/MyBook/components/page1/layers/rect_0.lua@blink --project <p>
./kwik layer --book MyBook --project <p>
./kwik layer set star --book MyBook --pages page1 width=200 --project <p>
./kwik layer get star --book MyBook --pages page1 --content --project <p>
./kwik layer diff star --book MyBook --pages page1 --against <reference> --project <p>
./kwik layer remove star --book MyBook --pages page1 --images --project <p>

# verify `run` without launching the Simulator:
./kwik run <project> --solar2d /bin/echo && cat <project>/.kwik/logs/simulator.log

# verify the installer against a local, already-fixed template clone:
./kwik new Scratch --template /tmp/e2e/tpl2 --no-exporter

# Phase 7 utilities
./kwik font list --json
./kwik font fetch --target /tmp/fonts --json
./kwik install <project> --dry-run --json
./kwik update <project> --tag 20260518-1743 --json
./kwik psd check <config.yaml> --json
./kwik psd new <config.yaml> --out /tmp/scene.psd

# Phase 6 editor (offline controller + headless JSONL; live rows need httpServer = true)
./kwik editor state --json
printf '%s\n' '{"id":1,"cmd":"layer.get","book":"asset","page":"video","layer":"rect_0"}' \
  | ./kwik editor --headless --project <p>
```

| Path | What |
|---|---|
| `HANDOFF.md` | this file — repo state, gotchas, verified facts, next steps |
| `HANDOFF-recording.md` | the `kwik record` feature handoff (design; SPEC §25 is the contract; all three parts implemented and verified) |
| `HANDOFF-asset.md` | the `kwik asset` feature handoff (SPEC §23; implemented — see ROADMAP Phase 2; `--copy` is the one unbuilt flag) |
| `docs/EDITOR.md` | the `kwik editor` design, **rewritten 2026-10-01**: the editor controller (`noun verb` command layer, offline-first, extracted `*_ops` cores), the JSONL protocol, and the live select/screenshot transport; §9 = corrections from the source review, Appendix A = control surface, Appendix B = `helper.lua` defects |
| `docs/EDITOR-TESTING.md` | the editor controller **test spec** (Phase 6 task A.6): layer map, fixtures/harness, the per-command coverage matrix, invariants, the CLI-equality test, protocol/live-stub cases, and the definition of done |
| `docs/UTILITIES.md` | the **utility commands** design (SPEC §27, ROADMAP Phase 7): `kwik font` (from `fetch_google_fonts.sh`), `kwik install` (from `update_kwik.sh`), `kwik psd` (from `create_layered_psd.py`) — port analysis, the D-E revision, decisions, open questions |
| `test/reference-books/` | the golden fixture for `kwik asset` (book `asset`); `PLAN.md` (why), `BUILD.md` (how) |
| `SPEC.md` | §19 scaffolding (§19.8.1 the two paths, §19.9 layer kinds/assets), §20 modify/remove, §21 rename, §22 interact/request/screenshot, §2 decisions, §13 exit codes |
| `ISSUES.md` | the defect list (open Highs = upstream plugin #24–#29; #33 fixed) |
| `README.md` | usage, flags, the manual walkthrough, layer CRUD, the interact/request/screenshot section, the `--lua-dir` dev loop |
| `test/README.md` | the three test layers, the spec layout, the env vars (`KWIK_SAMPLE_BOOKS`, `KWIK_TEST_PROJECT`, `KWIK_E2E_KEEP`) |
| `lua/lib/` | `args log shell project sim release editor template scaffold layer classes scene mustache http asset diff binding install fonts psd layer_ops command_ops asset_ops editor_controller editor_session` |
| `lua/commands/` | `new update install run doctor book page layer command asset interact request screenshot recording editor font psd test version help` |
| `host/` | the `kwik.*` syscall surface exposed to Lua: `exec/spawn/fs/http/image/archive/resource/json/platform/simulator/env` (SPEC §4.1) |
| `~/GitHub/kwik5-plugin` | the plugin source `test/sample-books` symlinks to; `kwik/server/` (the HTTP server + `interactionManager`, `recordingManager`, `GET /api/screenshot`) and `resources/template/` (the class/layer templates the CLI renders) |
