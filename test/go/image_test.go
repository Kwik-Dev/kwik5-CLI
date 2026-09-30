package gotest

import (
	"bytes"
	"fmt"
	"image"
	"image/jpeg"
	"image/png"
	"os"
	"path/filepath"
	"strings"
	"testing"

	lua "github.com/yuin/gopher-lua"
)

// TestMustacheRender covers the subset the plugin's layer templates use:
// variables, sections (a table as context, a list as iteration), inverted
// sections, and `<!--comment-->`-free padded tags like `{{#fill }}`.
func TestMustacheRender(t *testing.T) {
	L := newLuaState(t)

	err := L.DoString(`
		local m = require("lib.mustache")
		local out = m.render(
			"a={{a}} b={{#s}}[{{x}}]{{/s}} c={{^e}}none{{/e}} d={{flag}} e={{missing}}",
			{ a = "A", s = { x = "S" }, e = {}, flag = false })
		local padded = m.render("{{#f }}X{{/f }}", { f = { a = 1 } })
		local listed = m.render("{{#l}}<{{v}}>{{/l}}", { l = { { v = 1 }, { v = 2 } } })
		local empty = m.render("{{#l}}no{{/l}}", { l = {} })
		return out .. "|" .. padded .. "|" .. listed .. "|" .. empty
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}

	// `nil` renders empty, but `false` renders "false" — these templates
	// generate Lua source, where false is a value.
	want := "a=A b=[S] c=none d=false e=|X|<1><2>|"
	if got := lua.LVAsString(L.Get(-1)); got != want {
		t.Errorf("got  %q\nwant %q", got, want)
	}
}

// TestImageWriteDummy pins the flat-image writer the dummy image uses
// (SPEC.md §19.9): size, colour and format.
func TestImageWriteDummy(t *testing.T) {
	dir := t.TempDir()

	cases := []struct {
		name   string
		opts   string
		ext    string
		width  int
		height int
		rgb    [3]uint8
	}{
		{name: "png hex colour", opts: `{ width = 4, height = 2, color = "#ff0000" }`, ext: "png", width: 4, height: 2, rgb: [3]uint8{255, 0, 0}},
		{name: "png default is magenta", opts: `{ width = 2, height = 2 }`, ext: "png", width: 2, height: 2, rgb: [3]uint8{255, 0, 255}},
		{name: "png table colour", opts: `{ width = 3, height = 3, color = { r = 0, g = 0.5, b = 1 } }`, ext: "png", width: 3, height: 3, rgb: [3]uint8{0, 128, 255}},
		{name: "jpg", opts: `{ width = 5, height = 4, color = "#00ff00", format = "jpg" }`, ext: "jpg", width: 5, height: 4, rgb: [3]uint8{0, 255, 0}},
	}

	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			path := filepath.Join(dir, c.name+"."+c.ext)
			L := newLuaState(t)
			script := fmt.Sprintf(`
				local ok, err = kwik.image.write(%q, %s)
				if not ok then error(err) end
			`, path, c.opts)
			if err := L.DoString(script); err != nil {
				t.Fatalf("lua error: %v", err)
			}

			data, err := os.ReadFile(path)
			if err != nil {
				t.Fatalf("read: %v", err)
			}
			var img image.Image
			if c.ext == "png" {
				img, err = png.Decode(bytes.NewReader(data))
			} else {
				img, err = jpeg.Decode(bytes.NewReader(data))
			}
			if err != nil {
				t.Fatalf("decode: %v", err)
			}

			b := img.Bounds()
			if b.Dx() != c.width || b.Dy() != c.height {
				t.Errorf("size = %dx%d, want %dx%d", b.Dx(), b.Dy(), c.width, c.height)
			}
			r, g, bl, _ := img.At(0, 0).RGBA()
			got := [3]uint8{uint8(r >> 8), uint8(g >> 8), uint8(bl >> 8)}
			// JPEG is lossy; allow a small tolerance
			close := func(a, b uint8) bool {
				d := int(a) - int(b)
				if d < 0 {
					d = -d
				}
				return d <= (map[bool]int{true: 0, false: 3}[c.ext == "png"])
			}
			if !close(got[0], c.rgb[0]) || !close(got[1], c.rgb[1]) || !close(got[2], c.rgb[2]) {
				t.Errorf("pixel = %v, want %v", got, c.rgb)
			}
		})
	}
}

// TestImageWriteRejectsBadInput keeps the failure contract (nil, message).
func TestImageWriteRejectsBadInput(t *testing.T) {
	dir := t.TempDir()
	cases := []string{
		`{ width = 0, height = 4 }`,
		`{ width = 4, height = 4, color = "not-a-colour" }`,
		`{ width = 4, height = 4, format = "gif" }`,
	}
	for _, opts := range cases {
		path := filepath.Join(dir, "x.out")
		L := newLuaState(t)
		script := fmt.Sprintf(`
			local ok, err = kwik.image.write(%q, %s)
			return tostring(ok) .. "|" .. tostring(err)
		`, path, opts)
		if err := L.DoString(script); err != nil {
			t.Fatalf("lua error: %v", err)
		}
		got := lua.LVAsString(L.Get(-1))
		if !strings.HasPrefix(got, "nil|") {
			t.Errorf("opts %s: got %q, want a nil + message failure", opts, got)
		}
		if _, err := os.Stat(path); err == nil {
			t.Errorf("opts %s: wrote %s despite the failure", opts, path)
		}
	}
}
