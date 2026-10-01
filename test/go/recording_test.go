package gotest

import (
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
)

// recordServer is a stub for the plugin's `/api/recording/*` routes. Every
// request is recorded so the CLI's start query, stop, and DELETE can be
// asserted without a running Simulator.
type recordServer struct {
	*httptest.Server

	mu          sync.Mutex
	calls       []recordedCall
	framesDir   string
	pattern     string
	frames      int
	statusFrame int
}

type recordedCall struct {
	method string
	path   string
	query  string
}

func newRecordServer(t *testing.T) *recordServer {
	t.Helper()
	s := &recordServer{
		framesDir:   t.TempDir(),
		pattern:     "kwikrec-1-frame-%05d.png",
		frames:      3,
		statusFrame: 999999, // always >= the CLI's maxFrames, so the wait returns at once
	}
	s.Server = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		s.mu.Lock()
		s.calls = append(s.calls, recordedCall{method: r.Method, path: r.URL.Path, query: r.URL.RawQuery})
		s.mu.Unlock()

		w.Header().Set("Content-Type", "application/json")
		switch {
		case r.Method == http.MethodDelete && r.URL.Path == "/api/recording":
			_, _ = w.Write([]byte(`{"removed":true}`))
		case r.URL.Path == "/api/recording/start":
			_, _ = fmt.Fprintf(w, `{"id":"kwikrec-1","dir":%q,"pattern":%q,"fps":15,"frame":0}`,
				s.framesDir, s.pattern)
		case r.URL.Path == "/api/recording/status":
			_, _ = fmt.Fprintf(w, `{"recording":true,"id":"kwikrec-1","frame":%d,"maxFrames":1}`,
				s.statusFrame)
		case r.URL.Path == "/api/recording/stop":
			_, _ = fmt.Fprintf(w, `{"id":"kwikrec-1","dir":%q,"pattern":%q,"fps":15,"frames":%d}`,
				s.framesDir, s.pattern, s.frames)
		default:
			http.NotFound(w, r)
		}
	}))
	t.Cleanup(s.Close)
	return s
}

func (s *recordServer) snapshot() []recordedCall {
	s.mu.Lock()
	defer s.mu.Unlock()
	out := make([]recordedCall, len(s.calls))
	copy(out, s.calls)
	return out
}

func (s *recordServer) firstPath(t *testing.T, path string) recordedCall {
	t.Helper()
	for _, call := range s.snapshot() {
		if call.path == path {
			return call
		}
	}
	t.Fatalf("no request to %s; got %v", path, s.snapshot())
	return recordedCall{}
}

func (s *recordServer) hasPath(path string) bool {
	for _, call := range s.snapshot() {
		if call.path == path {
			return true
		}
	}
	return false
}

