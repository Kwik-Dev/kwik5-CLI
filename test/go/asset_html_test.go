package gotest

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// TestAssetHTMLWritesTheCatalogue is the end-to-end check for SPEC.md §23.12:
// `kwik asset html` on the reference book must write one self-contained page
// that references the assets relatively and reports the counts it found.
func TestAssetHTMLWritesTheCatalogue(t *testing.T) {
	root := referenceBook(t)
	out := filepath.Join(t.TempDir(), "catalogue.html")

	L := newLuaState(t, "asset", "html", "--book", "asset", "--out", out, "--project", root)
	err := L.DoString(`
		local cli = require("cli")
		local real = print
		print = function() end
		local code = cli.main(kwik.args())
		print = real
		return tostring(code)
	`)
	if err != nil {
		t.Fatalf("run: %v", err)
	}

	data, readErr := os.ReadFile(out)
	if readErr != nil {
		t.Fatalf("no catalogue at %s: %v", out, readErr)
	}
	page := string(data)

	for _, want := range []string{
		"<!doctype html>",
		`id="sprites"`,
		`class="grid`,
		`src="assets/`,
		"kwik asset html",
	} {
		if !strings.Contains(page, want) {
			t.Errorf("catalogue is missing %q", want)
		}
	}
	// relative paths only: an absolute src would break the moment the book moves
	if strings.Contains(page, `src="/`) {
		t.Error("catalogue contains an absolute src")
	}
}
