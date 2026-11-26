package host

import (
	"image"
	_ "image/gif"  // decoder registration for image.Decode
	_ "image/jpeg" // decoder registration for image.Decode
	_ "image/png"  // decoder registration for image.Decode
	"os"

	lua "github.com/yuin/gopher-lua"
)

// imageInfoFn implements kwik.image.info(path, opts) ->
// { width, height, format, colours, alpha } | nil, err.
//
// This exists so a command can describe an image without decoding it in Lua:
// `kwik asset html` needs dimensions (a sheet that is not 1280x960 is a build
// defect) and the count of distinct colours (a PNG with one colour is a failed
// render, not art). Both are cheap in Go and impossible in Lua 5.1 at this size.
//
// `alpha` was added for `kwik icon check` (SPEC.md §29): the App Store rejects
// an app icon that carries an alpha channel, and "the file has transparency" is
// not visible in its name or size.
//
// opts.colours = false skips the colour pass, which is the slow half on a
// multi-megapixel image; opts.alpha = false skips the alpha pass. Both are on
// by default and share one pixel walk when either is wanted.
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

	if wantColours || wantAlpha {
		seen := make(map[uint32]struct{})
		hasAlpha := false
		for y := b.Min.Y; y < b.Max.Y; y++ {
			for x := b.Min.X; x < b.Max.X; x++ {
				r, g, bl, a := img.At(x, y).RGBA()
				if a != 0xffff {
					hasAlpha = true
				}
				if wantColours {
					key := (r>>8)<<24 | (g>>8)<<16 | (bl>>8)<<8 | (a >> 8)
					seen[key] = struct{}{}
				}
			}
		}
		if wantColours {
			tbl.RawSetString("colours", lua.LNumber(len(seen)))
		}
		if wantAlpha {
			tbl.RawSetString("alpha", lua.LBool(hasAlpha))
		}
	}

	return ok(L, tbl)
}
