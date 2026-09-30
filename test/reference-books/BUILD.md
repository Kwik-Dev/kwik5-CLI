# Building `test/reference-books`

How the checked-in reference book was produced, so it can be regenerated or extended. The
rationale and the expected contents are in [PLAN.md](PLAN.md).

The CLI cannot generate the whole book yet (`kwik asset` is not implemented), so this is a two
part build: **scaffold with `kwik page add` / `kwik layer add`**, then **hand-write the asset
values**. `$K` is the built CLI, `$REF` the project root, `$SB` the `kwik5-sample-books` checkout.

## 0. Prerequisites

- `$K` built (`go build -o kwik ./cmd/kwik`)
- `$SB` = `~/GitHub/kwik5-sample-books` (media sources)
- `$TPL` = any installed plugin tree (`test/MyBook/Solar2D/lua_modules` is a local one). The CLI
  renders class files from it, so it has to be reachable as `Solar2D/lua_modules` **while
  scaffolding**; it is removed afterwards because the book ships without it.

```bash
K=$PWD/kwik
REF=$PWD/test/reference-books
SB=$HOME/GitHub/kwik5-sample-books/Solar2D/App
TPL=$HOME/GitHub/kwik5-project-template/Solar2D
TPLLM=$PWD/test/MyBook/Solar2D/lua_modules   # any installed plugin tree, for the e2e run
```

## 1. Project skeleton

```bash
mkdir -p "$REF/.kwik"
printf '{"manifestVersion":1,"project":"reference-books"}\n' > "$REF/.kwik/project.json"
cp "$PWD/test/MyBook/Solar2D/"{build.settings,config.lua,env.lua,main.lua} "$REF/Solar2D/"
# then edit main.lua: env.book = "asset", env.page = "video",
# and add `assetModelWrite = false` to the development env.props (PLAN.md §8)

# the App-level scaffolding the template ships and `kwik.bootstrap` requires
TPL=$HOME/GitHub/kwik5-project-template/Solar2D
cp "$TPL/App/"{bookstore.lua,uiHandler.lua} "$REF/Solar2D/App/"
cp -R "$TPL/custom" "$REF/Solar2D/custom"
```

Without `App/bookstore.lua` (and the `custom/` modules `main.lua` loads) the Simulator dies in
`kwik.bootstrap` before any page is shown — the e2e run is what surfaced both.

## 2. Book and pages

The first positional after `add` is the **book only when `--book` is absent**; with `--book`,
every positional is a page (`lua/commands/page.lua:split_book_and_pages`).

```bash
ln -s "$TPL" "$REF/Solar2D/lua_modules"

$K page add audio video video_png particles sprite sync web image thumbnails \
   --book asset --project "$REF"
```

Each page is created with the plugin's default `bg` layer.

## 3. Media

```bash
A="$REF/Solar2D/App/asset/assets"
mkdir -p "$A"/{audios/{short,long,sync},videos/my_png_seq,particles,sprites,www/pages/app,images/image,thumbnails,fonts}

cp "$SB/asset/assets/audios/short/Thunder.wav"            "$A/audios/short/"
cp "$SB/asset/assets/audios/long/Gentle-Rain.mp3"        "$A/audios/long/"
cp "$SB/asset/assets/audios/sync/alphabet."{mp3,txt}     "$A/audios/sync/"
cp "$SB/replacement/assets/videos/kwikplanet.mp4"        "$A/videos/"
cp "$SB/particles/assets/particles/air_stars."{json,png} "$A/particles/"
cp "$SB/asset/assets/sprites/uma."{png,lua}              "$A/sprites/"
cp "$SB/asset/assets/www/"{index.html,style.css,1.jpg}   "$A/www/pages/app/"
cp "$SB/book/assets/images/landscape/bg.png"             "$A/images/image/"
cp "$SB/asset/assets/thumbnails/"{landscape,portrait}.png "$A/thumbnails/"
cp "$PWD/test/Roboto/static/Roboto-Regular.ttf"          "$A/fonts/"
```

