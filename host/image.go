package host

import (
	"fmt"
	"image"
	"image/color"
	"image/jpeg"
	"image/png"
	"io"
	"os"
	"path/filepath"
	"strconv"
	"strings"

	lua "github.com/yuin/gopher-lua"
)

// imageWriteFn implements kwik.image.write(path, opts) -> true | nil, err.
//
// It writes a flat (single-colour) image, which is what `kwik layer add`
// generates when an image layer has no asset yet (SPEC.md §19.9). Keeping this
// in Go means the CLI ships no binary assets and any size/colour is possible.
//
// opts:
//
//	width, height  pixels (required, > 0)
//	color          "#rrggbb" | "#rgb" | {r,g,b[,a]} with 0..1 floats
//	               (default "#ff00ff" — magenta, so a dummy is unmistakable)
//	format         "png" (default) | "jpg" | "jpeg"
//	quality        jpeg quality, 1..100 (default 80)
func imageWriteFn(L *lua.LState) int {
	path := L.CheckString(1)
	opts := L.CheckTable(2)

	width, hasWidth := tableInt(opts, "width")
	if !hasWidth {
		return fail(L, "image.write needs a numeric width")
	}
	height, hasHeight := tableInt(opts, "height")
	if !hasHeight {
		return fail(L, "image.write needs a numeric height")
	}
	if width <= 0 || height <= 0 {
		return fail(L, "image.write needs a positive width and height (got %dx%d)", width, height)
	}

	col, err := parseColor(opts.RawGetString("color"))
	if err != nil {
		return fail(L, "%v", err)
	}

	format := strings.ToLower(tableString(opts, "format", "png"))
	quality, _ := tableInt(opts, "quality")
	if quality == 0 {
		quality = 80
	}
	if quality < 1 || quality > 100 {
		return fail(L, "image.write quality must be 1..100 (got %d)", quality)
	}

	img := image.NewRGBA(image.Rect(0, 0, width, height))
	for y := 0; y < height; y++ {
		for x := 0; x < width; x++ {
			img.SetRGBA(x, y, col)
		}
	}

	encode := func(w io.Writer) error {
		switch format {
		case "png":
			return png.Encode(w, img)
		case "jpg", "jpeg":
			return jpeg.Encode(w, img, &jpeg.Options{Quality: quality})
		}
		return fmt.Errorf("unsupported image format %q: use png or jpg", format)
	}
	// fail before creating anything, so a rejected call leaves no empty file
	if format != "png" && format != "jpg" && format != "jpeg" {
		return fail(L, "unsupported image format %q: use png or jpg", format)
	}

	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return fail(L, "%v", err)
	}
	out, err := os.Create(path)
	if err != nil {
		return fail(L, "%v", err)
	}
	defer out.Close()

	if err := encode(out); err != nil {
		return fail(L, "%v", err)
	}
	return ok(L, lua.LTrue)
}

// tableInt reads a numeric field; ok is false when it is absent or not a number.
func tableInt(tbl *lua.LTable, key string) (int, bool) {
	n, isNum := tbl.RawGetString(key).(lua.LNumber)
	if !isNum {
		return 0, false
	}
	return int(n), true
}

// tableString reads a string field with a default.
func tableString(tbl *lua.LTable, key, def string) string {
	s, isStr := tbl.RawGetString(key).(lua.LString)
	if !isStr {
		return def
	}
	return string(s)
}

// parseColor accepts a "#rrggbb" / "#rgb" string or a {r,g,b[,a]} table of
// 0..1 floats. A missing value is the magenta default.
func parseColor(v lua.LValue) (color.RGBA, error) {
	switch v := v.(type) {
	case *lua.LNilType:
		return color.RGBA{R: 0xff, G: 0x00, B: 0xff, A: 0xff}, nil
	case lua.LString:
		return parseHexColor(v.String())
	case *lua.LTable:
		comp := func(key string, def float64) (uint8, error) {
			f := lua.LVAsNumber(v.RawGetString(key))
			if v.RawGetString(key) == lua.LNil {
				f = lua.LNumber(def)
			}
			return clampByte(float64(f)), nil
		}
		r, err := comp("r", 0)
		if err != nil {
			return color.RGBA{}, err
		}
		g, _ := comp("g", 0)
		b, _ := comp("b", 0)
		a, _ := comp("a", 1)
		return color.RGBA{R: r, G: g, B: b, A: a}, nil
	}
	return color.RGBA{}, fmt.Errorf("image.write color must be a string or {r,g,b[,a]} table")
}

func parseHexColor(s string) (color.RGBA, error) {
	s = strings.TrimPrefix(strings.TrimSpace(s), "#")
	switch len(s) {
	case 3:
		s = string([]byte{s[0], s[0], s[1], s[1], s[2], s[2]})
	case 6:
	case 8:
		s = s[:6]
	default:
		return color.RGBA{}, fmt.Errorf("invalid colour %q: use #rrggbb or #rgb", s)
	}
	n, err := strconv.ParseUint(s, 16, 32)
	if err != nil {
		return color.RGBA{}, fmt.Errorf("invalid colour %q: use #rrggbb or #rgb", s)
	}
	return color.RGBA{
		R: uint8(n >> 16),
		G: uint8(n >> 8),
		B: uint8(n),
		A: 0xff,
	}, nil
}

func clampByte(f float64) uint8 {
	if f <= 0 {
		return 0
	}
	if f >= 1 {
		return 255
	}
	return uint8(f*255 + 0.5)
}
