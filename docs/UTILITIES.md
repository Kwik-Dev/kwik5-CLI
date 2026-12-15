# Utility commands — `kwik font`, `kwik install`, `kwik psd`

**Status**: Design, 2026-10-01. **Implemented** — ROADMAP Phase 7.1–7.6 all landed on `main`
(2026-10-03), including the 7.6 test pass. Companion to **SPEC.md §27** (the contract)
and ROADMAP **Phase 7** (the plan). The three commands port three scripts that ship in
`Kwik-Dev/kwik5-project-template`:

| source script | command |
|---|---|
| `Scripts/fetch_google_fonts.sh` | `kwik font` |
| `update_kwik.sh` / `.bat` | `kwik install` |
| `Scripts/create_layered_psd.py` | `kwik psd` |

Paths in this document: `$TPL` = `<PATH_TO_HOME>/GitHub/kwik5-project-template`,
`$CLI` = this repo.

---

## `kwik bookserver pack`

`kwik bookserver pack` is the front door; the work is `pack_assets.py` in the bundled **script set**,
and the command only shapes the arguments (it does not re-implement the format). It replaces the template's
`BookServer/compress_assets/` app (a Solar2D program that shelled out to a generated `.command`, so
packing needed the Simulator): it walks `Solar2D/App/<book>/assets/` and writes
`bookshop/<book>/assets.json`, `<assetDir>/<page>.zip` (rooted at `<page>/`) and `bg.png`, with the
`date` / `size` per archive that `isUpdateAvailable()` compares. No `requires`: stdlib only.

---

## 0. Why, and the two decisions this forces

The scripts are part of the template, so a created project already has them — except that
`kwik new` **strips nothing from `Scripts/`**, so today a user runs them by hand. Porting buys:
one CLI surface, real error codes, `--dry-run`/`--json`, sha256 pinning, and removing the runtime
dependency on scripts the CLI cannot control.

Two **locked decisions are contradicted** and need the owner's approval (§2):

- **D-E** — "Module installation shells out to the template's `update_kwik.sh`; the CLI does not
  reimplement it." A native `kwik install` reimplements it. **Approved 2026-10-01: yes, install
  natively, and ask the user for approval before doing it (`--yes` accepts).**
- **§17 non-goals** — "Reimplementing module installation" and "PSD authoring" are listed as
  out of scope. **Approved 2026-10-01: both leave the non-goal list**; PSD authoring becomes a
  bundled-wrapper (D-K), module installation native (D-E revised).

---



## 1. `kwik font` — port of `fetch_google_fonts.sh`

### 1.1 What the script does

`mkdir -p Solar2D/fonts`, then `curl -L` seven files: 4 Roboto (`Regular/Bold/Italic/Medium`) from
`apache/roboto`, 3 Noto Sans JP (`Regular/Bold/Medium`) from `ofl/notosansjp`. It has no error
handling, no checksum, no pinning, and a hard-coded target.

### 1.2 Verified problem — the URLs are dead

The script's base URLs no longer resolve (**verified 2026-10-01**):

| URL | result |
|---|---|
| `github.com/google/fonts/raw/main/apache/roboto/Roboto-Regular.ttf` | **404** |
| `github.com/google/fonts/raw/main/ofl/notosansjp/NotoSansJP-Regular.ttf` | **404** |

`google/fonts` moved Roboto to `ofl/roboto` and now publishes **variable** fonts only
(`Roboto[wdth,wght].ttf` 488,584 B; `NotoSansJP[wght].ttf` 9,589,900 B — both **200**). There is no
static `Roboto-Regular.ttf` / `NotoSansJP-Regular.ttf` at the old paths, and no `NotoSansJP-Regular`
anywhere in `ofl/notosansjp`.

So the port is not a transcription — it needs a **catalog** with real, pinned sources. A naive port
would ship a command that 404s.

### 1.3 Design

**Resolved (2026-10-01): the catalog keeps the script's exact file names** —
`Roboto-Regular.ttf`, `Roboto-Bold.ttf`, `Roboto-Italic.ttf`, `Roboto-Medium.ttf` and the three
`NotoSansJP-*.ttf` — because those names are **pinned by the script** and are the contract the
project's `config.lua`/Solar2D code references. The selectable name is the file stem
(`--font Roboto-Regular`), so it includes `Roboto` explicitly. The catalog source must therefore
serve those **static** files; see §1.4.

A data-driven catalog in `lua/lib/fonts.lua`:

```lua
{ name = "Roboto-Regular", file = "Roboto-Regular.ttf", url = "<pinned>", sha256 = "<…>" }
{ name = "NotoSansJP-Regular", file = "NotoSansJP-Regular.ttf", url = "<pinned>", sha256 = "<…>" }
```

```
kwik font [list] [--json]                       # the catalog: name, file, bytes, source, cached?
kwik font fetch [--font <name>]… [--target <dir>] [--force] [--dry-run] [--json]
```

- **Default target**: resolve the project's book (`--book`, else `env.book`, else the only book) →
  `Solar2D/App/<book>/assets/fonts` (where the asset scan looks, SPEC §23). With no book:
  `Solar2D/fonts` (script parity) and a warning. `--target <dir>` overrides.
- **Downloads** go through `kwik.http.download` with **`sha256`** (the host already verifies it and
  returns `{sha256, bytes}`); a mismatch is **4**, not a silently truncated font.
- **`--font`** accepts a catalog name (the file stem, e.g. `Roboto-Regular`); repeated `--font`
  collects a list (the repo's flag rule); default is every entry. An unknown name is **1** listing
  the catalog.
- **Idempotent**: a file whose sha256 matches is `skipped`; `--force` re-downloads. `changed=false`
  when nothing was written.
- **Offline/no project**: `font list` works anywhere; `font fetch` needs no project if `--target`
  is given.
- **Doctor** gains an optional check: the catalog is reachable and (for a project) the target is
  writable.

### 1.4 The source decision (resolved: script names, pinned static source)

Roboto/Noto Sans JP are now **variable** in `google/fonts`. The command keeps the script's static
file names (above), so the catalog must pin a source that still serves them. Options:

| option | pro | con |
|---|---|---|
| **A. fetch the variable font and write it under `<Family>-Regular.ttf`** | the URL resolves today | the name lies; Bold/Medium collapse; rejected by the “names are pinned” decision |
| **B. pin a pre-migration `google/fonts` commit (or a mirror) that still has the static files** | keeps the exact 4 + 3 static files and names | a commit-pinned raw URL must be chosen and kept |
| **C. fetch the variable font and instance statics with `fonttools varLib.instancer`** | produces real static Regular/Bold/Medium | adds a Python dependency to a command that needs none |

**Resolved: B.** Task 7.1 includes the short spike to find and verify the pinned ref (and its
sha256 per file); the catalog is data, so a later source change is one file. If no stable static
source is found, C is the fallback and `kwik font` gains a `python3` optional dependency
(`doctor` reports it).

**Spike done, implemented 2026-10-01.** Both sources were fetched and verified file by file on
2026-10-01; the names, urls and digests live in `lua/lib/fonts.lua`:

| files | pinned source | static? |
|---|---|---|
| `Roboto-{Regular,Bold,Italic,Medium}.ttf` | `raw.githubusercontent.com/google/fonts/ff11ed91…/apache/roboto/static/` — Roboto **v3.005**, the last statics `google/fonts` published (`4dd6e2b3`, 2023-11-06, removed them and kept only the variable fonts) | yes (no `fvar`) |
| `NotoSansJP-{Regular,Medium,Bold}.ttf` | `fonts.gstatic.com/s/notosansjp/v56/…` — the TTF form the **Google Fonts Developer API** lists for the family (Noto Sans JP 2.004-H2, 17,103 glyphs) | yes (no `fvar`) |

Two things the spike settled that the design had assumed otherwise:

- the script's **Roboto** path (`apache/roboto/Roboto-Regular.ttf`) last resolved at `google/fonts`
  commit `724bf98e` (Roboto v2.137); the statics moved to `apache/roboto/static/` afterwards, so
  the pin is a newer Roboto at a different path, under the same file names;
- the script's **Noto** path (`ofl/notosansjp/NotoSansJP-Regular.ttf`) **never existed**: that
  directory's statics were always `.otf` (added `beff1d82`, 2021-07), and the 2022-05 update
  (`7426c2b9`) replaced them with the variable `NotoSansJP[wght].ttf`. The Noto half of the script
  was therefore dead from the start, which is why it needs a source other than a commit of that
  repo. The CSS API's TTF for this family is a 35 KB **subset** (255 glyphs), not the font; the
  Developer API's `files` URL is the whole one, which is what the catalog pins.

`--font` selects the stem (`Roboto-Regular`); the target is
`Solar2D/App/<book>/assets/fonts` when a book resolves and `Solar2D/fonts` (with a warning) when it
does not, and `--target` overrides both. A target whose sha256 already matches is skipped, so a
second run writes nothing.

The skip check needs the digest of a file already on disk, so the host gained
**`kwik.fs.sha256(path)`** (SPEC.md §4.1) — the same digest `kwik.http.download` verifies.

---

## 2. `kwik install` — port of `update_kwik.sh` / `.bat`

### 2.1 What the script does (and its defects)

Six steps: fetch `/releases/latest`; grep `kwik5-plugin.tgz`'s `browser_download_url` and
`tarball_url`; download the plugin; `tar -xzf` it into `lua_modules/kwiksher` after `rm -f
kwik.lua && rm -rf kwik`; download the source tarball; extract it; copy
`<src>/Solar2D/lua_modules` (everything except `kwiksher`) and 4 `Scripts/*_mac.lua` skins into the
global skins dir.

Its documented defects (SPEC §3.1): **B1** wrong asset name (fixed upstream at `49c3676`), **B4** no
pinning/checksum/dry-run, **B5** global skins written unconditionally, **B6** JSON parsed with
`grep`/`cut`. It also requires cwd = project root (relative `./Solar2D`), and it is the *only* thing
that can install modules today, so a stale copy breaks a project until it is deleted (ISSUES #22).

### 2.2 Verified facts the port can use

The release JSON (**verified 2026-10-01**) carries a per-asset **`digest`** and a **`tarball_url`**:

```
tag        20260518-1743
tarball    api.github.com/repos/Kwik-Dev/kwik5-project-template/tarball/20260518-1743
asset      kwik5-plugin.tgz  13,682,918 B  sha256:953388ba…
```

`kwik.http.download` already verifies `sha256`; `release.latest()` already reads the tag and
"has a plugin asset" (it parses the JSON by hand, not `grep`). The port extends those, it does not
start over. The plugin tarball has **no wrapper directory** (`kwik.lua`, `metadata.lua`, `kwik/`,
`resources/`); the source tarball has one (`kwiksher-kwik5-project-template-<sha>/`).

### 2.3 Design

```
kwik install [path] [--tag <tag>] [--plugin <file.tgz>] [--no-modules] [--no-skins]
                    [--yes] [--force] [--dry-run] [--json]
```

**Ask for approval first (approved 2026-10-01).** Installing touches the project and the machine-global
skins directory, so `kwik install` asks before it writes — which finally gives `--yes` a meaning
(ISSUES #7). The prompt names the tag, the digest's first 8 bytes, the target `lua_modules` and the
skins dir; the default answer is **no**. `--yes` accepts non-interactively, `--dry-run` never prompts,
and a non-TTY without `--yes` proceeds (so `kwik new`/CI keep working) while logging that it assumed
yes. `--no-skins` skips the global half and the prompt's global line. `kwik new`/`kwik update` pass
their own flags through.

Steps (all-or-nothing where it matters):

1. **Resolve the release.** `--tag` pins it; otherwise take the **latest release that actually
   publishes `kwik5-plugin.tgz`** — the B2 guard (walk `/releases`, not `/releases/latest`). No
   usable asset anywhere → **5** (already wired).
2. **Resolve the asset digest**, and record it.
3. **Download** the plugin to a temp file with `sha256 = <digest>`; mismatch → **4**.
4. **Stage, then swap.** Extract into a temp dir first, then replace `lua_modules/kwiksher`
   atomically, so a failed extraction never leaves a half-installed plugin. The old files are
   removed only after the new tree extracts.
5. **Modules**: download the source tarball (same tag), extract, copy `Solar2D/lua_modules` except
   `kwiksher` (the 39 third-party modules). `--no-modules` skips this half.
6. **Skins**: copy the 4 `Scripts/kwikEditor{Landscape,Landscape2x,Portrait,Portrait2x}_mac.lua`
   into `kwik.skins_dir()`. `--no-skins` skips this — **this is where ISSUES #15 is fixed**, and it
   is possible natively (the script could never honour it).
7. **Manifest**: record `plugin.tag` and the new **`plugin.digest`** (ISSUES #23), plus
   `plugin.installedAt`. `doctor`/`version` can then report "content changed for the same tag".

**Host primitive needed (Task 7.2):** `kwik.archive.extract(tgz, dest, {strip = N}) -> {files}` —
Go stdlib `archive/tar` + `compress/gzip`, **no new dependency**. It must reject path escapes
(`../`), skip symlinks outside `dest`, and return the extracted count. Windows gets the same code
path, so the `.bat` is not needed.

**Fallback:** none. The script path (`--installer script`, `release.installer_command()`,
`diagnose_install_failure`) was **removed** once the template retired `update_kwik.sh`/`.bat`
(Q5): the native installer is the only path, and a passed `--installer` is a usage error.

**Wiring:** `kwik new` step 4 and `kwik update` delegate to `lib.install` (native), so both gain
checksums, pinning, `--no-skins` and a truthful digest. `kwik update` keeps its contract (modules +
`--exporter` + manifest) and gains `--tag`/`--force`/`--no-skins`; `kwik install` is the low-level
verb. The overlap is deliberate and documented (SPEC §27.2).

### 2.4 Decision impact

- **D-E becomes (approved 2026-10-01; script path removed 2026-10-03):** "Module installation is
  **natively implemented** (`kwik install`), with user approval before it writes; the template's
  `update_kwik.sh`/`.bat` are retired, so there is no `--installer script` fallback."
- SPEC §17 drops "Reimplementing module installation in Go".
- SPEC §7 (`kwik update`) gains `--tag`, `--force`, `--no-skins`.
- `env.lua`'s own installer prompt is unaffected (modules already present after `kwik new`).

---

## 3. `kwik psd` — port of `create_layered_psd.py`

### 3.1 What the script does

Reads a YAML list of layers (`name`, `x`, `y`, `width`, `height`, `color`, optional `text`,
`font_size`, `text_color`, optional `image`, optional `transparent_color`/`transparent_tolerance`),
writes one PNG per layer, assembles them into a layered `scene.psd`, and warns when a layer falls
outside a **hard-coded 1920×1080** canvas. It needs `psd-tools`, `Pillow`, `numpy`, `PyYAML`.

Two latent bugs the port should not copy: the canvas is **1920×1080**, but the kwik canvas is
**1920×1280** landscape / **1280×1920** portrait (SPEC §6); and `PixelLayer.frompil(layer_img, psd,
name, y, x)` passes `y` then `x` under a comment saying the args "seem to swap", so placement is
suspect. The `transparent_color` support is **uncommitted** in `$TPL` (75 insertions; `$TPL` also
has an untracked `create_layered_psd_simple.py`).

### 3.2 Feasibility — why this one is wrapped, not reimplemented

A native port needs five capabilities; the current host has only the first:

| need | today |
|---|---|
| write a flat PNG/JPEG | ✅ `kwik.image.write` |
| read/decode + resize PNG/JPG | ❌ (Go stdlib can decode; resize is a dep or hand-rolled) |
| load YAML | ❌ (the CLI has no YAML reader) |
| rasterize TTF text | ❌ (needs a font rasterizer — a real dependency) |
| **write a layered PSD** | ❌ (needs a PSD writer) |

Porting natively would expand the deliberately thin host and add binary dependencies, and the CLI
would own a Photoshop format writer — high maintenance for a **utility**. Precedent: `kwik record`
wraps `ffmpeg` rather than encoding video.

### 3.3 Design

```
kwik psd [new] <config.yaml> [--out <scene.psd>] [--layers-dir <dir>]
                    [--size WxH] [--script <path>] [--dry-run] [--json]
kwik psd check <config.yaml> [--json]
```

- **`kwik psd check`** is pure CLI: parse the YAML config, validate the schema, resolve `--size`
  from the project's `build.settings` orientation (or `--size`), and report each layer's bounds
  (`out-of-bounds` findings) **without** Python. This is real, testable, and useful on its own.
- **`kwik psd new`** runs the Python toolchain: `python3` + `Pillow`/`psd-tools`/`PyYAML`. The CLI
  writes its **bundled copy** of `create_layered_psd.py` (**resolved 2026-10-01, Q3**) to a temp file
  and runs it; `--script <path>` overrides with an external copy. Bundling: a new embedded
  `share/` tree (`//go:embed all:share` in `embed.go`) plus a host
  `kwik.resource.read(name)`, so the CLI owns the script and survives a stripped project.
  Failures map: no `python3` → a diagnosed tool-missing failure with an install hint; a Python error
  → **8**; a bad config → **1**/**3**.
- **Corrections the CLI applies** (in `check` and before running): canvas default **1920×1280** /
  **1280×1920** from `build.settings`; `x`/`y` are design coords (the PSD space the exporter reads);
  `z_index`/`visible`/`opacity` in the reference YAML (unused by the current script) are accepted
  and reported as `ignored` warnings.
- **`doctor`** gains a `python3` + module check, like the `ffmpeg` check `kwik record` should have.

### 3.4 Decision impact

- **PSD authoring is a bundled wrapper** (D-K): the CLI ships `create_layered_psd.py` under `share/`,
  `kwik psd check` is native, `kwik psd new` runs the bundled script through `python3`. SPEC §17
  replaces the "PSD authoring" non-goal accordingly.
- The config schema becomes the CLI's contract (the validator in `kwik psd check` + the sample
  `*_scene_layers.yaml` in `~/GitHub/kwik5-sample-books`).

---

## 4. Cross-cutting rules (all three commands)

- **Flat nouns**, like `book`/`page`/`layer`/`asset`; registered in `lua/cli.lua`, `lua/commands/help.lua`,
  and `README.md`, with a SPEC §27 line.
- **`--dry-run`** plans and writes nothing; **`--json`** is the deterministic document (Go-sorted keys);
  **`--force`** for the overwrite cases; **`--project`** where a project is read.
- **Exit codes** (SPEC §13): 1 usage, 3 conflict, 4 network/API, 5 no usable asset, 8 install/tool
  failure, 9 not a project, 10 CLI bug. No new codes.
- **No silent partial state**: downloads verify sha256 before a rename; install extracts to a temp
  tree before swapping; fonts are idempotent.
- **`doctor`** checks each command's externals (`python3`, the font catalog, the installer's release
  reachability) the way it already checks `curl`/`git`/the Simulator.
- **Tests** follow `docs/EDITOR-TESTING.md`'s layering: unit (Lua `newLuaState`, Go `host`), a stub
  HTTP server for downloads/releases (`httptest`, the `interact_test.go` pattern), a local `.tgz`
  built in the test for `archive.extract`, and **no network** in the default run.

---

## 5. Plan (ROADMAP Phase 7)

| # | task | repo | effort | depends |
|---|---|---|---|---|
| 7.1 | **Font catalog + `kwik font`** — `lua/lib/fonts.lua` with the script's exact file names (`Roboto-Regular.ttf`, …) and a pinned static source + sha256; `list`/`fetch`, target resolution, idempotent `doctor` check; includes the pinned-source spike. | CLI | M | — |
| 7.2 | **`kwik.archive.extract`** host primitive (Go `archive/tar`+`gzip`, `--strip`, path-escape guard) + `host/archive_test.go`. | CLI | S | — |
| 7.3 | **`kwik install`** — `lua/lib/install.lua`; release resolution with digest + newest-with-asset fallback; **user-approval prompt + `--yes`**; plugin download/verify/swap; `lua_modules` copy; skins; `--tag/--plugin/--no-skins/--no-modules/--force/--dry-run/--json`; `plugin.digest` in the manifest. | CLI | L | 7.2 |
| 7.4 | **Wire `kwik new` / `kwik update`** to the native installer; `--installer script` fallback; `--tag`/`--force`/`--no-skins` on `update`; doctor parity. | CLI | M | 7.3 |
| 7.5 | **`kwik psd`** — native `check` (validation, bounds, canvas from `build.settings`) + `new` that runs the **CLI-bundled** `share/create_layered_psd.py` via `python3` (`--script` overrides); the `share/` embed + `kwik.resource.read`; `doctor` check. | CLI | M | — |
| 7.6 | **Tests** — per §4; the install path against a stub release API and a locally-built `.tgz`; `psd check` against the reference `*_scene_layers.yaml`; `font` against a stub file server. | CLI | M | 7.1–7.5 |
| 7.U | **Upstream (optional)** — retire the B1/B2 workarounds in `update_kwik.sh`/`.bat` once the native installer lands. | `$TPL` | S | 7.4 |

Order: **7.1 and 7.2 are independent** and can land in parallel; 7.3→7.4 is the installer chain;
7.5 is independent; 7.6 last. Everything is CLI-side (the plugin repo is untouched).

---

## 6. Resolutions and open questions

**Resolved 2026-10-01:**

1. **Font source** — keep the script's exact file names (`Roboto-Regular.ttf`, …; the names are
   pinned for the script); `--font` selects the file stem (includes `Roboto`). Pin a source that
   still serves the **static** files (option B); Task 7.1 finds and verifies it. C is the fallback.
2. **`kwik install` vs `kwik update`** — expose `kwik install` as a command; `kwik update` stays the
   facade (manifest + exporter) and delegates the module step.
3. **Bundled `create_layered_psd.py`** — the CLI ships its own copy under `share/` (embedded +
   `kwik.resource.read`); `--script` overrides. The project's `Scripts/` copy is not used.
4. **D-E** — approved: native module installation, with a user-approval prompt (`--yes` accepts);
   the `--installer script` fallback was later removed outright (Q5, below). SPEC §17 drops the
   non-goal.

**Open:**

*(none — Q5–Q7 were resolved 2026-10-03; see below.)*

5. **Windows** — **remove the `.bat`, then the whole fallback.** The native installer
   (`kwik.archive.extract`, §27.2) covers Windows, so the template's `update_kwik.bat` is gone;
   following the template, `update_kwik.sh` and the entire `--installer script` path were then
   removed — `kwik install/update/new --installer …` is a usage error (SPEC §12, D-E).
6. **Command names** — **accepted:** `kwik psd` and `kwik font` (singular, matching
   `book`/`page`/`layer`). `kwik scene` and `kwik fonts` are not used.
7. **Approval prompt default** — **confirmed:** a non-TTY install that gets no answer proceeds
   and says so on stderr, so `kwik new` and CI keep working without `--yes`; `--yes` only
   silences the prompt on a TTY. `lib.install.ask` implements exactly this.

---

## 7. `kwik setup` and doctor's toolchain block (SPEC §30, added 2026-11-24)

The utility commands above are the ones the CLI *wraps*; this section is the one it *shells out to*.
`kwik setup` is the fourth flat noun in this family and follows the same rules as §4 — registered in
`lua/cli.lua`, `lua/commands/help.lua` and `README.md`, with a SPEC line (§30 instead of §27), the
same `--json`, and no new exit codes.

| | |
| tool | what it gates | probe |
| **ffmpeg** | `kwik record`, `ogv` output | `command -v` + `ffmpeg -version` + **`ffmpeg -encoders`** for `theora` |
| **ffprobe** | durations in the `kwik asset` HTML report | `command -v` + `ffprobe -version` |
| **python3** + `psd-tools pillow pyyaml numpy` | `kwik psd new`, `kwik icon` | `~/.kwik/venv/bin/python3` first, then `PATH`; `--version` and one import per package |
| **iconutil** (darwin) | the `.icns` half of `kwik icon` | `command -v` |

- **`doctor` reports, `setup` asks.** Doctor is read-only and extends the block §4 already
  describes (`python3`, the PSD packages, `iconutil`) rather than adding a parallel one: one check
  row per tool, each printed beside the command it gates, and a **warn**, never a failure — no tool
  here is a prerequisite, so doctor's exit code stays about git/the Simulator/the project/release.
  `--json` gains `tools[]` (status `ok`/`missing`/`wrong` + `reason`, `path`, `version`, `source`).
- **A present-but-wrong tool is not ✓** (D-P): `ffmpeg -encoders | grep theora` decides `ogv`
  (RVC.3b), so a stock Homebrew `ffmpeg` is reported as `wrong`/`no-theora`.
- **An install is offered only where it needs no privileges** (D-Q, REX.3a). `toolchain.install()`
  returns `kind = "exec"` (brew, winget, a venv under `~/.kwik/venv`) or `kind = "print"`
  (`apt`/`dnf`/`pacman`, or no installer at all). A print plan has **no menu entry and no steps**:
  the documented block is printed and the run stops.
- **Python never leaves `~/.kwik/venv`** (D-R) — not `pip --user`, never the system interpreter —
  and doctor names the interpreter it used.
- **`skip` is always enough** (D-S): no tool here is on the path to a book, so a locked-down
  machine can skip everything (`--tools=skip`, or `KWIK_NO_DOWNLOADS=1`). That is the deliberate
  asymmetry with a missing model weight, which fails a locked-down setup.
- **The printed block is the tested block**: `toolchain.block()` is the single source of the text,
  `--print-install` (and `--tools=print`) emits it, and `test/go/toolchain_test.go` pins it byte for
  byte — including `sudo apt install ffmpeg` for the root case.
- **Tests**: `test/go/toolchain_test.go` injects `run`/`which` into the probes, so the apt and
  winget branches are asserted on any host (`KWIK_TEST_TOOLCHAIN_PLATFORM`, the
  `KWIK_TEST_RELEASE_API` pattern); `test/internal/setup/` drives the command surface through the
  real dispatcher.
