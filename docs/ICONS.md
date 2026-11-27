# `kwik icon` — icon PSDs and every icon image, from one source

**Status**: **Implemented** (2026-10-04), ROADMAP Phase 8.1–8.6. Contract: SPEC.md §29;
tests: `test/go/icons_test.go` + `test/internal/icon/`. Verified end to end on
`~/workspace/kwik/biscuit-comes-home` (Biscuit's artwork → PSDs → every image → installed into
`Solar2D/`).

Companion to the template's `Photoshop/icon/` sample set
(`<PATH_TO_HOME>/GitHub/kwik5-project-template/Photoshop/icon`) and the distribution doc
(`kwik5-document/content/get_started/app_icon_launch_splash.md`).

Paths in this document: `$TPL` = `~/GitHub/kwik5-project-template`, `$CLI` = this repo.

---

## 0. The problem

`splash_screen`/icon assets are the one part of a kwik project that the CLI does not produce. The
template ships a **sample** set (`Photoshop/icon/`):

```
Photoshop/icon/
  icon_splash_launch.psd            1024×1024 master (4 channels, RGB)
  icon_splash_launch-assets/        29 PNGs: iOS 10, Android 5+5, launch 3, splash 1, desktop 8
  desktop/desktop_icon.psd          1024×1024 master
  desktop/desktop_icon-assets/      icon_{16,32,48,64,128,256,512,1024}.png
  desktop/icon.iconset/             the 10 iconset names
  desktop/Icon-osx.icns             iconutil output
  desktop/Icon-win32.ico            ImageMagick output (16/32/48)
  desktop/mac_icon.command          rm -r / cp -r / mv / iconutil
  desktop/win_icon.bat              convert ... Icon-win32.ico
```

A user who has their own artwork must therefore, by hand: pick 29 sizes out of a doc table, resize
each one, name them right, keep two PSDs in sync with the PNGs that were cut, remember that the App
Store rejects an alpha channel in `Icon-1024.png`, remember that Android ≥26 wants a *foreground*
in a 108 dp canvas whose visible content is only 66 dp, and run `iconutil`/`convert` on the right
folder. Every step is silent when it is wrong: a 1023-px icon, an alpha channel, an iconset name
with the wrong `@2x`, an adaptive foreground with no safe-zone margin — all ship.

And when the artwork needs a tweak, the loop is "edit the PSD, remember how to re-cut everything".

One command family should own both directions:

```
art.png ──► icon.psd (editable, named layers) ──► every PNG/ICNS/ICO ──► Solar2D/
                  ▲                                     │
                  └──────── refine in Photoshop ────────┘
                       (kwik icon render re-cuts from the PSD)
```

`new` builds the masters **and** the images. `render` re-cuts from the masters. The PSD is a real
source of truth, not an artifact.

---

## 1. Decisions

### 1.1 D-M — the PSD is the source of truth, addressed by layer name

The generated master is not a flattened dump. It carries layers with **reserved names**, and the
renderer reads them:

| layer | used as |
|---|---|
| `background` | the flat colour (or image) behind the artwork. Also the Android adaptive background when `--adaptive-background color`, and the flatten target for iOS. Optional. |
| `icon` | the app-icon artwork, square, full-bleed in the 1024 canvas. The one required layer. |
| `foreground` | *optional*. Android ≥26 foreground. When absent, the renderer uses `icon` minus `background` (i.e. the artwork's own alpha) scaled into the safe zone. |
| `splash` | *optional*. Splash/launch artwork. When absent, `icon` composited on `background`, scaled to `--splash-scale` of the 1536 canvas. |
| `_guides` (or any `_`/hidden layer) | **ignored** by the renderer. Holds the 66/108 safe-area rect, the 72 dp circle, the bleed lines — Photoshop guides that survive as pixels. |

A user who renames `icon` breaks the render; that is a **diagnosed** failure (`3`, "icon.psd has no
`icon` layer"), not a silent empty image. Everything else about the PSD — groups, masks, adjustment
layers, smart objects — is flattened by `psd_tools` and therefore works.

This is what makes "refine in Photoshop, then `kwik icon render`" honest: the only contract the
CLI has with the PSD is four layer names.

### 1.2 D-N — the size catalog lives in Lua, the Python only composites

`kwik psd` wraps a Python tool because PSD writing and text rasterizing do not belong in a thin
host (D-K). Reusing that: `share/create_icons.py` uses `psd_tools` + `Pillow`.

But the catalog must not be duplicated in Lua and Python — two lists of 29 sizes drift. So:

* **`lua/lib/icons.lua`** owns the catalog and builds a **plan**: `{canvas, masters, outputs[]}`
  where each output is `{path, width, height, role, fit, mask, alpha}`.
* Lua writes the plan into **`<out>/icons.json`** (the manifest — human-readable, frozen at
  creation) and hands it to the script.
* The script is a **dumb renderer**: "compose these layer roles at these sizes, apply this mask,
  honour this alpha policy". It never decides a size.

Consequences, all good: `--dry-run --json` is exact because Lua computes it natively; the script
can be replaced without touching behaviour; `check` needs no Python at all.

### 1.3 D-O — `install` is a verb, not a flag

`new`/`render` produce a **source tree** under `Photoshop/icon/` (the template's layout, where
artists look). Deploying into `Solar2D/` is a separate, idempotent `install`, like `kwik install`
for modules — the refine loop is `render && install`, and CI wants `install` without `new`.

### 1.4 Reused, not invented

`--dry-run`, `--json`, `--force`, `--project`, the `--` stop, repeatable flags, `log.*` and the
SPEC §13 exit table. Errors follow the house style: what failed, why, the next command.

---

## 2. Surface

```
kwik icon [list] [--json]
kwik icon new <source> [--out <dir>] [--target <t>[,…]] [--fit contain|cover|stretch|none]
             [--padding <pct>] [--background <#rrggbb|none|<image>>]
             [--mask none|rounded|squircle|circle] [--radius <pct>]
             [--splash <image>] [--splash-scale <pct>]
             [--adaptive-background color|image] [--ios-opaque|--no-ios-opaque]
             [--no-psd|--psd-only] [--force] [--dry-run] [--json] [--project <path>]
kwik icon render <dir|psd> [--out <dir>] [--target <t>[,…]] [--force] [--dry-run] [--json]
kwik icon check <dir> [--json]
kwik icon install <dir> [--project <path>] [--force] [--dry-run] [--json]
```

A bare `kwik icon` is `list` (the house rule: a bare noun lists). `new` needs a positional source;
`render`/`check`/`install` need a directory (or, for `render`, a `.psd`, whose folder supplies the
manifest).

### 2.1 Targets and defaults

`--target` takes a comma list or a repeatable flag. Named targets:

| target | writes | notes |
|---|---|---|
| `ios` | `ios/Icon-{40,58,76,80,87,120,152,167,180,1024}.png` + `ios/Contents.json` | all opaque (Apple rejects alpha) |
| `android` | `android/mipmap-{mdpi,hdpi,xhdpi,xxhdpi,xxxhdpi}/ic_launcher.png` (48/72/96/144/192), `.../ic_launcher_foreground.png` (108/162/216/324/432), `android/mipmap-anydpi-v26/ic_launcher.xml`, and `android/values/values.xml` **or** `.../ic_launcher_background.png` (108…432) | foreground pre-scaled into the 66/108 safe zone |
| `launch` | `launch/Launch.png` 512, `Launch@2x.png` 1024, `Launch@3x.png` 1536 | iOS launch images |
| `splash` | `splash/mySplashScreen.png` 1536×1536 | `build.settings` `splashScreen.image` |
| `desktop` | `desktop/desktop_icon-assets/icon_{16,32,48,64,128,256,512,1024}.png`, `desktop/icon.iconset/<10 names>`, `desktop/Icon-osx.icns`, `desktop/Icon-win32.ico`, `desktop/mac_icon.command`, `desktop/win_icon.bat` | macOS `.icns` via `iconutil` (darwin only), `.ico` via Pillow |
| `store` | `store/AppStore-1024.png`, `store/PlayStore-512.png`, `store/play-feature-1024x500.png` | opt-in (not in the default set) |

Default = `ios,android,launch,splash,desktop` — exactly the reference set plus the Android ≥26
files the template needs but the reference only ships as loose PNGs. `--target store` is the only
way to get the store trio; `--target all` means the default five.

### 2.2 `new` — source to masters to images

1. **Validate** the source (`png`/`jpg`/`webp`/`psd`): readable, ≥ 512 px on the short side (warn
   below 1024), and not `icons.json`'s own output. A PSD source is opened through `psd_tools` and
   its composite used.
2. **Plan** from the catalog + options. Print `source → 1024×1024 master → N files` and the
   Android safe-zone note.
3. **Write `icons.json`** (the manifest: source, options, masters, every output path + size). This
   is the contract `render`/`check`/`install` read.
4. **Run the bundled script** (`python3`, `psd_tools`, `Pillow`) to write the masters and the
   images. `--no-psd` skips the masters (PNG-only, for CI without `psd_tools`); `--psd-only` skips
   the images.
5. **Verify natively**: every planned path exists; every size matches (via `kwik.image.info`); every
   `ios` file is opaque. A mismatch is a CLI bug (`10`), not something to report as success.

Layers the script writes into `icon.psd` (1024×1024): `background` (only when `--background` is not
`none`), `icon`, `foreground`/`splash` (only when `--splash`/`--foreground` given), and a hidden
`_guides` group.

`place(source)` into `icon`: `--fit contain` (default; letterbox into `1 - 2·padding/100` of the
canvas), `cover` (fill, crop the overflow), `stretch`, `none` (require a square source; use it
verbatim, downscaling only). `--padding` defaults to **10 %** — Apple/Android both want breathing
room, and a full-bleed logo is the most common icon mistake.

`--mask` is applied **per output**, never to the master: `ios` and the Android adaptive foreground
are masked by the OS, so a baked mask double-corners. `desktop`/`android` legacy get the mask only
when asked. `--radius` is a percentage of the edge (default 22.5 ≈ the macOS squircle).

`--ios-opaque` (default **on**) flattens every iOS icon onto `background` (or `#ffffff` when the
background is transparent) and strips alpha, with a warning naming the file. `--no-ios-opaque`
leaves the alpha and the App Store will reject it — an explicit choice.

### 2.3 `render` — the refine loop

```
edit Photoshop/icon/icon.psd   →   kwik icon render Photoshop/icon   →   kwik icon install
```

Reads `icons.json`, opens the masters it names, composites the layer roles the manifest records,
and re-writes exactly the planned outputs (same paths, same sizes, same masks). It never re-places
the source and never re-masks the master — what Photoshop saved is what ships.

Failure modes, all diagnosed: no `icons.json` (`3`, "run `kwik icon new` first"); a missing
master (`3`); a master without the `icon` layer (`3`, "rename it `icon` or re-run `new`"); python
or packages missing (`8`).

### 2.4 `check` — native, offline, no Python

Validates a generated tree against its manifest:

| finding | code |
|---|---|
| a planned file is missing | `missing` |
| a file's size is not the planned size | `size` |
| an `ios` file has an alpha channel | `alpha` |
| the manifest is absent or unparsable | `manifest` |
| a master named by the manifest is missing | `master` |
| the `.icns`/`.ico` is absent on a `desktop` tree | `binary` (warn on non-darwin) |

Exit **3** when there is any finding, `0` otherwise — the `asset check` / `psd check` shape.
`--json` returns `{dir, ok, files[], findings[{path, code, message}], counts}`. This is the CI gate:
"the icons in this release are the sizes the manifest says they are, and the App Store will take
`Icon-1024.png`."

`kwik image.info` gains one field, **`alpha`** (bool), so the alpha rule is native — the only host
change in this feature.

### 2.5 `install` — deploy into `Solar2D/`

| from | to (project-relative) |
|---|---|
| `ios/` | `Solar2D/Images.xcassets/AppIcon.appiconset/` (+ `Contents.json`) |
| `android/mipmap-*`, `android/values`, `android/mipmap-anydpi-v26` | `Solar2D/AndroidResources/res/` |
| `splash/mySplashScreen.png` | `Solar2D/mySplashScreen.png` |
| `launch/Launch*.png` | `Solar2D/Launch*.png` (the template's `LaunchScreen.storyboardc` supersedes them; installed anyway and *noted*) |
| `desktop/Icon-osx.icns`, `desktop/Icon-win32.ico` | `Solar2D/Icon-osx.icns`, `Solar2D/Icon-win32.ico` |

Existing files are compared byte for byte: identical ones are `skipped`, differing ones are listed
and the command exits **3** unless `--force`. `values.xml` is patched only at
`<color name="ic_launcher_background">`; any other content is preserved verbatim, and a differing
colour needs `--force`. `--dry-run` prints the copy table. No project → **9** with the
`kwik new`/`--project` hint.

---

## 3. The manifest (`icons.json`)

The plan is frozen at creation and is the only thing `render`/`check`/`install` read:

```json
{
  "version": 1,
  "created": "2026-10-04T12:00:00Z",
  "source": "art/app-icon.png",
  "sourceSize": [1024, 1024],
  "master": {"width": 1024, "height": 1024},
  "options": {
    "fit": "contain", "padding": 10, "mask": "none", "radius": 22.5,
    "background": "#15073e", "adaptiveBackground": "color",
    "splashScale": 60, "iosOpaque": true
  },
  "masters": {"icon": "icon.psd", "splash": "splash.psd"},
  "targets": ["ios", "android", "launch", "splash", "desktop"],
  "outputs": [
    {"path": "ios/Icon-40.png", "width": 40, "height": 40, "role": "icon",
     "flatten": "#15073e", "alpha": false},
    {"path": "android/mipmap-mdpi/ic_launcher_foreground.png",
     "width": 108, "height": 108, "role": "foreground", "safeZone": 66, "alpha": true}
  ]
}
```

`outputs` is the single list of what must exist; `role`/`flatten`/`safeZone`/`alpha` are the
compositing instructions the script obeys. No `sha256`: PNG bytes are not stable across Pillow/zlib
versions, and "same pixels" is not the contract — "these sizes, this alpha policy" is.

---

## 4. Bundled script (`share/create_icons.py`)

```
create_icons.py new    --source <file> --out <dir> --manifest <icons.json>
create_icons.py render --out <dir> --manifest <icons.json> [--target <t>[,…]]
create_icons.py inspect --psd <file>          # {"size": [w,h], "layers": [...]} as JSON
```

Exit codes: `0` ok, `2` usage/config, `3` bad input (unreadable source, missing layer), `4`
toolchain (`psd_tools`/`Pillow` not importable, `iconutil` missing on a `desktop` target). Lua maps
`2/3 → 1/3` and anything else to **8** (SPEC §27.5's tool-failure rule).

`inspect` exists so a spec can assert the real layer names without a PSD reader in Lua — the
one thing the test suite cannot check natively.

The script does no resizing math of its own: sizes come from `outputs[]`. Resampling is
`PIL.Image.LANCZOS` with an area premultiply pass (resampling straight RGBA fringes dark edges —
the standard bug in hand-rolled icon cutters).

---

## 5. Files touched (implementation)

| file | change |
|---|---|
| `lua/commands/icon.lua` | new — `list`/`new`/`render`/`check`/`install`, thin; verbs dispatch to `lib/icon_ops` |
| `lua/lib/icons.lua` | new — the catalog (targets, sizes, names), plan builder, manifest read/write |
| `lua/lib/icon_install.lua` | new — the `Solar2D/` copy table, byte-compare, `values.xml` patch |
| `lua/cli.lua` | `icon = "commands.icon"` (+ `icons` alias) |
| `lua/commands/help.lua` | four lines under `psd` |
| `share/create_icons.py` | new — bundled; read with `kwik.resource.read` like `create_layered_psd.py` |
| `host/imageinfo.go` | `alpha` in `kwik.image.info` (+ test) |
| `lua/commands/doctor.lua` | the python line names `kwik icon` too; `iconutil` note on darwin |
| `README.md`, `SPEC.md` §5/§29, `docs/ROADMAP.md` | docs |

No new Go file, no new dependency, no new embedded binary asset.

---

## 6. Tests

* `test/go/icons_test.go` — catalog invariants: no duplicate `path`, the reference sizes verbatim
  (40/58/76/80/87/120/152/167/180/1024, 48/72/96/144/192, 108/162/216/324/432, 512/1024/1536,
  16…1024), every `ios` output `alpha = false`, every adaptive foreground `safeZone = 66`, and the
  plan builder's determinism (same options ⇒ same manifest).
* `test/internal/icon/` — offline specs: `list --json` golden; `new --dry-run --json` plan golden;
  no-source / unknown-target / bad-`--fit` usage (`1`); `new` into an existing tree without
  `--force` (`3`); `render`/`check`/`install` with no manifest (`3`); `check` on hand-built fixture
  trees (`kwik.image.write` for the files) hitting `missing`, `size` and `alpha`; `install` into a
  scratch project asserting the `Solar2D/` paths, and `--force` for a differing file; `install`
  outside a project (`9`).
* Gated real-generation spec (skips unless `python3 -c "import PIL, psd_tools"`): generate from a
  1024 fixture, assert every planned file's dimensions and `alpha` via `kwik.image.info`, assert
  `create_icons.py inspect icon.psd` reports `icon` (+ `background`, `_guides`), `render` a second
  time and re-assert, and assert `.iconset` has exactly the ten `iconutil` names.
* `./kwik test test/e2e` is unchanged — icons do not need the Simulator.

---

## 7. Effort and order

| # | task | effort |
|---|---|---|
| 8.1 | `lua/lib/icons.lua` catalog + plan + manifest (no Python; `list`, `--dry-run`, `check` go green here) | M (0.5–1d) |
| 8.2 | `host/imageinfo.go` `alpha` + Go tests | S (0.25d) |
| 8.3 | `share/create_icons.py` `new`/`render`/`inspect` + the master-layer writer | L (1d) |
| 8.4 | `lua/commands/icon.lua` wiring + `doctor`/`help`/`README` | M (0.5d) |
| 8.5 | `lua/lib/icon_install.lua` + `values.xml` patch | M (0.5d) |
| 8.6 | tests (§6) | M (0.5–1d) |

Ordered so the first PR is useful with no Python at all (`list`/`check`/`--dry-run`).

---

## 8. Open questions

**Q35.** `install` as a verb (§1.3) vs. `new --install`. *Resolved 2026-10-04: verb* — `render &&
install` is the loop and CI calls `install` alone.

**Q36.** Default `--out` = `Photoshop/icon` in a project (template parity), `./icon` outside.
*Resolved: yes*, so a project's icons land where the template's sample lives.

**Q37.** Should `new --source <existing.psd>` (the *adopt* case: importing
`icon_splash_launch.psd`, whose layers are not the reserved names) map the single visible/full-canvas
layer to `icon` and warn? *Deferred*: `--source` accepts a PSD today (the compositor reads the
flattened artwork, which is the adopt case), but no layer is renamed — the warning lands with the
mapping.

**Q38.** Store trio opt-in only (§2.1). *Resolved: yes* — `store/` is not part of the reference set
and Solar2D's build does not read it.

**Q39.** iOS `launch/Launch*.png` vs. the template's `LaunchScreen.storyboardc` (which supersedes
them). *Resolved: generate and install them, with a note* — deleting the storyboard is a one-line
change for a user who wants image launch screens, and then the files must already be right.

**Q40.** `--foreground <image>` (a distinct adaptive artwork) in addition to `--splash`. *Resolved:
implemented* — `--foreground` writes the `foreground` layer, which the adaptive foreground uses
instead of the icon artwork.
