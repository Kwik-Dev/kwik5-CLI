package gotest

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"sync"
	"testing"

	lua "github.com/yuin/gopher-lua"
)

// fontStub is a stub font source. It answers every path with the same body and
// records the paths it was asked for, so a spec can assert which pinned URL the
// CLI resolved and how many downloads it made (the skip and `--force` cases
// differ only in that count).
type fontStub struct {
	*httptest.Server

	mu    sync.Mutex
	paths []string
	body  []byte
}

func newFontStub(t *testing.T, body string) *fontStub {
	t.Helper()
	stub := &fontStub{body: []byte(body)}
	stub.Server = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		stub.mu.Lock()
		stub.paths = append(stub.paths, r.URL.Path)
		stub.mu.Unlock()

		w.Header().Set("Content-Type", "application/octet-stream")
		_, _ = w.Write(stub.body)
	}))
	t.Cleanup(stub.Close)
	return stub
}

func (s *fontStub) requests() []string {
	s.mu.Lock()
	defer s.mu.Unlock()
	return append([]string(nil), s.paths...)
}

// serveFromStub points the catalog at the stub for the duration of the test.
// `KWIK_TEST_FONT_BASE` replaces each entry's scheme+host, so the CLI still asks for
// the pinned path (`/apache/roboto/static/Roboto-Regular.ttf`) — only the origin
// changes. Test-only: nothing in the CLI's help or README mentions it.
func serveFromStub(t *testing.T, stub *fontStub) {
	t.Helper()
	t.Setenv("KWIK_TEST_FONT_BASE", stub.URL)
}

// fontReport is the `--json` document `kwik font fetch` prints.
type fontReport struct {
	Target  string `json:"target"`
	Source  string `json:"source"`
	Book    string `json:"book"`
	DryRun  bool   `json:"dryRun"`
	Changed bool   `json:"changed"`
	Fonts   []struct {
		Name   string `json:"name"`
		File   string `json:"file"`
		Path   string `json:"path"`
		SHA256 string `json:"sha256"`
		Status string `json:"status"`
		Bytes  int64  `json:"bytes"`
	} `json:"fonts"`
}

