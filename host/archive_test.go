package host

import (
	"archive/tar"
	"compress/gzip"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"

	lua "github.com/yuin/gopher-lua"
)

// tarEntry is one fixture entry. A zero typ is a regular file, so the common
// case is terse.
type tarEntry struct {
	name     string
	body     string
	typ      byte
	linkname string
}

// writeTgz builds a real gzip-compressed tar in the test, the way the install
// path receives a downloaded plugin asset (UTILITIES.md §4: no network, the
// `.tgz` is built locally).
func writeTgz(t *testing.T, path string, entries ...tarEntry) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatalf("mkdir %s: %v", filepath.Dir(path), err)
	}
	f, err := os.Create(path)
	if err != nil {
		t.Fatalf("create %s: %v", path, err)
	}
	defer f.Close()

	gz := gzip.NewWriter(f)
	tw := tar.NewWriter(gz)

	for _, e := range entries {
		if e.typ == 0 {
			e.typ = tar.TypeReg
		}
		hdr := &tar.Header{
			Name:     e.name,
			Typeflag: e.typ,
			Mode:     0o644,
			Size:     int64(len(e.body)),
			Linkname: e.linkname,
		}
		if e.typ == tar.TypeDir {
			hdr.Mode = 0o755
			hdr.Size = 0
		}
		if err := tw.WriteHeader(hdr); err != nil {
			t.Fatalf("write header %s: %v", e.name, err)
		}
		if hdr.Size > 0 {
			if _, err := tw.Write([]byte(e.body)); err != nil {
				t.Fatalf("write body %s: %v", e.name, err)
			}
		}
	}

	if err := tw.Close(); err != nil {
		t.Fatalf("close tar: %v", err)
	}
	if err := gz.Close(); err != nil {
		t.Fatalf("close gzip: %v", err)
	}
}

// extractLua drives one kwik.archive.extract call and returns "<files>|<bytes>|<skipped>"
// or "error: <message>".
func extractLua(t *testing.T, L *lua.LState, tgz, dest string, opts string) (string, error) {
	t.Helper()
	script := fmt.Sprintf(`
		local res, err = kwik.archive.extract(%s, %s, %s)
		if not res then return "error: " .. err end
		return string.format("%%d|%%d|%%d", res.files, res.bytes, res.skipped)
	`, luaQuote(tgz), luaQuote(dest), opts)
	if err := L.DoString(script); err != nil {
		return "", err
	}
	return lua.LVAsString(L.Get(-1)), nil
}

// TestArchiveExtractNestedFiles is the happy path: the plugin asset has no
// wrapper directory, so its nested tree must land exactly as authored.
func TestArchiveExtractNestedFiles(t *testing.T) {
	root := t.TempDir()
	tgz := filepath.Join(root, "plugin.tgz")
	dest := filepath.Join(root, "out")

	writeTgz(t, tgz,
		tarEntry{name: "kwik.lua", body: "return 1"},
		tarEntry{name: "kwik/", typ: tar.TypeDir},
		tarEntry{name: "kwik/core.lua", body: "core"},
		tarEntry{name: "kwik/deep/nested.lua", body: "deep"},
	)

	L := newTestState(t)
	got, err := extractLua(t, L, tgz, dest, "{}")
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if want := "3|16|0"; got != want {
		t.Errorf("result = %q, want %q", got, want)
	}

	for name, want := range map[string]string{
		"kwik.lua":             "return 1",
		"kwik/core.lua":        "core",
		"kwik/deep/nested.lua": "deep",
	} {
		path := filepath.Join(dest, filepath.FromSlash(name))
		data, err := os.ReadFile(path)
		if err != nil {
			t.Errorf("read %s: %v", name, err)
			continue
		}
		if string(data) != want {
			t.Errorf("%s = %q, want %q", name, data, want)
		}
	}

	st, err := os.Stat(filepath.Join(dest, "kwik", "deep"))
	if err != nil || !st.IsDir() {
		t.Errorf("parent directories were not created: %v", err)
	}
}

// TestArchiveExtractStripDropsWrapperDir covers the source tarball's one
// wrapper directory ("kwiksher-kwik5-project-template-<sha>/"), which strip
// removes so the payload lands at dest.
func TestArchiveExtractStripDropsWrapperDir(t *testing.T) {
	root := t.TempDir()
	tgz := filepath.Join(root, "source.tgz")
	dest := filepath.Join(root, "out")

	writeTgz(t, tgz,
		tarEntry{name: "wrapper/", typ: tar.TypeDir},
		tarEntry{name: "wrapper/Solar2D/lua_modules/gtween.lua", body: "gtween"},
		tarEntry{name: "wrapper/README.md", body: "readme"},
		tarEntry{name: "toplevel/", typ: tar.TypeDir}, // only one component: stripped away
	)

	L := newTestState(t)
	got, err := extractLua(t, L, tgz, dest, "{ strip = 1 }")
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if want := "2|12|2"; got != want {
		t.Errorf("result = %q, want %q", got, want)
	}
	if _, err := os.Stat(filepath.Join(dest, "wrapper")); err == nil {
		t.Error("strip = 1 left the wrapper directory behind")
	}
	if data := mustRead(t, filepath.Join(dest, "Solar2D", "lua_modules", "gtween.lua")); data != "gtween" {
		t.Errorf("stripped file = %q, want %q", data, "gtween")
	}
	if data := mustRead(t, filepath.Join(dest, "README.md")); data != "readme" {
		t.Errorf("stripped README.md = %q, want %q", data, "readme")
	}

	// strip must be >= 0 — a negative strip has no meaning.
	if _, err := extractLua(t, L, tgz, dest, "{ strip = -1 }"); err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); !strings.HasPrefix(got, "error: ") {
		t.Errorf("strip = -1 = %q, want an error", got)
	}
}

