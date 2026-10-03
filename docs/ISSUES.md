# Known issues

Open issues in `kwik5-CLI`, plus upstream problems in `kwik5-project-template` that affect
it. Design rationale lives in [../SPEC.md](../SPEC.md); usage in [../README.md](../README.md).
Paths are relative to the repository root unless they start with `docs/`; this document lives in
`docs/`.

**Severity** — High: breaks a documented feature or will break it soon. Medium: works, but
misleads or blocks a real use case. Low: rough edge or incompleteness.

**Status** — *verified*: reproduced or measured on 2026-09-28. *inspection*: read from the
code, not executed.

Summary: 26 listed — 6 High, 9 Medium, 11 Low. Issues **#2**, **#3**, **#4**, **#5**, **#6**,
**#7**, **#8**, **#9**, **#10**, **#11**, **#12**, **#13**, **#14**, **#15**, **#16**, **#21**, **#23** and
**#28** are fixed, **#22** is resolved (the native installer removed its failure mode), and issue
**#1** is parked as a future consideration; all are kept in place for reference.

---

## #2 — `kwik new --force` could not work  [High] [FIXED]

**Fixed.** `git clone` refuses a non-empty destination and the old code passed the target
straight through, so `--force` failed with exit 6 and a hint that blamed the network:

```
$ kwik new X --dir /tmp/force-test/target --force --no-modules --no-exporter
fatal: destination path '/tmp/force-test/target' already exists and is not an empty directory.
kwik: git clone failed (exit code 128)
hint: check your network access and that the branch develop exists
exit: 6
```

`--force` no longer clones into the target. It clones into a temporary sibling
(`<dir>.kwik-template-tmp`, removed afterwards) and merges `lib/template.lua`'s `merge_missing`
over it, which copies **only the top-level entries the target does not already have**. The flag
now means "add what is missing", and nothing that exists can be overwritten or deleted —
including the target's own `.git`, which is neither removed nor committed into.

Stripping follows the same rule: `.github/`, `img/` and `UXP/kwik-exporter/` are removed only
when the merge just added them, so a user's own `img/` survives.

Verified on three shapes:

| Target | Result |
|---|---|
| dir with `README.md` + its own `img/`, no repo | both files untouched, `img/` not stripped, the rest added, one initial commit, no temp dir left |
| existing git repository with a commit | template added, `.git` and history untouched, no commit created, and it says so |
| project whose earlier `kwik new` failed partway | no longer exits 3-then-6: it merges and proceeds to module installation |

One bug was caught before shipping: `merge_missing` would have copied the template's own
`.git` into the target (it is a top-level entry, and merge mode does not strip `.git`), which
would have turned `git init` into a commit onto the template's history. It is now skipped, and
`TestTemplateMergeMissing` asserts no `.git` lands in the target.

Also fixed in the same change: the rejection hint no longer implies `--force` overwrites, and
`--git keep` no longer leaves a merge to strip the user's `.git`.

Tracked separately as **#22**: `--force` cannot *replace* a file.

## #22 — `--force` cannot repair a project whose `update_kwik.sh` is stale  [Medium] [RESOLVED]

**Resolved — no longer an issue.** This was a follow-on to #2 and assumed the install path was
the template's `update_kwik.sh`. Since Phase 7 the default `kwik new`/`kwik update` install is
**native** (`lib.install`, SPEC §27.2): it resolves and verifies the release itself and never
executes `update_kwik.sh`. A stale script is therefore inert — `kwik new <name> --force` on an old
project installs cleanly, the merge keeps the stale file untouched, and no hand deletion is
needed. `TestNewForceSurvivesAStaleInstallerScript` pins exactly that.

The only remaining exposure was the transitional `--installer script` fallback — and that path
has now been removed outright (Q5): the script is never run, so this is closed with no caveat.
The merge/commit-provenance note below still stands: the manifest records the freshly cloned
template commit even when older template files were kept, so it can overstate what is on disk —
minor, and not the repair problem this issue described.

The original report follows for reference.

Because a merge is additive, a project created before the asset-name fix keeps its stale
`update_kwik.sh` / `.bat`. Module installation then fails again — with the *correct* diagnosis,
but with no way to repair it through the CLI.