// runFontCLI runs `kwik font …` in a fresh Lua state with `print` captured (like
// runCLI) and, when digest is not empty, `lib.fonts.catalog` patched to a single
// entry that keeps the real Roboto-Regular name/file/url but expects that
// digest — the stub cannot serve the real 146 KB font, so a spec that wants a
// matching download states its own expectation.
func runFontCLI(t *testing.T, digest string, args ...string) (int, string) {
	t.Helper()
	L := newLuaState(t, args...)

	patch := ""
	if digest != "" {
		patch = fmt.Sprintf(`
		local fonts = require("lib.fonts")
		local real = fonts.catalog()[1]
		fonts.catalog = function()
			return { { name = real.name, file = real.file, url = real.url, sha256 = %q } }
		end
	`, digest)
	}

	err := L.DoString(patch + `
		local cli = require("cli")
		local log = require("lib.log")
		log.set_quiet(true)
		OUT = nil
		print = function(s) OUT = s end
		return cli.main(kwik.args())
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	code := int(lua.LVAsNumber(L.Get(-1)))

	out := ""
	if v := L.GetGlobal("OUT"); v != lua.LNil {
		out = lua.LVAsString(v)
	}
	return code, out
}

func decodeFontReport(t *testing.T, out string) fontReport {
	t.Helper()
	var report fontReport
	if err := json.Unmarshal([]byte(out), &report); err != nil {
		t.Fatalf("report is not JSON: %v (%q)", err, out)
	}
	if len(report.Fonts) != 1 {
		t.Fatalf("report has %d fonts, want 1", len(report.Fonts))
	}
	return report
}

// TestFontFetchDownloadsThenSkips covers the fetch contract end to end against
// a stub: the first run writes the pinned bytes, the second recognises the file
// by its sha256 and downloads nothing, `--force` re-downloads, and `--dry-run`
// plans without a request (SPEC.md §27.3).
func TestFontFetchDownloadsThenSkips(t *testing.T) {
	stub := newFontStub(t, "Roboto-Regular.ttf (stub bytes)\n")
	serveFromStub(t, stub)

	sum := sha256.Sum256(stub.body)
	digest := hex.EncodeToString(sum[:])
	target := filepath.Join(t.TempDir(), "fonts")

	// 1. nothing on disk: the file is downloaded and verified.
	code, out := runFontCLI(t, digest, "font", "fetch", "--target", target, "--json")
	if code != 0 {
		t.Fatalf("first fetch exit code = %d, want 0\n%s", code, out)
	}
	report := decodeFontReport(t, out)
	row := report.Fonts[0]
	if row.Status != "downloaded" {
		t.Errorf("first run status = %q, want downloaded", row.Status)
	}
	if !report.Changed {
		t.Error("first run should report changed=true")
	}
	if row.SHA256 != digest {
		t.Errorf("row sha256 = %q, want %q", row.SHA256, digest)
	}
	if row.Bytes != int64(len(stub.body)) {
		t.Errorf("row bytes = %d, want %d", row.Bytes, len(stub.body))
	}
	if got, err := os.ReadFile(filepath.Join(target, "Roboto-Regular.ttf")); err != nil || string(got) != string(stub.body) {
		t.Errorf("target file = %q, %v; want the stub's bytes", got, err)
	}
	// The pinned path is preserved — the stub only stood in for the origin, so
	// the entry's `/google/fonts/<commit>/apache/roboto/static/…` path is what
	// the CLI asked for.
	want := "/google/fonts/ff11ed915971ee26c88f442f37308142d4217979/apache/roboto/static/Roboto-Regular.ttf"
	if paths := stub.requests(); len(paths) != 1 || paths[0] != want {
		t.Errorf("stub saw %v, want [%s]", paths, want)
	}

	// 2. the digest matches: skipped, and no request is made at all.
	code, out = runFontCLI(t, digest, "font", "fetch", "--target", target, "--json")
	if code != 0 {
		t.Fatalf("second fetch exit code = %d, want 0\n%s", code, out)
	}
	report = decodeFontReport(t, out)
	if report.Fonts[0].Status != "skipped" {
		t.Errorf("second run status = %q, want skipped", report.Fonts[0].Status)
	}
	if report.Changed {
		t.Error("second run should report changed=false")
	}
	if paths := stub.requests(); len(paths) != 1 {
		t.Errorf("the skip made a request: %v", paths)
	}

	// 3. --dry-run plans and makes no request either.
	code, out = runFontCLI(t, digest, "font", "fetch", "--target", target, "--dry-run", "--json")
	if code != 0 {
		t.Fatalf("dry-run exit code = %d, want 0\n%s", code, out)
	}
	report = decodeFontReport(t, out)
	if !report.DryRun || report.Fonts[0].Status != "skipped" {
		t.Errorf("dry run = %+v, want dryRun=true and a skipped file", report)
	}
	if paths := stub.requests(); len(paths) != 1 {
		t.Errorf("the dry run made a request: %v", paths)
	}

	// 4. --force re-downloads the file that is already correct.
	code, out = runFontCLI(t, digest, "font", "fetch", "--target", target, "--force", "--json")
	if code != 0 {
		t.Fatalf("forced fetch exit code = %d, want 0\n%s", code, out)
	}
	report = decodeFontReport(t, out)
	if report.Fonts[0].Status != "downloaded" || !report.Changed {
		t.Errorf("--force = %+v, want downloaded and changed", report)
	}
	if paths := stub.requests(); len(paths) != 2 {
		t.Errorf("--force made %d requests, want 2", len(paths))
	}
}

// TestFontFetchChecksumMismatchIsExit4: the stub serves bytes the catalog does
// not pin, so the download must fail with the network/checksum code and leave
// no font behind (SPEC.md D-L: never a silent file).
func TestFontFetchChecksumMismatchIsExit4(t *testing.T) {
	stub := newFontStub(t, "not the pinned Roboto\n")
	serveFromStub(t, stub)

	target := filepath.Join(t.TempDir(), "fonts")
	// no patched digest: the real catalog entry's sha256 is what is checked.
	code, _ := runFontCLI(t, "", "font", "fetch", "--target", target,
		"--font", "Roboto-Regular", "--json")
	if code != 4 {
		t.Fatalf("exit code = %d, want 4", code)
	}
	if _, err := os.Stat(filepath.Join(target, "Roboto-Regular.ttf")); err == nil {
		t.Error("a mismatched download left a file behind")
	}
	if paths := stub.requests(); len(paths) != 1 {
		t.Errorf("stub saw %v, want one request", paths)
	}
}
