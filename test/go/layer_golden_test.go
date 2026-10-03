package gotest

import (
	"flag"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
)

// The A.2 extraction (docs/EDITOR.md §5, docs/EDITOR-TESTING.md §3.6) moves the
// data-returning core of `kwik layer` into lua/lib/layer_ops.lua. The refactor
// is only allowed to preserve behaviour, so this file pins the `--json` document
// of every extracted operation on the reference fixture and on a scratch
// project.
//
// The goldens in testdata/editor/ were captured from the pre-extraction code
// (`go test ./test/go -run TestLayerGolden -update-layer-goldens`) and are
// compared byte for byte afterwards. Absolute project paths are normalized to
// <REF>/<ROOT> first, so the fixture can move without churning the goldens.
var updateLayerGoldens = flag.Bool("update-layer-goldens", false,
	"rewrite test/go/testdata/editor/layer_*.json from the current `--json` output")

// layerGoldenDir holds the L3/L4 goldens of docs/EDITOR-TESTING.md §3.6/§3.8.
func layerGoldenDir() string {
	return filepath.Join("testdata", "editor")
}

// checkLayerGolden replaces each (from, to) path pair in `out` and compares the
// result with the checked-in golden. With -update-layer-goldens it writes the
// golden instead (the capture step of the guardrail).
func checkLayerGolden(t *testing.T, name string, code int, out string, paths ...[2]string) {
	t.Helper()
	if code != 0 {
		t.Fatalf("exit code = %d, want 0", code)
	}
	got := out
	for _, p := range paths {
		got = strings.ReplaceAll(got, p[0], p[1])
	}
	if got == "" {
		t.Fatalf("no --json document on stdout")
	}

	file := filepath.Join(layerGoldenDir(), name)
	if *updateLayerGoldens {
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
		t.Errorf("%s changed:\n%s", name, layerFirstDifference(want, got))
	}
}

// layerFirstDifference points at the first byte that differs, so a mismatch in a
// long single-line JSON document is readable.
func layerFirstDifference(want, got string) string {
	i := 0
	for i < len(want) && i < len(got) && want[i] == got[i] {
		i++
	}
	window := func(s string) string {
		start := i - 80
		if start < 0 {
			start = 0
		}
		end := i + 160
		if end > len(s) {
			end = len(s)
		}
		return s[start:end]
	}
	return "first difference at byte " + strconv.Itoa(i) +
		"\n got … " + window(got) +
		"\nwant … " + window(want)
}

// TestLayerGoldenInspect pins `layer list`, `layer get` (plain and --summary)
// and `layer diff` on the reference fixture. The three pages cover a layer that
// is present with a class (video), one without (audio) and one the layer is
// missing from (image), so the `present=false` and `missing` paths are pinned
// too.
//
// `--pages audio video image` is deliberately spelled that way: lib.args takes
// `audio` as the flag's value and leaves `video`/`image` as positionals, which
// `scaffold.collect_pages` reports positionals-first (video, image, audio). That
// merge is part of the contract, so the goldens pin it rather than a tidier
// repeated-flag spelling.
func TestLayerGoldenInspect(t *testing.T) {
	ref := referenceBook(t)

	cases := []struct {
		name string
		argv []string
	}{
		{
			name: "layer_list.json",
			argv: []string{"layer", "list", "--json", "--project", ref, "--book", "asset"},
		},
		// get/diff: one page with the layer and a class, one page with the
		// layer and no class, one page without the layer
		{
			name: "layer_get.json",
			argv: []string{"layer", "get", "rect_0", "--json", "--project", ref,
				"--book", "asset", "--pages", "audio", "video", "image"},
		},
		{
			name: "layer_get_summary.json",
			argv: []string{"layer", "get", "rect_0", "--summary", "--json", "--project", ref,
				"--book", "asset", "--pages", "audio", "video", "image"},
		},
		{
			name: "layer_diff.json",
			argv: []string{"layer", "diff", "rect_0", "--json", "--project", ref,
				"--book", "asset", "--pages", "audio", "video", "image", "--against", ref},
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			code, out := runCLI(t, tc.argv...)
			checkLayerGolden(t, tc.name, code, out, [2]string{ref, "<REF>"})
		})
	}
}

// TestLayerGoldenDiffChangedLayer pins `layer diff` where the two sides really
// differ: the same book/page/layer on a scratch project carries a hand-written
// `rect_0.lua` (so the status is `different`, with the unified diff) and a
// `rect_0_properties.lua` the reference does not have (`only here`). The
// reference fixture is read, never written.
func TestLayerGoldenDiffChangedLayer(t *testing.T) {
	ref := referenceBook(t)
	root := layerScratchProject(t, "asset", "audio", []string{"rect_0"})

	layers := filepath.Join(root, "Solar2D", "App", "asset", "components", "audio", "layers")
	mustWriteLua(t, filepath.Join(layers, "rect_0.lua"),
		"local parent,root, M = newModule(...)\n--\nM.properties = {\n  width = 111,\n}\n--\nreturn M\n")
	mustWriteLua(t, filepath.Join(layers, "rect_0_properties.lua"),
		"local parent,root, M = newModule(...)\n--\nM.properties = {\n  rotation = 15,\n}\n--\nreturn M\n")

	code, out := runCLI(t, "layer", "diff", "rect_0", "--json", "--project", root,
		"--book", "asset", "--pages", "audio", "--against", ref)
	checkLayerGolden(t, "layer_diff_changed.json", code, out,
		[2]string{ref, "<REF>"}, [2]string{root, "<ROOT>"})
}

