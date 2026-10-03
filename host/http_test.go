package host

import (
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"

	lua "github.com/yuin/gopher-lua"
)

// TestHTTPRequestPostsJSON covers the binding the interaction endpoint is
// driven with: a table body becomes JSON, headers are sent, and the response is
// returned (rather than written to a file, as download does).
func TestHTTPRequestPostsJSON(t *testing.T) {
	var gotBody string
	var gotHeader, gotContentType string

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		gotBody = string(body)
		gotHeader = r.Header.Get("X-Test")
		gotContentType = r.Header.Get("Content-Type")
		w.Header().Set("X-Reply", "yes")
		_, _ = w.Write([]byte(`{"success":true}`))
	}))
	defer srv.Close()

	L := newTestState(t)
	err := L.DoString(`
		local r, err = kwik.http.request("POST", ` + luaQuote(srv.URL) + `, {
			body = { layer = "kwkwitch", channel = "tap" },
			headers = { ["X-Test"] = "yes" },
		})
		if not r then error(err) end
		return table.concat({
			tostring(r.status),
			tostring(r.ok),
			r.body,
			r.headers["X-Reply"],
		}, "|")
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}

	want := `200|true|{"success":true}|yes`
	if got := lua.LVAsString(L.Get(-1)); got != want {
		t.Errorf("response = %q, want %q", got, want)
	}
	if gotContentType != "application/json" {
		t.Errorf("Content-Type = %q, want application/json", gotContentType)
	}
	if gotHeader != "yes" {
		t.Errorf("X-Test = %q, want yes", gotHeader)
	}
	if gotBody != `{"channel":"tap","layer":"kwkwitch"}` {
		t.Errorf("body = %s", gotBody)
	}
}

// TestHTTPRequestKeepsAStringBodyVerbatim: a caller that already has the wire
// form must not get it re-encoded.
func TestHTTPRequestKeepsAStringBodyVerbatim(t *testing.T) {
	var gotBody, gotContentType string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		gotBody = string(body)
		gotContentType = r.Header.Get("Content-Type")
		_, _ = w.Write([]byte("ok"))
	}))
	defer srv.Close()

	L := newTestState(t)
	err := L.DoString(`
		local r, err = kwik.http.request("POST", ` + luaQuote(srv.URL) + `, { body = "raw text" })
		if not r then error(err) end
		return tostring(r.status) .. "|" .. r.body
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got != "200|ok" {
		t.Errorf("response = %q, want %q", got, "200|ok")
	}
	if gotBody != "raw text" {
		t.Errorf("body = %q, want %q", gotBody, "raw text")
	}
	if gotContentType != "" {
		t.Errorf("Content-Type = %q, want empty for a verbatim body", gotContentType)
	}
}

// TestHTTPRequestNon2xxIsAResult: the endpoint carries errors in the body, and a
// caller may want to read an error response, so a non-2xx status is returned
// with ok=false rather than raised.
func TestHTTPRequestNon2xxIsAResult(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusBadGateway)
		_, _ = w.Write([]byte("upstream down"))
	}))
	defer srv.Close()

	L := newTestState(t)
	err := L.DoString(`
		local r, err = kwik.http.request("GET", ` + luaQuote(srv.URL) + `)
		if not r then error(err) end
		return tostring(r.status) .. "|" .. tostring(r.ok) .. "|" .. r.body
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got != "502|false|upstream down" {
		t.Errorf("response = %q, want %q", got, "502|false|upstream down")
	}
}

// TestHTTPRequestUnreachableIsAnError: a connection failure follows kwik's
// (nil, message) convention.
func TestHTTPRequestUnreachableIsAnError(t *testing.T) {
	L := newTestState(t)
	err := L.DoString(`
		local r, err = kwik.http.request("GET", "http://127.0.0.1:1")
		return tostring(r == nil) .. "|" .. tostring(err ~= nil)
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got != "true|true" {
		t.Errorf("(r==nil,err~=nil) = %q, want true|true", got)
	}
}

