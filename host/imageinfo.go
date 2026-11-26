package host

import (
	"image"
	_ "image/gif"  // decoder registration for image.Decode
	_ "image/jpeg" // decoder registration for image.Decode
	_ "image/png"  // decoder registration for image.Decode
	"os"

	lua "github.com/yuin/gopher-lua"
)

// imageInfoFn implements kwik.image.info(path, opts) -> { width, height, format, colours, alpha }
// | nil, err.
//
// This exists so a command can describe an image without decoding it in Lua:
// `kwik asset html` needs dimensions (a sheet that is not 1280x960 is a build
// defect) and the count of distinct colours (a PNG with one colour is a failed
// render, not art). Both are cheap in Go and impossible in Lua 5.1 at this size.
//
// `alpha` is the App Store rule (SPEC.md §29.6): the marketing icon must be
// opaque, so `kwik icon check` asks the host rather than trusting a filename.
//
// opts.colours = false skips the colour pass, which is the slow half on a
// multi-megapixel image. opts.alpha = false skips the transparency pass for the
// same reason; both default to on.
func imageInfoFn(L *lua.LState) int {
	path := L.CheckString(1)
	opts := optionalTable(L, 2)
	wantColours := true
	wantAlpha := true
	if opts != nil {
		if v := opts.RawGetString("colours"); v != lua.LNil {
			wantColours = lua.LVAsBool(v)
		}
		if v := opts.RawGetString("alpha"); v != lua.LNil {
			wantAlpha = lua.LVAsBool(v)
		}
	}

	f, err := os.Open(path)
	if err != nil {
		return fail(L, "%v", err)
	}
	defer f.Close()

	img, format, err := image.Decode(f)
	if err != nil {
		return fail(L, "%v", err)
	}

	b := img.Bounds()
	tbl := L.NewTable()
	tbl.RawSetString("width", lua.LNumber(b.Dx()))
	tbl.RawSetString("height", lua.LNumber(b.Dy()))
	tbl.RawSetString("format", lua.LString(format))

	if wantColours {
		seen := make(map[uint32]struct{})
		for y := b.Min.Y; y < b.Max.Y; y++ {
			for x := b.Min.X; x < b.Max.X; x++ {
				r, g, bl, a := img.At(x, y).RGBA()
				key := (r>>8)<<24 | (g>>8)<<16 | (bl>>8)<<8 | (a >> 8)
				seen[key] = struct{}{}
			}
		}
		tbl.RawSetString("colours", lua.LNumber(len(seen)))
	}

	if wantAlpha {
		tbl.RawSetString("alpha", lua.LBool(imageHasAlpha(img)))
	}

	return ok(L, tbl)
}

// imageHasAlpha reports whether any pixel is not fully opaque.
//
// The standard decoders return types that answer this in O(1) — NRGBA, RGBA,
// Gray and Paletted all implement Opaque() — so the pixel loop is only the
// fallback for an exotic decoder. Reporting `alpha: false` for an opaque image
// is what lets `kwik icon check` enforce the marketing-icon rule without a
// second decode in Lua.
func imageHasAlpha(img image.Image) bool {
	if opaque, ok := img.(interface{ Opaque() bool }); ok {
		return !opaque.Opaque()
	}
	b := img.Bounds()
	for y := b.Min.Y; y < b.Max.Y; y++ {
		for x := b.Min.X; x < b.Max.X; x++ {
			if _, _, _, a := img.At(x, y).RGBA(); a < 0xffff {
				return true
			}
		}
	}
	return false
}