// TestArchiveExtractRejectsEscapes pins the security rule: an entry that leaves
// dest is an error, not a skipped file, and nothing lands outside.
func TestArchiveExtractRejectsEscapes(t *testing.T) {
	cases := []struct {
		name  string
		entry tarEntry
	}{
		{"relative escape", tarEntry{name: "../evil.lua", body: "evil"}},
		{"deep relative escape", tarEntry{name: "a/b/../../../evil.lua", body: "evil"}},
		{"absolute name", tarEntry{name: "/tmp/kwik-archive-escape.lua", body: "evil"}},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			root := t.TempDir()
			tgz := filepath.Join(root, "evil.tgz")
			dest := filepath.Join(root, "out")
			writeTgz(t, tgz,
				tarEntry{name: "ok.lua", body: "ok"},
				tc.entry,
			)

			L := newTestState(t)
			got, err := extractLua(t, L, tgz, dest, "{}")
			if err != nil {
				t.Fatalf("lua error: %v", err)
			}
			if !strings.HasPrefix(got, "error: ") {
				t.Fatalf("result = %q, want an error", got)
			}

			if _, err := os.Stat(filepath.Join(root, "evil.lua")); err == nil {
				t.Error("an entry escaped dest")
			}
			if _, err := os.Stat("/tmp/kwik-archive-escape.lua"); err == nil {
				t.Error("an absolute entry was written")
			}
		})
	}
}

// TestArchiveExtractRejectsCorruptArchive: a non-gzip file must be a diagnosed
// error, not a partial extraction.
func TestArchiveExtractRejectsCorruptArchive(t *testing.T) {
	root := t.TempDir()
	dest := filepath.Join(root, "out")

	corrupt := filepath.Join(root, "corrupt.tgz")
	mustWrite(t, corrupt, "this is not a gzip stream")

	truncated := filepath.Join(root, "truncated.tgz")
	writeTgz(t, truncated, tarEntry{name: "a.lua", body: strings.Repeat("x", 4096)})
	data := mustRead(t, truncated)
	mustWrite(t, truncated, data[:len(data)/2])

	L := newTestState(t)
	for _, path := range []string{corrupt, truncated} {
		got, err := extractLua(t, L, path, dest, "{}")
		if err != nil {
			t.Fatalf("lua error: %v", err)
		}
		if !strings.HasPrefix(got, "error: ") {
			t.Errorf("%s = %q, want an error", filepath.Base(path), got)
		}
	}

	// A missing archive is an error too.
	got, err := extractLua(t, L, filepath.Join(root, "nope.tgz"), dest, "{}")
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if !strings.HasPrefix(got, "error: ") {
		t.Errorf("missing archive = %q, want an error", got)
	}
}

// TestArchiveExtractSkipsOutsideSymlink recreates a symlink only when it stays
// inside dest, and counts the ones it drops (UTILITIES.md §2.3).
func TestArchiveExtractSkipsOutsideSymlink(t *testing.T) {
	root := t.TempDir()
	tgz := filepath.Join(root, "links.tgz")
	dest := filepath.Join(root, "out")

	writeTgz(t, tgz,
		tarEntry{name: "kwik.lua", body: "plugin"},
		tarEntry{name: "inside.lua", typ: tar.TypeSymlink, linkname: "kwik.lua"},
		tarEntry{name: "outside.lua", typ: tar.TypeSymlink, linkname: "../outside.lua"},
		tarEntry{name: "absolute.lua", typ: tar.TypeSymlink, linkname: "/etc/passwd"},
		tarEntry{name: "fifo", typ: tar.TypeFifo},
	)

	L := newTestState(t)
	got, err := extractLua(t, L, tgz, dest, "{}")
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if want := "1|6|3"; got != want {
		t.Errorf("result = %q, want %q", got, want)
	}

	for _, name := range []string{"outside.lua", "absolute.lua", "fifo"} {
		if _, err := os.Lstat(filepath.Join(dest, name)); err == nil {
			t.Errorf("%s was created, want it skipped", name)
		}
	}

	link := filepath.Join(dest, "inside.lua")
	linkTarget, err := os.Readlink(link)
	if err != nil {
		t.Fatalf("inside symlink was not recreated: %v", err)
	}
	if linkTarget != "kwik.lua" {
		t.Errorf("symlink target = %q, want %q", linkTarget, "kwik.lua")
	}
}

// TestArchiveExtractNeverFollowsASymlink: an entry that would be written
// through a symlink the archive itself created is rejected, so the archive
// cannot redirect a write even when the link stays inside dest.
func TestArchiveExtractNeverFollowsASymlink(t *testing.T) {
	root := t.TempDir()
	tgz := filepath.Join(root, "traverse.tgz")
	dest := filepath.Join(root, "out")
	writeTgz(t, tgz,
		tarEntry{name: "target/", typ: tar.TypeDir},
		tarEntry{name: "sub/", typ: tar.TypeDir},
		tarEntry{name: "sub/link", typ: tar.TypeSymlink, linkname: "../target"},
		tarEntry{name: "sub/link/evil.lua", body: "evil"},
	)

	L := newTestState(t)
	got, err := extractLua(t, L, tgz, dest, "{}")
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if !strings.HasPrefix(got, "error: ") {
		t.Fatalf("result = %q, want an error", got)
	}
	if _, err := os.Stat(filepath.Join(dest, "target", "evil.lua")); err == nil {
		t.Error("an entry was written through a symlink")
	}
}