// TestHTTPDownloadWritesTheFileAndReportsItsHash covers the SPEC.md §15 promise:
// the body lands at dest, and `{sha256, bytes}` describes what was written.
func TestHTTPDownloadWritesTheFileAndReportsItsHash(t *testing.T) {
	body := "hello world\n"
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = io.WriteString(w, body)
	}))
	defer srv.Close()

	dir := t.TempDir()
	dest := filepath.Join(dir, "nested", "file.bin")

	L := newTestState(t)
	err := L.DoString(`
		local r, err = kwik.http.download(` + luaQuote(srv.URL+"/file.bin") + `, ` + luaQuote(dest) + `, { progress = false })
		if not r then error(err) end
		return tostring(r.sha256) .. "|" .. tostring(r.bytes)
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}

	sum := sha256.Sum256([]byte(body))
	want := hex.EncodeToString(sum[:]) + "|" + strconv.Itoa(len(body))
	if got := lua.LVAsString(L.Get(-1)); got != want {
		t.Errorf("download result = %q, want %q", got, want)
	}

	data, err := os.ReadFile(dest)
	if err != nil {
		t.Fatalf("read dest: %v", err)
	}
	if string(data) != body {
		t.Errorf("dest = %q, want %q", data, body)
	}
}

// TestHTTPDownloadNon200LeavesNoFile: a failed download must not leave a
// truncated or partial file behind (the temporary-file contract).
func TestHTTPDownloadNon200LeavesNoFile(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Error(w, "nope", http.StatusNotFound)
	}))
	defer srv.Close()

	dir := t.TempDir()
	dest := filepath.Join(dir, "file.bin")

	L := newTestState(t)
	err := L.DoString(`
		local r, err = kwik.http.download(` + luaQuote(srv.URL) + `, ` + luaQuote(dest) + `, { progress = false })
		return tostring(r == nil) .. "|" .. tostring(err ~= nil)
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got != "true|true" {
		t.Errorf("(r==nil,err~=nil) = %q, want true|true", got)
	}
	assertNoFile(t, dest)
	assertNoTempFiles(t, dir)
}

// TestHTTPDownloadChecksum covers both directions of opts.sha256: a mismatch is
// an error with no file, a match installs the file.
func TestHTTPDownloadChecksum(t *testing.T) {
	body := "payload"
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = io.WriteString(w, body)
	}))
	defer srv.Close()

	sum := sha256.Sum256([]byte(body))
	good := hex.EncodeToString(sum[:])

	dir := t.TempDir()
	badDest := filepath.Join(dir, "bad.bin")
	goodDest := filepath.Join(dir, "good.bin")

	L := newTestState(t)
	err := L.DoString(`
		local r, err = kwik.http.download(` + luaQuote(srv.URL) + `, ` + luaQuote(badDest) + `, { sha256 = "deadbeef", progress = false })
		local bad = tostring(r == nil) .. "|" .. tostring(err ~= nil)

		local ok, oerr = kwik.http.download(` + luaQuote(srv.URL) + `, ` + luaQuote(goodDest) + `, { sha256 = ` + luaQuote(good) + `, progress = false })
		if not ok then error(oerr) end
		return bad
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got != "true|true" {
		t.Errorf("checksum mismatch = %q, want true|true", got)
	}
	assertNoFile(t, badDest)
	assertNoTempFiles(t, dir)

	data, err := os.ReadFile(goodDest)
	if err != nil {
		t.Fatalf("read good dest: %v", err)
	}
	if string(data) != body {
		t.Errorf("good dest = %q, want %q", data, body)
	}
}

func assertNoFile(t *testing.T, path string) {
	t.Helper()
	if _, err := os.Stat(path); err == nil {
		t.Errorf("%s exists, want it absent", path)
	}
}

// assertNoTempFiles guards the atomic-write contract: no `.kwik-download-*`
// scratch file and no leftover `.partial`.
func assertNoTempFiles(t *testing.T, dir string) {
	t.Helper()
	entries, err := os.ReadDir(dir)
	if err != nil {
		t.Fatalf("read %s: %v", dir, err)
	}
	for _, e := range entries {
		if strings.HasPrefix(e.Name(), ".kwik-download-") || strings.HasSuffix(e.Name(), ".partial") {
			t.Errorf("temporary file %s left behind", e.Name())
		}
	}
}

// TestHTTPDownloadResumesFromAPartial covers ISSUES #12: a `.partial` left by a
// failed run is continued with a Range request instead of starting over.
func TestHTTPDownloadResumesFromAPartial(t *testing.T) {
	body := "0123456789abcdefghijklmnopqrstuvwxyz"
	const cut = 12

	var gotRange string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if rng := r.Header.Get("Range"); rng != "" {
			gotRange = rng
			w.Header().Set("Content-Range", fmt.Sprintf("bytes %d-%d/%d", cut, len(body)-1, len(body)))
			w.WriteHeader(http.StatusPartialContent)
			_, _ = io.WriteString(w, body[cut:])
			return
		}
		_, _ = io.WriteString(w, body)
	}))
	defer srv.Close()

	dir := t.TempDir()
	dest := filepath.Join(dir, "file.bin")
	if err := os.WriteFile(dest+".partial", []byte(body[:cut]), 0o644); err != nil {
		t.Fatalf("seed partial: %v", err)
	}

	L := newTestState(t)
	err := L.DoString(`
		local r, err = kwik.http.download(` + luaQuote(srv.URL) + `, ` + luaQuote(dest) + `, { progress = false })
		if not r then error(err) end
		return tostring(r.bytes) .. "|" .. tostring(r.resumed)
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}

	want := strconv.Itoa(len(body)) + "|true"
	if got := lua.LVAsString(L.Get(-1)); got != want {
		t.Errorf("(bytes|resumed) = %q, want %q", got, want)
	}
	if gotRange != fmt.Sprintf("bytes=%d-", cut) {
		t.Errorf("Range header = %q, want bytes=%d-", gotRange, cut)
	}
	if data, err := os.ReadFile(dest); err != nil || string(data) != body {
		t.Errorf("dest = %q (err %v), want the whole body", data, err)
	}
	assertNoTempFiles(t, dir)
}

