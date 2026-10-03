package gotest

import (
	"flag"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// The A.2 extraction (docs/EDITOR.md §5, docs/EDITOR-TESTING.md §3.6) moves the
// data-returning core of `kwik asset` into lua/lib/asset_ops.lua. The refactor is
// only allowed to preserve behaviour, so this file pins the `--json` document of
// every extracted operation: the three readers on the reference fixture, and the
// three writers on a scratch copy of it (nothing here writes to
// test/reference-books itself).
//
// The goldens in testdata/editor/ were captured from the pre-extraction code
// (`go test ./test/go -run TestAssetGolden -update-asset-goldens`) and are
// compared byte for byte afterwards. Absolute project paths are normalized to
// <REF>/<ROOT> first, so the fixture and the temp copy can move without churning
// the goldens.
var updateAssetGoldens = flag.Bool("update-asset-goldens", false,
	"rewrite test/go/testdata/editor/asset_*.json from the current `--json` output")

// assetGoldenDir holds the L3/L4 goldens of docs/EDITOR-TESTING.md §3.6/§3.8.
func assetGoldenDir() string {
	return filepath.Join("testdata", "editor")
}

// checkAssetGolden replaces each (from, to) path pair in `out` and compares the
// result with the checked-in golden. With -update-asset-goldens it writes the
// golden instead (the capture step of the guardrail). `wantCode` is the exit
// code that operation must have — 3 for the failing paths, which still print
// their report.
func checkAssetGolden(t *testing.T, name string, wantCode, code int, out string, paths ...[2]string) {
	t.Helper()
	if code != wantCode {
		t.Fatalf("exit code = %d, want %d", code, wantCode)
	}
	got := out
	for _, p := range paths {
		got = strings.ReplaceAll(got, p[0], p[1])
	}
	if got == "" {
		t.Fatalf("no --json document on stdout")
	}

	file := filepath.Join(assetGoldenDir(), name)
	if *updateAssetGoldens {
		if err := os.MkdirAll(filepath.Dir(file), 0o755); err != nil {
			t.Fatalf("mkdir: %v", err)
		}
		if err := os.WriteFile(file, []byte(got+"\n"), 0o644); err != nil {
			t.Fatalf("write %s: %v", file, err)
		}
		return
	}

	want := strings.TrimRight(mustRead(t, file), "\n")
	if got != want {
		// the byte-difference helper is shared with the layer goldens (same package)
		t.Errorf("%s changed:\n%s", name, layerFirstDifference(want, got))
	}
}

// TestAssetGoldenReference pins the three read-only verbs on the checked-in
// reference book: `list` (the scan, grouped), `show` (model.lua, links included)
// and `check` (the clean report). None of them writes, so the fixture is safe.
func TestAssetGoldenReference(t *testing.T) {
	ref := referenceBook(t)

	code, out := runCLI(t, "asset", "list", "--json", "--project", ref)
	checkAssetGolden(t, "asset_list.json", 0, code, out, [2]string{ref, "<REF>"})

	code, out = runCLI(t, "asset", "show", "--json", "--project", ref)
	checkAssetGolden(t, "asset_show.json", 0, code, out, [2]string{ref, "<REF>"})

	code, out = runCLI(t, "asset", "check", "--json", "--project", ref)
	checkAssetGolden(t, "asset_check.json", 0, code, out, [2]string{ref, "<REF>"})
}

// TestAssetGoldenScratchWriters pins the three writers on a scratch copy of the
// reference book, in the order a caller runs them. The copy is what makes the
// write path testable: the fixture is read, never written
// (docs/EDITOR-TESTING.md §5 rule 6).
//
// Nothing here needs the plugin's templates: every class file and the audio
// component already exist in the fixture, so `link` edits them in place
// (SPEC.md §23.4) instead of rendering them.
func TestAssetGoldenScratchWriters(t *testing.T) {
	root := assetScratchCopy(t)
	app := filepath.Join(root, "Solar2D", "App", "asset")
	model := filepath.Join(app, "assets", "model.lua")
	classFile := filepath.Join(app, "components", "video", "layers", "ellipse_0_video.lua")
	scene := filepath.Join(app, "video.lua")

	// `sync` on the copy is the byte-for-byte no-op the reference book is
	// consistent by construction for (ROADMAP 2.4).
	before := mustRead(t, model)

	code, out := runCLI(t, "asset", "sync", "--json", "--book", "asset", "--project", root)
	checkAssetGolden(t, "asset_sync.json", 0, code, out, [2]string{root, "<ROOT>"})
	if got := mustRead(t, model); got != before {
		t.Error("a clean sync rewrote model.lua")
	}

	// link, the layer form: ellipse_0 is already linked, so this is the
	// "already-linked asset leaves the model byte-identical" path (link_spec).
	code, out = runCLI(t, "asset", "link", "kwikplanet.mp4", "ellipse_0", "--class", "video",
		"--book", "asset", "--pages", "video", "--json", "--project", root)
	checkAssetGolden(t, "asset_link.json", 0, code, out, [2]string{root, "<ROOT>"})

	// link/unlink, the page-level audio component: a different report shape
	// (`component`, `type`, `name`) and no layer at all (SPEC.md §23.4).
	code, out = runCLI(t, "asset", "link", "Thunder.wav", "--class", "audio", "--type", "short",
		"--page", "audio", "--book", "asset", "--json", "--project", root)
	checkAssetGolden(t, "asset_link_audio.json", 0, code, out, [2]string{root, "<ROOT>"})

	code, out = runCLI(t, "asset", "unlink", "Thunder.wav", "--class", "audio",
		"--page", "audio", "--book", "asset", "--json", "--project", root)
	checkAssetGolden(t, "asset_unlink_audio.json", 0, code, out, [2]string{root, "<ROOT>"})

	// The round trip: `unlink` then `link` must leave the model, the class file
	// and the scene exactly as they were. ellipse_0 is the link's last layer, so
	// the re-link restores the model's own order too.
	want := map[string]string{
		model:     mustRead(t, model),
		classFile: mustRead(t, classFile),
		scene:     mustRead(t, scene),
	}

	code, out = runCLI(t, "asset", "unlink", "kwikplanet.mp4", "ellipse_0", "--class", "video",
		"--book", "asset", "--pages", "video", "--json", "--project", root)
	checkAssetGolden(t, "asset_unlink.json", 0, code, out, [2]string{root, "<ROOT>"})

	if code, _ := runCLI(t, "asset", "link", "kwikplanet.mp4", "ellipse_0", "--class", "video",
		"--book", "asset", "--pages", "video", "--json", "--project", root); code != 0 {
		t.Fatalf("re-link exit code = %d, want 0", code)
	}
	for path, want := range want {
		if got := mustRead(t, path); got != want {
			t.Errorf("the link/unlink round trip did not restore %s\n got %q\nwant %q",
				path, got, want)
		}
	}

	// The failing paths: an entry the files do not have is a `broken` (and
	// `stale`) finding, so `sync` and `check` report it and exit 3; `--prune` is
	// the repair, and restores the model byte for byte.
	repaired := mustRead(t, model)
	ghost := "  videos = {\n    {\n      name = \"ghost.mp4\",\n      path = \"videos\",\n      links = {},\n    },"
	mustWriteLua(t, model, strings.Replace(repaired, "  videos = {", ghost, 1))

	code, out = runCLI(t, "asset", "sync", "--json", "--book", "asset", "--project", root)
	checkAssetGolden(t, "asset_sync_broken.json", 3, code, out, [2]string{root, "<ROOT>"})

	code, out = runCLI(t, "asset", "check", "--json", "--book", "asset", "--project", root)
	checkAssetGolden(t, "asset_check_broken.json", 3, code, out, [2]string{root, "<ROOT>"})

	code, out = runCLI(t, "asset", "sync", "--prune", "--json", "--book", "asset", "--project", root)
	checkAssetGolden(t, "asset_sync_prune.json", 0, code, out, [2]string{root, "<ROOT>"})

	if got := mustRead(t, model); got != repaired {
		t.Errorf("--prune did not restore the model\n got %q\nwant %q", got, repaired)
	}
}

// TestAssetGoldenFailureExitCodes pins the exit codes of the failing paths that
// print no report, which the `--json` goldens cannot: the conflict (3) every
// verb refuses with, and the usage error (1) two of them raise first.
func TestAssetGoldenFailureExitCodes(t *testing.T) {
	root := assetScratchCopy(t)

	cases := []struct {
		name string
		argv []string
		want int
	}{
		{
			name: "list with a book that has no assets/",
			argv: []string{"asset", "list", "--book", "nope", "--project", root},
			want: 3,
		},
		{
			name: "show with a book that has no assets/",
			argv: []string{"asset", "show", "--book", "nope", "--project", root},
			want: 3,
		},
		{
			name: "check with a book that has no assets/",
			argv: []string{"asset", "check", "--book", "nope", "--project", root},
			want: 3,
		},
		{
			name: "link an asset the scan cannot find",
			argv: []string{"asset", "link", "nope.mp4", "rect_0", "--class", "video",
				"--book", "asset", "--pages", "video", "--project", root},
			want: 3,
		},
		{
			name: "link an unknown asset class",
			argv: []string{"asset", "link", "kwikplanet.mp4", "rect_0", "--class", "blink",
				"--book", "asset", "--pages", "video", "--project", root},
			want: 3,
		},
		{
			name: "link without --class is a usage error",
			argv: []string{"asset", "link", "kwikplanet.mp4", "rect_0",
				"--book", "asset", "--pages", "video", "--project", root},
			want: 1,
		},
		{
			name: "unlink an asset the scan cannot find",
			argv: []string{"asset", "unlink", "nope.mp4", "rect_0", "--class", "video",
				"--book", "asset", "--pages", "video", "--project", root},
			want: 3,
		},
		{
			name: "unlink an unknown asset class",
			argv: []string{"asset", "unlink", "kwikplanet.mp4", "rect_0", "--class", "blink",
				"--book", "asset", "--pages", "video", "--project", root},
			want: 3,
		},
		{
			name: "unlink without --class is a usage error",
			argv: []string{"asset", "unlink", "kwikplanet.mp4", "rect_0",
				"--book", "asset", "--pages", "video", "--project", root},
			want: 1,
		},
	}

	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			code, _ := runCLI(t, c.argv...)
			if code != c.want {
				t.Errorf("exit code = %d, want %d", code, c.want)
			}
		})
	}
}

// assetScratchCopy copies the reference book into a temp dir, the way
// test/internal/asset/asset_support.lua does for the Lua specs. The writers are
// only ever run against the copy.
func assetScratchCopy(t *testing.T) string {
	t.Helper()
	root := t.TempDir()
	copyTree(t, referenceBook(t), root)
	return root
}