The png sequence has no source anywhere; it is generated (three 64×64 flat PNGs, written with
`zlib` so no image tool is needed) — see `PLAN.md` §11.4.

## 4. Layers and classes

```bash
$K layer add bg --image --force --book asset --pages image --project "$REF"
$K layer add rect_0     --book asset --pages audio --project "$REF"
$K layer add rect_0     --class video --book asset --pages video --project "$REF"
$K layer add ellipse_0  --class video --book asset --pages video --project "$REF"
for p in video_png:video_png particles:particles sprite:sprite sync:sync web:web; do
  $K layer add rect_0 --class "${p##*:}" --book asset --pages "${p%%:*}" --project "$REF"
done
```

## 5. Hand-written content

`kwik asset` does not exist yet, so these are written by hand (all of them are the *desired*
output the command must later reproduce):

| file | content |
| `assets/model.lua` | PLAN.md §6, verbatim |
| `components/video/layers/{rect_0,ellipse_0}_video.lua` | `url = "videos/kwikplanet.mp4"` |
| `components/video_png/layers/rect_0_video_png.lua` | `url = "videos/my_png_seq"`, `numOfImages = 3`, **and the missing comma after `suffix`** (ISSUES #24) |
| `components/particles/layers/rect_0_particles.lua` | `filename = "particles/air_stars.json"` |
| `components/sprite/layers/rect_0_sprite.lua` | `filename = "sprites/uma.png"`, `sheetInfo = "sprites/uma.lua"`, `sheetType = "TexturePacker"`, `numFrames = 8`, `book = "asset"`, `frames = { 1, 2 }` (ISSUES #25) |
| `components/sync/layers/rect_0_sync.lua` | `audioProps.filename = "sync/alphabet.mp3"`, `sentenceDir = "sync/alphabet"`, `textProps.filename = ""`, `fontColor = { 0, 0, 1 }`, `fontColorHi = { 1, 1, 0 }` (ISSUES #26) |
| `components/web/layers/rect_0_web.lua` | `url = "pages/app/index.html"` |
| `components/audio/audios/short/Thunder.lua` | `filename = "Thunder.wav"`, `folder = "short"`, `onComplete = ""` |
| `components/audio/audios/long/Gentle-Rain.lua` | `filename = "Gentle-Rain.mp3"`, `folder = "long"`, `onComplete = ""` |
| `audio.lua` | `audios = { short={ "Thunder" }, long={ "Gentle-Rain" } }` |

Two more are **runtime** fixes, not asset values: the reference has to render, and the generator
currently produces two layers that cannot (ISSUES #28/#29):

| file | change |
| `components/image/layers/bg.lua` | `M:setPropsFromDisplayObject(layerProps)` → `M:setProps(layerProps)` (#28) |
| `components/video_png/layers/rect_0_video_png.lua` | pin `M.layerMod = "App.asset.components.video_png.layers.rect_0"` before the `require` (#29) |

## 6. Finish

```bash
mv "$REF/Solar2D/lua_modules" /tmp/ref-lua-modules     # never commit lua_modules

# keep the empty skeleton dirs git can track
cd "$REF/Solar2D" && while IFS= read -r d; do touch "$d/.gitkeep"; done < <(find App -type d -empty)
# …then keep only the meaningful ones (commands/, models/, assets/images/, assets/audios/sync/{en,jp})
```

## 7. Verify

```bash
$K book  --project "$REF"
$K page  --book asset --project "$REF"
$K layer --book asset --project "$REF"      # every page: bg + its rect_0, with the class
```

Expected: nine pages, and `class= video|video_png|particles|sprite|sync|web` on the right layer.

Then render every page in the **real Simulator** (one launch per page, ~4 min):

```bash
ln -s "$TPLLM" "$REF/Solar2D/lua_modules"   # the book ships without it
KWIK_TEST_PROJECT=$REF $K test test/e2e
mv "$REF/Solar2D/lua_modules" /tmp/ref-lua-modules        # remove again
```

Expected: `9 passed, 0 failed`. This is the check that the pages actually build and run — it
found #28 and #29, which no filesystem-level test could.