// ffmpegStub installs an `ffmpeg` script on PATH. It answers `--version` with
// exit 0 (the availability probe) and otherwise records its argv and exits
// `exitCode`. It returns the argv file to read afterwards.
func ffmpegStub(t *testing.T, exitCode int) string {
	t.Helper()
	dir := t.TempDir()
	argsFile := filepath.Join(dir, "argv.txt")
	script := fmt.Sprintf(`#!/bin/sh
if [ "$1" != "--version" ]; then
  for a in "$@"; do printf '%%s\n' "$a"; done > '%s'
  exit %d
fi
exit 0
`, argsFile, exitCode)
	if err := os.WriteFile(filepath.Join(dir, "ffmpeg"), []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", dir+string(os.PathListSeparator)+os.Getenv("PATH"))
	return argsFile
}

// shOnlyPATH points PATH at a directory whose only entry is a `sh` passthrough,
// so a `sh` exists but `ffmpeg` does not.
func shOnlyPATH(t *testing.T) {
	t.Helper()
	dir := t.TempDir()
	script := "#!/bin/sh\nexec /bin/sh \"$@\"\n"
	if err := os.WriteFile(filepath.Join(dir, "sh"), []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", dir)
}

func readLines(t *testing.T, path string) []string {
	t.Helper()
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("read %s: %v", path, err)
	}
	text := strings.TrimRight(string(data), "\n")
	if text == "" {
		return nil
	}
	return strings.Split(text, "\n")
}

// TestRecordStartsStopsAndAssembles is the happy path (SPEC §25.7–§25.8): the
// CLI starts the loop with the requested fps/maxFrames, waits, stops it, and
// runs ffmpeg with the contract's argv, then removes the frames.
func TestRecordStartsStopsAndAssembles(t *testing.T) {
	root := interactProject(t)
	stub := newRecordServer(t)
	argsFile := ffmpegStub(t, 0)

	out := filepath.Join(t.TempDir(), "rec.mp4")
	code, out2 := runCLI(t, "record", "--project", root, "--url", stub.URL,
		"--frames", "1", "--out", out, "--json")
	if code != 0 {
		t.Fatalf("exit code = %d, want 0", code)
	}

	start := stub.firstPath(t, "/api/recording/start")
	if start.method != http.MethodGet {
		t.Errorf("start method = %s, want GET", start.method)
	}
	if start.query != "fps=15&maxFrames=1" {
		t.Errorf("start query = %q, want fps=15&maxFrames=1", start.query)
	}
	if !stub.hasPath("/api/recording/status") {
		t.Error("the CLI never polled /api/recording/status while waiting")
	}
	if !stub.hasPath("/api/recording/stop") {
		t.Error("the CLI never stopped the recording")
	}

	calls := stub.snapshot()
	last := calls[len(calls)-1]
	if last.method != http.MethodDelete || last.path != "/api/recording" {
		t.Errorf("last call = %s %s, want DELETE /api/recording (frames removed)", last.method, last.path)
	}

	want := []string{
		"-y",
		"-framerate", "15",
		"-i", stub.framesDir + "/" + stub.pattern,
		"-c:v", "libx264",
		"-pix_fmt", "yuv420p",
		"-vf", "scale=trunc(iw/2)*2:trunc(ih/2)*2",
		out,
	}
	got := readLines(t, argsFile)
	if strings.Join(got, " ") != strings.Join(want, " ") {
		t.Errorf("ffmpeg argv:\n got %v\nwant %v", got, want)
	}

	var decoded struct {
		Path         string  `json:"path"`
		Frames       int     `json:"frames"`
		FPS          float64 `json:"fps"`
		RequestedFPS float64 `json:"requestedFps"`
		FramesDir    string  `json:"frames_dir"`
	}
	if err := json.Unmarshal([]byte(out2), &decoded); err != nil {
		t.Fatalf("output is not JSON: %v (%s)", err, out2)
	}
	if decoded.Path != out || decoded.Frames != 3 || decoded.RequestedFPS != 15 {
		t.Errorf("json = %+v, want path=%s frames=3 requestedFps=15", decoded, out)
	}
	if decoded.FramesDir != stub.framesDir {
		t.Errorf("frames_dir = %q, want %q", decoded.FramesDir, stub.framesDir)
	}
}

// TestRecordKeepFramesSkipsDelete keeps the frame files for inspection.
func TestRecordKeepFramesSkipsDelete(t *testing.T) {
	root := interactProject(t)
	stub := newRecordServer(t)
	ffmpegStub(t, 0)

	code, _ := runCLI(t, "record", "--project", root, "--url", stub.URL,
		"--frames", "1", "--keep-frames", "--out", filepath.Join(t.TempDir(), "rec.mp4"))
	if code != 0 {
		t.Fatalf("exit code = %d, want 0", code)
	}
	if stub.hasPath("/api/recording") {
		t.Error("--keep-frames still issued DELETE /api/recording")
	}
}

// TestRecordSecondsMapToMaxFrames pins `--seconds`/`--fps` → `maxFrames` and the
// per-second JSON. `ffmpeg` is not reached (the stub server reports no frames),
// so the mapping is asserted without an assembly.
func TestRecordSecondsMapToMaxFrames(t *testing.T) {
	root := interactProject(t)
	stub := newRecordServer(t)
	stub.frames = 0 // stop reports no frames → exit 3 before ffmpeg

	code, _ := runCLI(t, "record", "--project", root, "--url", stub.URL,
		"--seconds", "3", "--fps", "10", "--out", filepath.Join(t.TempDir(), "rec.mp4"))
	if code != 3 {
		t.Fatalf("exit code = %d, want 3 (no frames)", code)
	}
	start := stub.firstPath(t, "/api/recording/start")
	if start.query != "fps=10&maxFrames=30" {
		t.Errorf("start query = %q, want fps=10&maxFrames=30", start.query)
	}
}

// TestRecordCapsMaxFrames clamps to the route's 1800-frame cap.
func TestRecordCapsMaxFrames(t *testing.T) {
	root := interactProject(t)
	stub := newRecordServer(t)
	stub.frames = 0

	// 600 s × 15 fps = 9000 → capped at 1800
	code, _ := runCLI(t, "record", "--project", root, "--url", stub.URL,
		"--seconds", "600", "--out", filepath.Join(t.TempDir(), "rec.mp4"))
	if code != 3 {
		t.Fatalf("exit code = %d, want 3 (no frames)", code)
	}
	start := stub.firstPath(t, "/api/recording/start")
	if start.query != "fps=15&maxFrames=1800" {
		t.Errorf("start query = %q, want fps=15&maxFrames=1800", start.query)
	}
}

// TestRecordMoveOutputUsesMovFormat: a `.mov --out` keeps H.264 in a mov.
func TestRecordMoveOutputUsesMovFormat(t *testing.T) {
	root := interactProject(t)
	stub := newRecordServer(t)
	argsFile := ffmpegStub(t, 0)

	code, _ := runCLI(t, "record", "--project", root, "--url", stub.URL,
		"--frames", "1", "--out", filepath.Join(t.TempDir(), "rec.mov"))
	if code != 0 {
		t.Fatalf("exit code = %d, want 0", code)
	}
	got := strings.Join(readLines(t, argsFile), " ")
	if !strings.Contains(got, "-f mov") {
		t.Errorf("ffmpeg argv missing `-f mov`: %s", got)
	}
}

// TestRecordMissingFfmpegIsConflict: no `ffmpeg` on PATH → exit 3, frames kept.
func TestRecordMissingFfmpegIsConflict(t *testing.T) {
	root := interactProject(t)
	stub := newRecordServer(t)
	shOnlyPATH(t)

	code, _ := runCLI(t, "record", "--project", root, "--url", stub.URL,
		"--frames", "1", "--out", filepath.Join(t.TempDir(), "rec.mp4"))
	if code != 3 {
		t.Errorf("exit code = %d, want 3 (ffmpeg missing)", code)
	}
	if stub.hasPath("/api/recording") {
		t.Error("frames were deleted even though ffmpeg failed")
	}
}

// TestRecordFfmpegFailureIsConflict: a non-zero ffmpeg is exit 3.
func TestRecordFfmpegFailureIsConflict(t *testing.T) {
	root := interactProject(t)
	stub := newRecordServer(t)
	ffmpegStub(t, 1)

	code, _ := runCLI(t, "record", "--project", root, "--url", stub.URL,
		"--frames", "1", "--out", filepath.Join(t.TempDir(), "rec.mp4"))
	if code != 3 {
		t.Errorf("exit code = %d, want 3 (ffmpeg failed)", code)
	}
	if stub.hasPath("/api/recording") {
		t.Error("frames were deleted even though ffmpeg failed")
	}
}

// TestRecordStopSkipsAssembly: `--stop` reports the hand-run recording and
// assembles nothing.
func TestRecordStopSkipsAssembly(t *testing.T) {
	root := interactProject(t)
	stub := newRecordServer(t)
	argsFile := ffmpegStub(t, 0)

	code, out := runCLI(t, "record", "--project", root, "--url", stub.URL,
		"--stop", "--json")
	if code != 0 {
		t.Fatalf("exit code = %d, want 0", code)
	}
	if stub.hasPath("/api/recording/start") {
		t.Error("--stop started a recording")
	}
	if _, err := os.Stat(argsFile); err == nil {
		t.Error("--stop ran ffmpeg")
	}

	var decoded struct {
		Frames       int  `json:"frames"`
		WasRecording bool `json:"wasRecording"`
	}
	if err := json.Unmarshal([]byte(out), &decoded); err != nil {
		t.Fatalf("output is not JSON: %v (%s)", err, out)
	}
	if decoded.Frames != 3 || !decoded.WasRecording {
		t.Errorf("--stop json = %+v, want frames=3 wasRecording=true", decoded)
	}
}

// TestRecordUnreachableIsNetworkFailure mirrors `screenshot`/`interact`.
func TestRecordUnreachableIsNetworkFailure(t *testing.T) {
	root := interactProject(t)

	code, _ := runCLI(t, "record", "--project", root, "--url", "http://127.0.0.1:1",
		"--frames", "1", "--out", filepath.Join(t.TempDir(), "rec.mp4"))
	if code != 4 {
		t.Errorf("exit code = %d, want 4", code)
	}
}
