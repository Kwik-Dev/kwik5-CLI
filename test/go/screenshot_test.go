package gotest

import (
	"bytes"
	"net/http"
	"os"
	"path/filepath"
	"testing"
)

// pngBytes is a minimal byte string with the PNG signature; the command checks
// the magic before writing, so the body does not have to decode.
var pngBytes = []byte("\x89PNG\r\n\x1a\n" + "not-a-real-png")

// TestScreenshotWritesTheServersPNG: `kwik screenshot` fetches the Simulator's
// `/api/screenshot` and writes the bytes to the fixed path.
func TestScreenshotWritesTheServersPNG(t *testing.T) {
	root := interactProject(t)
	stub := newCaptureServer(t)
	stub.respond = func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "image/png")
		_, _ = w.Write(pngBytes)
	}

	out := filepath.Join(t.TempDir(), "shot.png")
	code, _ := runCLI(t, "screenshot", "--project", root, "--url", stub.URL, "--out", out)
	if code != 0 {
		t.Fatalf("exit code = %d, want 0", code)
	}

	got := stub.last(t)
	if got.method != http.MethodGet || got.path != "/api/screenshot" {
		t.Errorf("request = %s %s, want GET /api/screenshot", got.method, got.path)
	}

	data, err := os.ReadFile(out)
	if err != nil {
		t.Fatalf("read %s: %v", out, err)
	}
	if !bytes.Equal(data, pngBytes) {
		t.Errorf("file = %q, want the server's bytes", data)
	}
}

// TestScreenshotRendersThePageFirst: naming a book/page issues the same GET the
// server's own routes use, so the capture is of the page asked for.
func TestScreenshotRendersThePageFirst(t *testing.T) {
	root := interactProject(t)
	stub := newCaptureServer(t)
	stub.respond = func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "image/png")
		_, _ = w.Write(pngBytes)
	}

	out := filepath.Join(t.TempDir(), "shot.png")
	code, _ := runCLI(t, "screenshot", "--project", root, "--url", stub.URL,
		"--book", "B", "--page", "page1", "--out", out)
	if code != 0 {
		t.Fatalf("exit code = %d, want 0", code)
	}

	stub.mu.Lock()
	defer stub.mu.Unlock()
	if len(stub.requests) < 2 {
		t.Fatalf("requests = %d, want page selection then screenshot", len(stub.requests))
	}
	if stub.requests[0].path != "/B/page1" {
		t.Errorf("first request = %s, want /B/page1", stub.requests[0].path)
	}
	if stub.requests[1].path != "/api/screenshot" {
		t.Errorf("second request = %s, want /api/screenshot", stub.requests[1].path)
	}
}

// TestScreenshotRejectsANonPNG: a server that answers with something other than
// an image is reported, not written as if it were one.
func TestScreenshotRejectsANonPNG(t *testing.T) {
	root := interactProject(t)
	stub := newCaptureServer(t)
	stub.respond = func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`{"success":true}`))
	}

	out := filepath.Join(t.TempDir(), "shot.png")
	code, _ := runCLI(t, "screenshot", "--project", root, "--url", stub.URL, "--out", out)
	if code != 3 {
		t.Errorf("exit code = %d, want 3", code)
	}
	if _, err := os.Stat(out); err == nil {
		t.Errorf("%s was written for a non-PNG response", out)
	}
}

// TestScreenshotUnreachableIsNetworkFailure mirrors `interact`.
func TestScreenshotUnreachableIsNetworkFailure(t *testing.T) {
	root := interactProject(t)

	code, _ := runCLI(t, "screenshot", "--project", root,
		"--url", "http://127.0.0.1:1", "--out", filepath.Join(t.TempDir(), "shot.png"))
	if code != 4 {
		t.Errorf("exit code = %d, want 4", code)
	}
}
