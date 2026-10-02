package host

import (
	"os"
	"path/filepath"
	"testing"

	lua "github.com/yuin/gopher-lua"
)

func mustWrite(t *testing.T, path, content string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatalf("mkdir %s: %v", filepath.Dir(path), err)
	}
	if err := os.WriteFile(path, []byte(content), 0o644); err != nil {
		t.Fatalf("write %s: %v", path, err)
	}
}

func mustRead(t *testing.T, path string) string {
	t.Helper()
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("read %s: %v", path, err)
	}
	return string(data)
}

// TestCopyTreeMergesIntoExistingDir pins the behaviour that the installer
// relies on: copying a lua_modules tree over an existing lua_modules merges the
// contents instead of nesting a second lua_modules inside it. (An earlier
// reading of the shell script claimed this nested; SPEC.md B3 retracts that.)
func TestCopyTreeMergesIntoExistingDir(t *testing.T) {
	root := t.TempDir()
	src := filepath.Join(root, "release", "lua_modules")
	dst := filepath.Join(root, "Solar2D", "lua_modules")

	mustWrite(t, filepath.Join(src, "gtween.lua"), "gtween")
	mustWrite(t, filepath.Join(src, "kwiksher", "kwik.lua"), "new plugin")
	mustWrite(t, filepath.Join(src, "materialui", "init.lua"), "materialui")

	// The destination already exists and already holds the plugin, exactly as
	// update_kwik.sh leaves it before the merge.
	mustWrite(t, filepath.Join(dst, "kwiksher", "kwik.lua"), "old plugin")

	if err := copyTree(src, dst); err != nil {
		t.Fatalf("copyTree: %v", err)
	}

	if got := mustRead(t, filepath.Join(dst, "gtween.lua")); got != "gtween" {
		t.Errorf("merged file gtween.lua = %q, want %q", got, "gtween")
	}
	if got := mustRead(t, filepath.Join(dst, "materialui", "init.lua")); got != "materialui" {
		t.Errorf("nested file materialui/init.lua = %q, want %q", got, "materialui")
	}
	if got := mustRead(t, filepath.Join(dst, "kwiksher", "kwik.lua")); got != "new plugin" {
		t.Errorf("existing file not overwritten: %q", got)
	}
	if _, err := os.Stat(filepath.Join(dst, "lua_modules")); err == nil {
		t.Error("copyTree nested the source directory instead of merging it")
	}
	if _, err := os.Stat(filepath.Join(dst, "kwiksher", "lua_modules")); err == nil {
		t.Error("copyTree nested inside a pre-existing subdirectory")
	}
}

func TestCopyTreeCreatesDestination(t *testing.T) {
	root := t.TempDir()
	src := filepath.Join(root, "src")
	dst := filepath.Join(root, "a", "b", "dst")
	mustWrite(t, filepath.Join(src, "file.txt"), "hello")

	if err := copyTree(src, dst); err != nil {
		t.Fatalf("copyTree: %v", err)
	}
	if got := mustRead(t, filepath.Join(dst, "file.txt")); got != "hello" {
		t.Errorf("file.txt = %q, want %q", got, "hello")
	}
}

func TestCopyTreeFromFile(t *testing.T) {
	root := t.TempDir()
	src := filepath.Join(root, "one.txt")
	dst := filepath.Join(root, "two.txt")
	mustWrite(t, src, "content")

	if err := copyTree(src, dst); err != nil {
		t.Fatalf("copyTree: %v", err)
	}
	if got := mustRead(t, dst); got != "content" {
		t.Errorf("copy = %q, want %q", got, "content")
	}
}

func TestCopyTreeMissingSource(t *testing.T) {
	root := t.TempDir()
	if err := copyTree(filepath.Join(root, "nope"), filepath.Join(root, "dst")); err == nil {
		t.Fatal("expected an error for a missing source")
	}
}

// TestCopyTreePreservesMode keeps executable bits intact, since the installer
// merges trees that contain scripts.
func TestCopyTreePreservesMode(t *testing.T) {
	root := t.TempDir()
	src := filepath.Join(root, "src")
	dst := filepath.Join(root, "dst")
	script := filepath.Join(src, "run.sh")
	mustWrite(t, script, "#!/bin/sh\n")
	if err := os.Chmod(script, 0o755); err != nil {
		t.Fatalf("chmod: %v", err)
	}

	if err := copyTree(src, dst); err != nil {
		t.Fatalf("copyTree: %v", err)
	}

	st, err := os.Stat(filepath.Join(dst, "run.sh"))
	if err != nil {
		t.Fatalf("stat: %v", err)
	}
	if st.Mode().Perm()&0o100 == 0 {
		t.Errorf("executable bit lost: mode %v", st.Mode().Perm())
	}
}

// TestFSSHA256HashesAFile pins the digest `kwik font fetch` compares a target
// against: the same sha256 hex string (and byte count) `kwik.http.download`
// reports and verifies, so a file the CLI downloaded itself is recognised as
// already matching (SPEC.md §27.3).
func TestFSSHA256HashesAFile(t *testing.T) {
	path := filepath.Join(t.TempDir(), "Roboto-Regular.ttf")
	mustWrite(t, path, "abc")

	L := newTestState(t)
	err := L.DoString(`
		local digest, derr = kwik.fs.sha256(` + luaQuote(path) + `)
		if not digest then error(derr) end
		return digest.sha256 .. "|" .. tostring(digest.bytes)
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}

	// sha256("abc") — the well-known vectors for "a" and "abc".
	want := "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad|3"
	if got := lua.LVAsString(L.Get(-1)); got != want {
		t.Errorf("kwik.fs.sha256 = %q, want %q", got, want)
	}
}

// TestFSSHA256MissingFile: an absent path is (nil, err), the convention every
// kwik.fs reader follows, so the caller can fall back instead of crashing.
func TestFSSHA256MissingFile(t *testing.T) {
	L := newTestState(t)
	err := L.DoString(`
		local digest, derr = kwik.fs.sha256(` + luaQuote(filepath.Join(t.TempDir(), "nope.ttf")) + `)
		return tostring(digest) .. "|" .. tostring(derr ~= nil and derr ~= "")
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got != "nil|true" {
		t.Errorf("sha256 of a missing file = %q, want %q", got, "nil|true")
	}
}
