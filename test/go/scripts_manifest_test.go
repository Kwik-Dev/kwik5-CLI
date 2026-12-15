package gotest

import (
	"encoding/json"
	"io/fs"
	"sort"
	"strings"
	"testing"

	kwik "github.com/Kwik-Dev/kwik5-CLI"
)

// The manifest in share/scripts is the set's index: the loader enumerates it and
// verifies every digest against it. A manifest that disagrees with the tree is
// the same defect as a stale copy one layer down (issue #15 §1.1), and it is
// invisible at run time — a file that is in the tree but not the manifest is
// simply never materialised, so the script that imports it fails with an
// ImportError that looks like a bug in the book.
//
// These tests are the python-free half of the guard: `tools/gen_scripts_manifest.py
// --check` regenerates and compares, which needs python3; this only reads.

type scriptsManifest struct {
	Schema int `json:"schema"`
	Counts struct {
		Scripts   int `json:"scripts"`
		Templates int `json:"templates"`
	} `json:"counts"`
	Scripts map[string]struct {
		File      string   `json:"file"`
		Kind      string   `json:"kind"`
		SHA256    string   `json:"sha256"`
		Requires  []string `json:"requires"`
		MinPython string   `json:"min_python"`
	} `json:"scripts"`
}

func loadManifest(t *testing.T) scriptsManifest {
	t.Helper()
	raw, err := fs.ReadFile(kwik.ShareFS, "share/scripts/manifest.json")
	if err != nil {
		t.Fatalf("no share/scripts/manifest.json in the bundle: %v", err)
	}
	var m scriptsManifest
	if err := json.Unmarshal(raw, &m); err != nil {
		t.Fatalf("share/scripts/manifest.json is not valid JSON: %v", err)
	}
	return m
}

// TestScriptManifestCoversTheTree: every file in share/scripts/ is an entry, and
// every entry is a file. This is the direction the digest check cannot see.
func TestScriptManifestCoversTheTree(t *testing.T) {
	m := loadManifest(t)

	onDisk := map[string]bool{}
	err := fs.WalkDir(kwik.ShareFS, "share/scripts", func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if d.IsDir() || d.Name() == "manifest.json" || strings.HasPrefix(d.Name(), "._") {
			return nil
		}
		if strings.Contains(path, "__pycache__") || strings.HasSuffix(d.Name(), ".pyc") {
			return nil
		}
		onDisk[strings.TrimPrefix(path, "share/scripts/")] = true
		return nil
	})
	if err != nil {
		t.Fatalf("cannot walk share/scripts: %v", err)
	}

	inManifest := map[string]bool{}
	for name, entry := range m.Scripts {
		inManifest[entry.File] = true
		if _, ok := onDisk[entry.File]; !ok {
			t.Errorf("%s is in the manifest but not in the bundle (file %q)", name, entry.File)
		}
		if entry.SHA256 == "" || len(entry.SHA256) != 64 {
			t.Errorf("%s has no sha256 in the manifest", name)
		}
		if entry.Kind != "script" && entry.Kind != "template" {
			t.Errorf("%s has kind %q, want script or template", name, entry.Kind)
		}
		if entry.Kind == "script" && entry.MinPython == "" {
			t.Errorf("%s is a script with no min_python", name)
		}
	}
	for file := range onDisk {
		if !inManifest[file] {
			t.Errorf("%s is in the bundle but not in the manifest — run tools/gen_scripts_manifest.py", file)
		}
	}

	if got := len(m.Scripts); got != m.Counts.Scripts+m.Counts.Templates {
		t.Errorf("counts say %d + %d, the index has %d entries",
			m.Counts.Scripts, m.Counts.Templates, got)
	}
	// 25 scripts, 23 templates. `Scripts/` holds 26 `.py`; the other two are
	// reduced copies of the PSD writer (create_layered_psd_simple.py, 90 lines;
	// create_scene_psd.py, 188 lines) and are deliberately not shipped
	// (D19: one copy, never two — docs/script-coverage.md §6.1). pack_assets.py is
	// the console half of the template's BookServer/compress_assets app.
	if m.Counts.Scripts != 25 || m.Counts.Templates != 23 {
		t.Errorf("the set should be 25 scripts and 23 templates, manifest says %d and %d",
			m.Counts.Scripts, m.Counts.Templates)
	}
}