// TestLayerGoldenAddSetRemoveRoundTrip pins what the three write operations
// report, in the order a caller runs them: a generated shape layer, a property
// write that creates the override from scratch, and the removal. One scratch
// project is built per run, so the starting tree is always the same.
func TestLayerGoldenAddSetRemoveRoundTrip(t *testing.T) {
	root := layerScratchProject(t, "anim", "page1", []string{"bg"})
	layerShapeTemplates(t, root)

	code, out := runCLI(t, "layer", "add", "logo", "--json",
		"--project", root, "--book", "anim", "--pages", "page1")
	checkLayerGolden(t, "layer_add.json", code, out, [2]string{root, "<ROOT>"})

	code, out = runCLI(t, "layer", "set", "logo", "width=200", "alpha=0.5", "--json",
		"--project", root, "--book", "anim", "--pages", "page1")
	checkLayerGolden(t, "layer_set.json", code, out, [2]string{root, "<ROOT>"})

	code, out = runCLI(t, "layer", "remove", "logo", "--json",
		"--project", root, "--book", "anim", "--pages", "page1")
	checkLayerGolden(t, "layer_remove.json", code, out, [2]string{root, "<ROOT>"})
}

// layerScratchProject writes the minimum `kwik layer` needs: a manifest, the
// project env, a landscape build.settings, one book with one page, and a scene
// naming `layers`. No reference checkout is involved.
func layerScratchProject(t *testing.T, book, page string, layers []string) string {
	t.Helper()
	root := t.TempDir()

	entries := make([]string, 0, len(layers))
	for _, name := range layers {
		entries = append(entries, "      { "+name+"={} },")
	}

	mustWriteLua(t, filepath.Join(root, ".kwik", "project.json"),
		`{"manifestVersion":1,"project":"Layer"}`+"\n")
	mustWriteLua(t, filepath.Join(root, "Solar2D", "main.lua"),
		"local env = require(\"env\")\nenv.book = \""+book+"\"\nenv.page = \""+page+"\"\n")
	mustWriteLua(t, filepath.Join(root, "Solar2D", "build.settings"),
		"orientation = {\n  default = \"landscapeRight\",\n}\n")
	mustWriteLua(t, filepath.Join(root, "Solar2D", "App", book, "index.lua"),
		"local scenes = {\n  \""+page+"\",\n}\nreturn scenes\n")
	mustWriteLua(t, filepath.Join(root, "Solar2D", "App", book, page+".lua"),
		"local sceneName = ...\n"+
			"local scene = require('controller.scene').new(sceneName, {\n"+
			"    components = {\n      layers = {\n"+strings.Join(entries, "\n")+"\n      },\n"+
			"      audios = { },\n      groups = { },\n      timers = { },\n"+
			"      variables = { },\n      page = { }\n    },\n"+
			"    commands = { },\n    onInit = function(scene) print(\"onInit\") end\n})\n--\nreturn scene\n")
	return root
}

// layerShapeTemplates copies the plugin's `shape/` templates into the scratch
// project, which `layer add` renders a generated layer from. They come from the
// reference checkout (`KWIK_SAMPLE_BOOKS`, default `~/GitHub/kwik5-sample-books`),
// the same dependency the layer specs use; without it there is nothing to add.
func layerShapeTemplates(t *testing.T, root string) {
	t.Helper()
	src := shapeTemplateDir(t)
	if src == "" {
		t.Skip("shape templates not found (set KWIK_SAMPLE_BOOKS to a kwik5-sample-books checkout)")
	}
	dst := filepath.Join(root, "Solar2D", "lua_modules", "kwiksher",
		"resources", "template", "components", "pageX", "shape")
	copyTree(t, src, dst)
}

// shapeTemplateDir locates the plugin's shape templates, mirroring
// test/internal/layer/crud_support.lua.
func shapeTemplateDir(t *testing.T) string {
	t.Helper()
	ref := os.Getenv("KWIK_SAMPLE_BOOKS")
	if ref == "" {
		home, err := os.UserHomeDir()
		if err != nil {
			return ""
		}
		ref = filepath.Join(home, "GitHub", "kwik5-sample-books")
	}
	dir := filepath.Join(ref, "Solar2D", "lua_modules", "kwiksher",
		"resources", "template", "components", "pageX", "shape")
	if !fileExists(dir) {
		return ""
	}
	return dir
}

// copyTree copies a directory recursively (Go has no copy_tree).
func copyTree(t *testing.T, src, dst string) {
	t.Helper()
	entries, err := os.ReadDir(src)
	if err != nil {
		t.Fatalf("read %s: %v", src, err)
	}
	if err := os.MkdirAll(dst, 0o755); err != nil {
		t.Fatalf("mkdir %s: %v", dst, err)
	}
	for _, e := range entries {
		from := filepath.Join(src, e.Name())
		to := filepath.Join(dst, e.Name())
		if e.IsDir() {
			copyTree(t, from, to)
			continue
		}
		data, err := os.ReadFile(from)
		if err != nil {
			t.Fatalf("read %s: %v", from, err)
		}
		if err := os.WriteFile(to, data, 0o644); err != nil {
			t.Fatalf("write %s: %v", to, err)
		}
	}
}
