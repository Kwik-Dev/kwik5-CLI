package gotest

import (
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"testing"
)

// A book whose model declares no audio still has the folders (the PSD pipeline makes
// audios/long, short, sync), so `pack_assets.py` used to pack three empty archives and
// three manifest entries. The store downloaded them and failed with "Unzip error", and
// the manifest claimed audio the book does not have. An empty page folder must pack
// nothing, and a stale archive from an earlier pack must go.
func TestBookserverPackSkipsEmptyPageFolders(t *testing.T) {
	py, err := exec.LookPath("python3")
	if err != nil {
		t.Skip("python3 not on PATH")
	}
	root, err := filepath.Abs("../..")
	if err != nil {
		t.Fatal(err)
	}
	dir := t.TempDir()
	assets := filepath.Join(dir, "Solar2D", "App", "bookQuiet", "assets")
	for _, empty := range []string{"audios/long", "audios/short", "audios/sync"} {
		if err := os.MkdirAll(filepath.Join(assets, empty), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	page := filepath.Join(assets, "images", "page1")
	if err := os.MkdirAll(page, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(page, "bg.png"), []byte("png"), 0o644); err != nil {
		t.Fatal(err)
	}
	server := filepath.Join(dir, "shop")
	// a stale archive from a pack of an older model
	if err := os.MkdirAll(filepath.Join(server, "bookQuiet", "audios"), 0o755); err != nil {
		t.Fatal(err)
	}
	stale := filepath.Join(server, "bookQuiet", "audios", "long.zip")
	if err := os.WriteFile(stale, []byte("PK\x05\x06"), 0o644); err != nil {
		t.Fatal(err)
	}

	cmd := exec.Command(py, filepath.Join(root, "share", "scripts", "pack_assets.py"),
		"bookQuiet", "--server", server, "--quiet")
	cmd.Dir = dir
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("pack failed: %v\n%s", err, out)
	}

	raw, err := os.ReadFile(filepath.Join(server, "bookQuiet", "assets.json"))
	if err != nil {
		t.Fatal(err)
	}
	var manifest map[string][]map[string]map[string]int
	if err := json.Unmarshal(raw, &manifest); err != nil {
		t.Fatalf("manifest is not the store's shape: %v\n%s", err, raw)
	}
	if _, ok := manifest["audios"]; ok {
		t.Errorf("manifest still lists audio for a book with none: %s", raw)
	}
	if _, ok := manifest["images"]; !ok {
		t.Errorf("manifest lost the page it did pack: %s", raw)
	}
	if _, err := os.Stat(stale); !os.IsNotExist(err) {
		t.Errorf("stale audios/long.zip survived the repack")
	}
	if _, err := os.Stat(filepath.Join(server, "bookQuiet", "images", "page1.zip")); err != nil {
		t.Errorf("images/page1.zip was not written: %v", err)
	}
}