// TestScriptManifestDigestsAreWellFormed keeps the digests comparable: lowercase
// hex, 64 characters, distinct per file.
func TestScriptManifestDigestsAreDistinct(t *testing.T) {
	m := loadManifest(t)
	seen := map[string]string{}
	for name, entry := range m.Scripts {
		if strings.ToLower(entry.SHA256) != entry.SHA256 {
			t.Errorf("%s: digest %q is not lowercase hex", name, entry.SHA256)
		}
		if other, dup := seen[entry.SHA256]; dup {
			t.Errorf("%s and %s have the same digest (%s) — one of them is a copy", name, other, entry.SHA256)
		}
		seen[entry.SHA256] = name
	}
}

// TestScriptManifestListsEveryDistribution: requirements.txt is gone (D19), so
// the four distributions the pipeline needs must each be claimed by some script.
func TestScriptManifestListsEveryDistribution(t *testing.T) {
	m := loadManifest(t)
	declared := map[string]bool{}
	for _, entry := range m.Scripts {
		for _, dist := range entry.Requires {
			declared[dist] = true
		}
	}
	var missing []string
	for _, dist := range []string{"numpy", "pillow", "psd-tools", "pyyaml"} {
		if !declared[dist] {
			missing = append(missing, dist)
		}
	}
	if len(missing) > 0 {
		sort.Strings(missing)
		t.Errorf("no script declares %s", strings.Join(missing, ", "))
	}
}

// The 752-line writer is the only program in the set that writes a PSD.
//
// Two reduced copies existed in `Scripts/` (create_layered_psd_simple.py, 90
// lines; create_scene_psd.py, 188 lines) and neither produces the overscan or the
// caption scrim. Shipping a second writer is how a book silently loses its bleed
// (docs/script-coverage.md §6.1), so the guard is on behaviour — does this file
// construct and save a PSD? — not on a filename that can be changed.
func TestScriptSetHasOnePSDWriter(t *testing.T) {
	m := loadManifest(t)

	var writers []string
	for name, entry := range m.Scripts {
		raw, err := fs.ReadFile(kwik.ShareFS, "share/scripts/"+entry.File)
		if err != nil {
			t.Fatalf("cannot read %s: %v", entry.File, err)
		}
		body := string(raw)
		if strings.Contains(body, "PSDImage.new") && strings.Contains(body, "psd.save") {
			writers = append(writers, name+" ("+entry.File+")")
		}
	}
	sort.Strings(writers)
	if len(writers) != 1 {
		t.Fatalf("expected exactly one PSD writer, found %d: %s", len(writers), strings.Join(writers, ", "))
	}
	if !strings.HasPrefix(writers[0], "create_layered_psd ") {
		t.Errorf("the PSD writer is %s, want create_layered_psd", writers[0])
	}

	entry, ok := m.Scripts["create_layered_psd"]
	if !ok {
		t.Fatal("create_layered_psd is missing from the set")
	}
	raw, err := fs.ReadFile(kwik.ShareFS, "share/scripts/"+entry.File)
	if err != nil {
		t.Fatalf("cannot read %s: %v", entry.File, err)
	}
	body := string(raw)
	for _, marker := range []string{"fit_to", "extend not in (\"edge\", \"mirror\")", "def chroma_key"} {
		if !strings.Contains(body, marker) {
			t.Errorf("the embedded PSD writer lacks %q — the reduced copy is back", marker)
		}
	}

	// The two reduced copies must not be in the index under any name.
	for _, forbidden := range []string{"create_layered_psd_simple", "create_scene_psd"} {
		if _, present := m.Scripts[forbidden]; present {
			t.Errorf("%s is a reduced copy of the PSD writer and must not ship", forbidden)
		}
	}
}