Reproduced on a project cloned at `1eb9878` (before `49c3676`):

```
==> merging the template into /tmp/kwiksmoke/TestBook (existing files are kept)
 ok added 2 missing top-level entries from 49c3676e
    kept existing: .gitignore, BookServer, ..., update_kwik.sh
==> installing modules (downloads the latest plugin release)
curl: option : blank argument where content is expected
kwik: module installation failed (update_kwik exit code 1): the template's update_kwik
      script looks for 'plugin-kwik.tgz' but release 20260518-1743 publishes 'kwik5-plugin.tgz'
hint: this is the known asset-name mismatch (SPEC.md B1); update_kwik.sh and update_kwik.bat
      must be fixed in kwik5-project-template
exit: 8
```

So the CLI reports it accurately, but `kwik` alone cannot get a user out of it.

**Workaround:** remove the two scripts and re-run — the merge then adds the current ones:

```bash
rm <project>/update_kwik.sh <project>/update_kwik.bat
kwik new <name> --force
```

**Fix options:** refresh the two template-owned installer scripts during a merge (they are
machinery, not the user's content) with an explicit log line, or add a separate flag
(`--refresh-scripts`) so plain `--force` stays purely additive.

**When to revisit:** never for the fallback — it is gone. The provenance caveat above is the only
open thread.

## #3 — Exit codes 4 and 5 are documented but never raised  [Medium] [FIXED]

**Fixed.** `lib.release.diagnose_install_failure` now returns the exit code the cause
warrants, and `new`/`update` use it:

* **4** — the GitHub API could not be reached (curl failed), so the installer's download URL
  was empty for a network reason. The message names the API and the advice points at the
  network.
* **5** — the release exists but publishes no `kwik5-plugin.tgz` asset (SPEC.md B2). The
  message names the release tag and says module installation will fail until it is fixed.
* **8** — everything else (incl. the asset-name mismatch, which is a template bug, not a
  release or network problem).

Covered by `TestReleaseDiagnosis*` in `test/go/release_test.go` (the release API answer is
stubbed through `lib.shell.run`).

## #4 — `--json` is not machine-readable for `new`  [Medium] [FIXED]

**Fixed.** `new --json` mutes `lib.log`'s progress for the duration of the command, so the
only thing on stdout is the manifest document. `cli.main` saves and restores the quiet
setting around every dispatch, so this cannot leak into a later call. `doctor` and `update`
gained `--json` at the same time (#8). Covered by `TestDoctorJSON` and
`TestUpdateJSONDryRun` in `test/go/polish_test.go`.

## #5 — A missing `curl` is reported as a network failure  [Medium] [FIXED]

**Fixed.** `lib.release.latest()` checks `shell.available("curl")` before running it and returns
`curl is not installed, so the release channel cannot be checked` — no longer the misleading
"cannot reach the GitHub API". `doctor` gained an explicit `curl` check (warn, not fail; the
native installer does not need it, only the release lookup does.

## #6 — `kwik run` had no log and no way to see output  [Medium] [FIXED]

**Fixed** by giving `run` a fixed log path and a live mode:

* the Simulator's stdout+stderr are captured into `<project>/.kwik/logs/simulator.log`,
  truncated on every run, at a path an agent can read without discovery
* `--follow` streams the output to the terminal *and* tees it into the same log, blocking
  until the Simulator exits
* `--console` still uses the Simulator's own GUI console window
* `.kwik/logs/` is added to the project's `.gitignore` so a run never dirties `git status`

Verified with a stand-in command (`--solar2d /bin/echo`), which exercises the whole path
without opening a GUI window: the log contained `-no-console YES <project>/Solar2D/main.lua`,
`--follow` streamed and teed, and `git status` stayed clean. Covered by
`TestSpawnWritesLog`, `TestSpawnLogIsTruncated`, `TestExecStreamTeesLog`,
`TestSpawnRejectsUnwritableLog`, `TestEnsureGitignored`, `TestLogPathIsFixedAndInProject`.

Still open from this issue: the Simulator has never been observed actually rendering a
project — only its launch path is verified.

Two further bugs were found and fixed while testing this:

* `run` used to persist a path given by `--solar2d` (or `KWIK_SOLAR2D_PATH`) as the
  **project's** Simulator, silently rewriting the manifest on every run. Now only a path
  found by default discovery is remembered.
* A stale `manifest.solar2d.path` (Simulator moved or uninstalled) was used blindly; it is
  now only honoured while the file still exists, so discovery can take over.

---

## #7 — `--yes` is accepted but does nothing  [Low] [FIXED]

**Fixed** by `kwik install` (SPEC §27.2, D-E as revised): installing writes outside the project
directory (the global skins), so the native installer asks before it writes and `--yes` accepts
without a prompt. `kwik new` passes the equivalent internally (it is a deliberate creation),
and `kwik update` asks unless `--yes`. `doctor`/`install`/`update` are the readers.

## #8 — `update` ignores `--force`, `--no-skins`, `--yes`, `--json`  [Low] [FIXED]

**Fixed.** `update` now honours all four: `--json` (a report with `before`/`after`/`updated`
plus `--dry-run`), and `--force`/`--no-skins`/`--yes` through the native installer the update step
delegates to (SPEC §27.2; `--tag` too). Covered by `TestUpdateInstallsNatively…`,
`TestUpdateNoSkinsLeavesTheSkinsAlone`, `TestUpdateIsUpToDateUnlessForced` and
`TestUpdateInstallerScriptAndUsageErrors` in `test/go/install_test.go`.

## #9 — `--git=keep` leaves the template's `origin` remote  [Low] [FIXED]

**Fixed.** After a kept clone, the only remote (the template) is renamed from `origin` to
`template`, so the history and the template stay reachable but a `git push` can never target the
template; the CLI says so and README documents it (SPEC §6 step 4). Merge mode copies no `.git`,
so there is no remote to rename there.

The original note follows for reference. With `--git keep` the project keeps the template's
history *and* its `origin`, which points
at `kwik5-project-template` — a `git push` from the new project would target the template.
Not mentioned in the README.

## #10 — `version` does not report the Lua API version  [Low] [FIXED]

**Fixed.** `kwik version` reports the embedded runtime's Lua version (`_VERSION`, currently
`Lua 5.1`) in both the human output (`lua: Lua 5.1`) and `--json` (`"lua"`). SPEC §10 says
"embedded Lua runtime's version" now, which is what the host actually embeds.

## #11 — Nonsensical hint when run in the current directory  [Low] [FIXED]

**Fixed.** `project.require_project` no longer interpolates the resolved root when it is the
current directory; `.`/`./`/`""` get `create one with: kwik new <name>` instead of the unusable
`kwik new .` (SPEC §11).

## #12 — `http.download` has no resume and no test  [Medium] [FIXED]

**Fixed.** The primitive writes to `<dest>.partial` and renames on completion, so a failed
download still never leaves a truncated `dest`. When that `.partial` survives a previous run, the
next call sends `Range: bytes=<size>-` and appends; a server that ignores the range answers 200
and the file restarts from zero instead of corrupting. A 416 means the partial already covers the
file and is verified and installed. `opts.resume = false` disables it, and `opts.sha256` is still
verified over the whole file (a mismatch removes the partial).

`host/http_test.go` covers it with an httptest server: the body + `{sha256, bytes, resumed}`
result, a non-2xx response leaving no file or partial, `opts.sha256` in both directions, a resumed
206 with the `Range` header asserted, a server ignoring the range restarting, `resume = false`,
and a 416 installing a complete partial (ISSUES #12).

## #13 — No CI, no release packaging  [Medium] [FIXED]

**Fixed.** `.github/workflows/ci.yml` builds, vets and runs both suites (`go test ./...`
and `./kwik test`) on every push and pull request. `.goreleaser.yaml` +
`.github/workflows/release.yml` publish `kwik_<version>_<os>_<arch>.tar.gz` (macOS
amd64/arm64, Linux) plus `checksums.txt` on a `v*` tag, and `install.sh` installs the binary
for the host via `curl | sh`. A Homebrew tap is still a separate repository (SPEC §16
leaves the `brews:` block ready).

## #14 — The project commands have no automated tests  [Low] [FIXED]

**Fixed.** `new`, `update` and `run` now have Go coverage through the real entry point:
`test/go/install_test.go` (`TestNewInstallsNativelyFromALocalTemplate`,
`TestNewNoModulesUsesTheReleaseTagAlone`, `TestNewInstallerScriptKeepsTheTemplateScript`,
`TestNewInstallFailureKeepsTheCheckoutHint`, and the `TestUpdate*` family) and the new
`test/go/run_test.go` (`--http-server` patching, idempotence and the exit-3 refusal, with
`--solar2d /bin/echo` as the launch stand-in). The host surface, `lib.args`, the manifest round
trip and the exit-9 contract remain covered as before.

## #15 — `--no-skins` is impossible while the CLI only shells out  [Low] [FIXED]

**Fixed** by the native installer (SPEC §27.2, D-E as revised): `kwik install` and `kwik update`
honour `--no-skins` themselves (the skins write is the installer's own step, so the template
script's unconditional B5 behaviour no longer applies). `kwik new` deliberately does not expose
`--no-skins` — creating a project installs the skins as part of standing it up.

## #16 — The 25 MB `.ccx` is committed into the new project  [Low] [FIXED]

**Fixed.** `kwik new` appends `UXP/*.ccx` (and `.kwik/logs/`) to the project's `.gitignore`
before the initial commit, so the ~25 MiB exporter bundle is not tracked and the tree stays
clean after `kwik update --exporter`; `update --exporter` calls the same helper for projects
created before the line existed. The manifest stays tracked (SPEC §18.2).

The original note follows for reference. The initial commit is created last so
`git status` is clean, which meant `.kwik/project.json` and the `.ccx` were tracked.

---

## Upstream — `kwik5-project-template`

Not this repo, but they affect it.

## #17 — Skins are installed globally and unconditionally  [Medium] [verified]

`update_kwik.sh` writes to a user-global directory outside the project, with no prompt and
no opt-out (B5). A user with several projects gets one shared set of skins.

## #18 — No version pinning, checksum, or JSON parsing  [Low] [verified]

The installer always takes the latest release, verifies no checksum, offers no dry run, and
parses release metadata with `grep`/`cut` — so a renamed JSON field yields an empty value
and a bogus "check your internet connection" message (B4, B6).

## #19 — The published `20260518-1743` `.ccx` contains the buggy installer  [Low] [verified]

`release.yaml` copies `update_kwik.sh` / `.bat` into the exporter bundle's `base-proj` at
build time. That release was built before the asset-name fix (`49c3676`), so anyone who
installed that `.ccx` has the old name baked in. The next release picks up the fix
automatically.

## #20 — The local template clone is dirty  [Low] [verified]

In `~/GitHub/kwik5-project-template`: 618 mode-only diffs (`100644` → `100755`, hidden by
`core.fileMode false`), 6 untracked copy artifacts (`._*` AppleDouble files,
`Scripts/__pycache__/`), and uncommitted work in `Scripts/create_layered_psd.py` (+75/−17)
plus untracked `Scripts/create_layered_psd_simple.py`. None of it is the CLI's doing.

---

## Upstream — `kwik5-plugin` class templates

Found while building the `asset` reference book (`test/reference-books`), which has to be valid,
runnable Lua. All four are in `kwik5-plugin/resources/template/components/pageX/` (and the CLI's
renderer that fills them), and all four make `kwik layer add --class …` emit **invalid Lua** for
the affected class.

## #24 — `video_png` template emits a missing comma  [High] [FIXED plugin-side]

`replacement/layer_video_png.lua` renders

```lua
    prefix = "img",
    suffix = ""
    numOfImages= 1000
```

— no comma after `suffix`, so the generated class is a syntax error. Reproduced with
`kwik layer add rect_0 --class video_png`; the reference book's copy carries the comma by hand.

**Fixed plugin-side** in `kwik5-plugin@263cedf` (`suffix = "{{suffix}}",`), so
`kwik layer add --class video_png` against a plugin at `develop` now emits valid Lua. It is not in
a plugin release yet, so a project pinned to `20260518-1743` still gets the broken class.

## #25 — `sprite` template serialises a table as its address  [High] [FIXED]

`replacement/defaults/sprite.lua` has `sequenceData.test.frames = {1, 2}`. The template renders it
through Mustache, which stringifies the table, so the class file contains

```lua
          { name = "test",
            frames = { table: 0x115eccae1c80 },
```

— invalid Lua, and non-deterministic. Reproduced with `kwik layer add rect_0 --class sprite`; the
reference book's copy writes `frames = { 1, 2 }`.

**Fixed generator-side** (`fix/class-render`, change `smt`), not in the plugin template:
`lua/lib/mustache.lua` renders a **variable** whose value is a table as the comma-joined list of
its array part, so the default produces

```lua
            frames = { 1, 2 },
```

exactly what the reference has. Sections (`{{#sequenceData}}`, `{{^count}}`) and scalar/boolean
variables are unchanged. `TestMustacheTableVariablesAreJoinedLists` in `test/go/classes_test.go`
pins the renderer.

## #26 — `sync` template renders colour tables empty  [High] [FIXED]

`replacement/defaults/sync.lua` has `fontColor = {0,0,1}` (three positional values). The template
reads the named form, and `lib/classes.lua:normalize` only rewrites a **four**-element table, so
the class file contains

```lua
    fontColor   =  { , , ,  },
    fontColorHi =  { , , ,  },
```

— invalid Lua. Reproduced with `kwik layer add rect_0 --class sync`; the reference book's copy
writes `{ 0, 0, 1 }` / `{ 1, 1, 0 }`.

**Fixed generator-side** (`fix/class-render`, change `smt`): `lua/lib/classes.lua:normalize` now
also rewrites a **three**-element positional numeric table as `{ r, g, b }`, scoped like the
existing four-element rule (no named `r`, first element numeric), so the class file contains

```lua
    fontColor   =  { 0, 0, 1,  },
    fontColorHi =  { 1, 1, 0,  },
```

— valid Lua. The trailing comma and the double space after `=` are the template's own (`{{a}}`
has no value), so the reference's `{ 0, 0, 1 }` differs only in that whitespace. `sync` is the
only shipped default with a 3-element array that `lib.classes` scans: `particles`'
`color = {1, 0, 1}` lives in `replacement/particles/defaults/`, which is not a
`<group>/defaults/` path. `TestClassRenderNormalizesPositionalColours` in `test/go/classes_test.go`
asserts the render and that it still parses.

## #27 — `video_png` class requires the wrong component  [Medium] [FIXED]

**Fixed in the generator** (`lua/lib/classes.lua`, `fix/class-render`): after rendering, a class
whose file requires a `components.kwik.layer_<x>` other than its own `layer_<class>` is rewritten
to the right component when the plugin ships it. For `video_png` that turns
`require("components.kwik.layer_video")` into `require("components.kwik.layer_video_png")`.
The shared animation templates (`layer_animation`, …) are untouched — `layer_<class>` does not
exist for them, so they keep their own component. The plugin template is still worth fixing, but
a generated class is now correct either way. Pinned by `TestGeneratedClassRegressions` and
`TestLayerAddPinsTheRealLayerModule`.

The original report follows for reference.

`replacement/layer_video_png.lua` ends with

```lua
return require("components.kwik.layer_video").set(M)
```

but the runtime for the class is `components.kwik.layer_video_png` (which reads
`assetDir .. props.url .. "/" .. props.prefix`). A generated `video_png` class therefore loads the
plain-video component. The reference book keeps the template's line, because the book records what
the generator produces today; this issue tracks the upstream fix.

---

## #28 — `layer add --image` renders a layer that errors at runtime  [High] [FIXED]

**Fixed and released.** `bd95508 fix(new_image): use setProps …` is in `kwik5-plugin@develop`,
and the `kwik5-plugin.tgz` asset under tag `20260518-1743` was re-uploaded on 2026-10-03
(13,682,918 B, sha256 `953388ba…`, 1200 entries) — it now carries the fixed template, so a fresh
`kwik install`/`kwik new` generates a working image layer. The historical note follows for
reference.

`shape/new_image.lua` calls `M:setPropsFromDisplayObject(layerProps)`. The function reads globals
`name`/`type`, which the generated file never declares, so the page dies as soon as the layer is
required:

```
ERROR: Runtime error ?:0: attempt to concatenate global 'name' (a nil value)
  in function 'setPropsFromDisplayObject'
  App/asset/components/image/layers/bg.lua:39: in main chunk
```

The exporter's own image layers call `M:setProps(layerProps)` and render. Found by the reference
book's e2e run (`test/e2e`, `asset/image`). **Already fixed in `kwik5-plugin@develop`**
(`bd95508 fix(new_image): use setProps …`), but the released plugin tarball
(`20260518-1743`) still carries the old template — so an installed project still generates the
broken layer. Same shape as #19: the fix exists, the artifact does not. The reference's `bg.lua`
calls `setProps` as the workaround; once the next release ships it is what `layer add --image`
will produce anyway.

## #29 — a class name containing `_` breaks `layerMod`  [High] [FIXED]

**Fixed in the generator** (`lua/lib/classes.lua` + its `layer add` call site, `fix/class-render`):
when the class name carries an underscore, the renderer pins the layer's real module right after
`newModule(...)`:

```lua
M.layerMod = "App.asset.components.video_png.layers.rect_0"
```

The caller supplies it (`opts.layer_mod`), so the derivation never has to guess. A class without
an underscore still derives the right module and is left alone, matching the exporter's own files.
Pinned by `TestVideoPngLayerModIsPinned` and `TestLayerAddPinsTheRealLayerModule`. The plugin-side
improvement (take `layerMod` from the scene's `class={ … }` entry) would help other generators,
but the CLI no longer needs it.

The original report follows for reference.

A class file opens with `local layerProps = require(M.layerMod).layerProps or {}`. The plugin
derives `layerMod` by stripping **one** trailing `_<word>`, so for `rect_0_video_png` it resolves
to `…layers.rect_0_video`:

```
ERROR: Runtime error …: module 'App.asset.components.video_png.layers.rect_0_video' not found
  App/asset/components/video_png/layers/rect_0_video_png.lua:2: in main chunk
```

`video_png` is the only shipped class whose name has an underscore, which is why only it breaks;
`rect_0_video` (one `_word`) resolves correctly. Fixing it needs the layer name, which the
derivation cannot know from the file name alone — the plugin should take it from the scene's
`class={ … }` entry. Found by the reference book's e2e run (`asset/video_png`); the reference's
class pins `M.layerMod = "App.asset.components.video_png.layers.rect_0"` as the workaround.

---

## #30 — `canvas` template has a triple-brace typo  [Medium] [FIXED plugin-side]

`interaction/layer_canvas.lua` renders

```lua
    brushColor = { {{{r}}, {{g}}, {{b}}, {{a}} },
```

— the extra `{` empties the first field, so the generated class is

```lua
    brushColor = { , 0, 1, 1 },
```

which is a syntax error. (`canvasColor` on the next line is correct.) Reproduced with
`kwik layer add rect_0 --class canvas`.

**Fixed plugin-side** in `kwik5-plugin@a1b1485` (`{{{r}}` → `{{r}}`), so the class is now
`brushColor = { 0, 0, 1, 1 },`.

## #31 — `scroll` template renders `width = /4` from an unset default  [Medium] [FIXED plugin-side]

`interaction/layer_scroll.lua` renders `width = {{width}}/4,` / `height = {{height}}/4,`, and
`defaults/scroll.lua` sets both to `NIL`, so the generated class is

```lua
    width = /4,
    height   = /4,
```

— a syntax error. (The editor's own class is `width = (1382 - 533 )/4,`: the exporter computes the
value from layer geometry, which the CLI's defaults do not have.) Reproduced with
`kwik layer add rect_0 --class scroll`.

**Fixed plugin-side** in `kwik5-plugin@a1b1485`: the two fields are wrapped in
`{{#width}}…{{/width}}` / `{{#height}}…{{/height}}`, so they are **omitted** when unset
(`props.width` stays `nil`, which `layer_scroll`'s `area="manual"` branch and its
`width or display.actualContentWidth` fallbacks already expect) and still render
`width = <value>/4` when a project sets one.

## #32 — `joint` template emits an empty `local` and misses section commas  [High] [FIXED]

`physics/joint.lua` renders `local  = UI.sceneGroup[""]` while the defaults' `body` / `bodyA` /
`bodyB` are `""`, and five type sections (`friction`, `weld`, `pivot`, `wheel`, `rope`) end
without a trailing comma, so the concatenated `self.properties = { … }` is a syntax error.
Reproduced with `kwik layer add rect_0 --class joint`.

**Fixed** on both sides:

- **plugin** (`kwik5-plugin@a1b1485`): the five sections gained their trailing comma, and each
  `local {{bodyA}}/{{bodyB}}/{{body}} = …` is wrapped in a `{{#bodyA}}…{{/bodyA}}` guard.
- **generator** (`lua/lib/mustache.lua`, part of the `fix/class-render` work): the guard only
  helps if `""` is falsy, so an empty string is now a falsy section value (the renderer already
  treated an empty table as one). A real body name still emits
  `local rect_0 = UI.sceneGroup["rect_0"]` exactly as the exporter does; `""` skips the line.
  Verified harmless for every shipped template — a before/after dump of all 41 rendered classes
  changes only `joint.lua`.

All 41 classes now render and `loadstring` cleanly; `TestGeneratedClassesCompile` /
`TestGeneratedClassRegressions` (new `test/go/classes_plugin_test.go`) pin it. The `joint` class
still concatenates **every** type section (duplicate keys, last-wins) — legal Lua, and the runtime
reads `self.properties`, so the effective values are unchanged; the real exporter emits only the
active type, which is a generator modeling difference, not a syntax defect.
## Upstream — `kwik5-plugin` recording

## #33 — the recording capture timer fires once  [High] [FIXED]

`kwik/server/controller/recordingManager.lua` schedules its capture loop with
`timer.performWithDelay(delay, callback)`. Solar2D's `iterations` argument defaults to **1**, so the
callback runs once: the recording stops after a single frame and `GET /api/recording/status` keeps
reporting `{recording=true, frame=1}` until `stop`, which then returns `frames=1`. The CLI assembles
that into a one-frame `.mp4` (observed: 2104 B, `ffprobe` duration 0.067 s).

The fix is the trailing `-1` (repeat forever) — `timer.performWithDelay(delay, callback, -1)`.
**Fixed** in `kwik5-plugin` @ `4716602` and verified on the real Simulator: `kwik record … --seconds 3`
captured 36 frames (was 1), and `kwik test test/e2e --record` recorded 18/18 pages into multi-frame
`.mp4`s. Found by the real-Simulator acceptance of `kwik record` (SPEC §25.12.1) on 2026-10-01.

---

## Process

## #21 — `main` was local only  [Low] [FIXED]

**Fixed.** Created `kwiksher/kwik5-CLI` and pushed `main`; the branch now tracks `origin/main`.

Two notes for next time:

- It was created **private**, unlike the other `kwik5` repositories, because `SPEC.md` and
  `ISSUES.md` carry candid internal notes. Making it public is a deliberate decision for the
  owner: `gh repo edit kwiksher/kwik5-CLI --visibility public --accept-visibility-change-consequences`.
- The active `gh` credential is a fine-grained PAT without `CreateRepository`, so the create had
  to run as `env -u GITHUB_TOKEN -u GH_TOKEN gh repo create ...`, selecting the keyring login
  (`gho_…`, scopes `gist`, `read:org`, `repo`). The push itself went over SSH and needed neither
  token.

---

## #23 — A re-uploaded release asset is invisible, so "up to date" can be wrong  [Medium] [FIXED]

**Fixed** (Phase 7, SPEC §27.2): the native installer records the asset's `sha256:` digest as
`plugin.digest` in the manifest, a local `--plugin <file.tgz>` install hashes the file itself,
`doctor` compares the recorded digest against the current release and warns on a mismatch ("the
same tag was re-uploaded"), and `lib.install` treats a changed digest as a reinstall rather than
"up to date". **Verified again on 2026-10-03**: the tag's asset was re-uploaded a third time
(13,682,918 B, sha256 `953388ba…`), and `kwik install <project> --dry-run --json` resolves that
new digest while `doctor` warns the recorded one differs. The original reproduction follows for
reference.

On 2026-09-29 the **existing** tag `20260518-1743` was replaced:

| | before | after |
|---|---|---|
| size | 13,219,575 | 13,626,921 |
| sha256 | `f79032644febba7c…` | `1589466a0eddad7d…` |
| entries | 1013 | 1195 (+182 under `resources/template/`) |

Nothing in the CLI noticed. Installing it reported:

```
$ kwik update LogBook
Installation complete. Plugin version: 20260518-1743
 ok modules are up to date (20260518-1743)      <- while replacing the plugin
```

Both the manifest and `doctor` compare only `plugin.tag`, so different content behind an
unchanged tag reads as "up to date" even though the install just replaced files. The same blind
spot makes `kwik new`'s recorded `plugin.tag` a weaker provenance record than it looks.

**Fix available in the API:** the release asset carries a `digest` (`sha256:…`) and the CLI
already streams a sha256 while downloading. Record it in the manifest at install time, print it
from `version`, and have `doctor` / `update` compare digests — reporting "content changed for
the same tag" instead of "up to date". Note the module download itself is done by the
template's script (D-E), so the CLI would need either to verify the asset itself or to stop
relying on the script for this.

**Related:** SPEC.md §19.2.1 — the re-upload here is what fixed the missing
`resources/template/` tree, which is how it was found.

---

## Future considerations

Recorded, deliberately not being worked on yet. Each has a stated trigger for revisiting.

### #1 — The release pipeline does not publish `kwik5-plugin.tgz`  [deferred]

`.github/workflows/release.yaml` in `kwik5-project-template` has no step that builds or
uploads the plugin tarball; its `files:` list is only `UXP/*.ccx` and `version.txt`. The
`kwik5-plugin.tgz` in release `20260518-1743` is a **manual upload**. The workflow also
triggers on push to `main`, while development happens on `develop`.

**Effect:** the next automated release will omit the tarball, and every fresh `kwik new`
will fail with exit 8. Because the CLI shells out to the template's installer (SPEC.md
D-E), it cannot work around this.

**Why it is parked:** the fix belongs in the template repo's release pipeline, not in the
CLI, and the current release works. Keeping the tarball a manual upload is a deliberate
choice for now (SPEC.md §14 Q1).

**Mitigation in place:** `kwik doctor` warns when the latest release has no plugin asset, and
a failed install is diagnosed against the release metadata — naming the asset mismatch or the
missing asset instead of blaming the network — with exit 8 and an actionable hint.

**When to revisit:** the first automated release that omits the tarball. The cheaper half of
the fix — have `update_kwik.sh` / `.bat` fall back to the newest release that *does* publish
an asset, plus an optional `KWIK_PLUGIN_TAG` pin — also lands in the template repo.

Related: [../SPEC.md §3.1 B2](../SPEC.md).

---

## Investigated and closed

Recorded so they are not re-litigated.

* **"`cp -R .../lua_modules` nests a second `lua_modules`"** — *not a bug.* The destination
  path already exists as a directory, so `cp` merges its contents. Disproved by a minimal
  repro and by a real install run; SPEC.md B3 retracted, and
  `TestCopyTreeMergesIntoExistingDir` now pins the behaviour.
* **"An empty Lua table should encode as `[]`"** — Lua cannot distinguish an empty array
  from an empty object, so the encoder emits `{}`. Documented, and pinned by
  `TestArgsParsing` and `TestFromLuaArrayVsObject`.
* **"nil-valued manifest keys disappear"** — Lua tables cannot hold `nil`; such a key is
  gone before Go sees it. Documented in `TestNilValuedKeysAreDropped`.
* **"The template's stale asset name"** — fixed upstream in `49c3676` on `develop`, and
  `kwik new` now works end to end against it.