// TestHTTPDownloadServerIgnoringRangeRestarts: a server that answers 200 (not
// 206) to a Range request must not append the full body to the partial.
func TestHTTPDownloadServerIgnoringRangeRestarts(t *testing.T) {
	body := "the whole file"
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = io.WriteString(w, body) // ignores Range, always 200
	}))
	defer srv.Close()

	dir := t.TempDir()
	dest := filepath.Join(dir, "file.bin")
	if err := os.WriteFile(dest+".partial", []byte("stale garbage"), 0o644); err != nil {
		t.Fatalf("seed partial: %v", err)
	}

	L := newTestState(t)
	err := L.DoString(`
		local r, err = kwik.http.download(` + luaQuote(srv.URL) + `, ` + luaQuote(dest) + `, { progress = false })
		if not r then error(err) end
		return tostring(r.resumed)
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got != "false" {
		t.Errorf("resumed = %q, want false when the server ignored the range", got)
	}
	if data, err := os.ReadFile(dest); err != nil || string(data) != body {
		t.Errorf("dest = %q (err %v), want %q", data, err, body)
	}
	assertNoTempFiles(t, dir)
}

// TestHTTPDownloadResumeFalseStartsOver: opts.resume = false ignores a partial.
func TestHTTPDownloadResumeFalseStartsOver(t *testing.T) {
	body := "fresh"
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Range") != "" {
			t.Errorf("resume=false still sent a Range header")
		}
		_, _ = io.WriteString(w, body)
	}))
	defer srv.Close()

	dir := t.TempDir()
	dest := filepath.Join(dir, "file.bin")
	if err := os.WriteFile(dest+".partial", []byte("stale garbage"), 0o644); err != nil {
		t.Fatalf("seed partial: %v", err)
	}

	L := newTestState(t)
	err := L.DoString(`
		local r, err = kwik.http.download(` + luaQuote(srv.URL) + `, ` + luaQuote(dest) + `, { progress = false, resume = false })
		if not r then error(err) end
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if data, err := os.ReadFile(dest); err != nil || string(data) != body {
		t.Errorf("dest = %q (err %v), want %q", data, err, body)
	}
	assertNoTempFiles(t, dir)
}

// TestHTTPDownload416InstallsACompletePartial: a 416 means the partial already
// covers the file; it is verified and installed.
func TestHTTPDownload416InstallsACompletePartial(t *testing.T) {
	body := "complete"
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusRequestedRangeNotSatisfiable)
	}))
	defer srv.Close()

	dir := t.TempDir()
	dest := filepath.Join(dir, "file.bin")
	if err := os.WriteFile(dest+".partial", []byte(body), 0o644); err != nil {
		t.Fatalf("seed partial: %v", err)
	}
	sum := sha256.Sum256([]byte(body))

	L := newTestState(t)
	err := L.DoString(`
		local r, err = kwik.http.download(` + luaQuote(srv.URL) + `, ` + luaQuote(dest) +
		`, { progress = false, sha256 = ` + luaQuote(hex.EncodeToString(sum[:])) + ` })
		if not r then error(err) end
		return tostring(r.resumed)
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got != "true" {
		t.Errorf("resumed = %q, want true", got)
	}
	if data, err := os.ReadFile(dest); err != nil || string(data) != body {
		t.Errorf("dest = %q (err %v), want %q", data, err, body)
	}
	assertNoTempFiles(t, dir)
}
