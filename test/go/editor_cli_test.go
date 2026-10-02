package gotest

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"

	lua "github.com/yuin/gopher-lua"
)

// The argv layer of `kwik editor` (docs/EDITOR.md §6, docs/EDITOR-TESTING.md
// §3.4, L2). The session tests in editor_test.go drive
// `lua/lib/editor_session.lua` with its options directly; this harness drives
// `cli.main` instead, so `lua/commands/editor.lua` is the thing that wires argv
// into `session.run` — what a user's `kwik editor --headless --continue --out
// <file> --dry-run` actually goes through — and the bare `kwik editor` form is
// exercised against the stub server.
//
// `io.read` is the script, `print` is the collector (the session writes its
// answer lines through it), and `io.stderr` is a second collector, because
// cli.lua reports a diagnosed failure there rather than on stdout.
const editorCLIScript = `
local cli = require("cli")
local log = require("lib.log")
log.set_quiet(true)

local feed = KWIK_TEST_LINES or {}
local cursor = 0
io.read = function()
  cursor = cursor + 1
  return feed[cursor]
end

local output, errors = {}, {}
print = function(text) output[#output + 1] = tostring(text) end
io.stderr = { write = function(_, text) errors[#errors + 1] = tostring(text) end }

local code = cli.main(kwik.args())
OUT = table.concat(output, "\n")
ERR = table.concat(errors, "")
return code
`

// runEditorCLI runs cli.main in a fresh Lua state: `script` is the stdin
// (one element per line) and `args` is the argv. It returns the exit code, the
// lines `print` was handed (joined) and whatever cli.lua wrote to stderr.
func runEditorCLI(t *testing.T, script []string, args ...string) (int, string, string) {
	t.Helper()
	L := newLuaState(t, args...)

	lines := L.NewTable()
	for i, line := range script {
		lines.RawSetInt(i+1, lua.LString(line))
	}
	L.SetGlobal("KWIK_TEST_LINES", lines)

	if err := L.DoString(editorCLIScript); err != nil {
		t.Fatalf("lua error: %v", err)
	}
	code := int(lua.LVAsNumber(L.Get(-1)))

	global := func(name string) string {
		if v := L.GetGlobal(name); v != lua.LNil {
			return lua.LVAsString(v)
		}
		return ""
	}
	return code, global("OUT"), global("ERR")
}

// editorCLIResponses decodes the session's answer lines, in order.
func editorCLIResponses(t *testing.T, out string) []editorResponse {
	t.Helper()
	var responses []editorResponse
	for _, line := range strings.Split(out, "\n") {
		if strings.TrimSpace(line) == "" {
			continue
		}
		var response editorResponse
		if err := json.Unmarshal([]byte(line), &response); err != nil {
			t.Fatalf("answer line is not JSON: %v (%s)", err, line)
		}
		responses = append(responses, response)
	}
	return responses
}

// TestEditorCLIHeadlessContinueKeepsReading: `--continue` reaches `session.run`
// through the command, so the stream answers every line and the process still
// exits with the first failure's code (docs/EDITOR.md §7).
func TestEditorCLIHeadlessContinueKeepsReading(t *testing.T) {
	root := interactProject(t)
	script := []string{
		`{"id":1,"cmd":"state"}`,
		`{"id":2,"cmd":"widget"}`,
		`{"id":3,"cmd":"state"}`,
	}

	code, out, _ := runEditorCLI(t, script, "editor", "--headless", "--continue", "--project", root)
	if code != 1 {
		t.Fatalf("exit code = %d, want 1 (the first failure's)", code)
	}
	responses := editorCLIResponses(t, out)
	wantIDs(t, responses, float64(1), float64(2), float64(3))
	if !responses[2].OK {
		t.Errorf("--continue stopped reading: %#v", responses[2])
	}
	wantError(t, responses[1], 1)
}

// TestEditorCLIHeadlessDryRunPlansEveryWrite: the command's `--dry-run` reaches
// the session and plans every write, so a script that would write leaves the
// tree alone while still reporting `changed` (docs/EDITOR.md §6).
func TestEditorCLIHeadlessDryRunPlansEveryWrite(t *testing.T) {
	root := interactProject(t)
	properties := filepath.Join(root, "Solar2D", "App", "B", "components", "page1", "layers", "bg_properties.lua")
	script := []string{
		`{"id":1,"cmd":"layer.set","book":"B","page":"page1","layer":"bg","args":{"width":200}}`,
	}

	code, out, _ := runEditorCLI(t, script, "editor", "--headless", "--dry-run", "--project", root)
	if code != 0 {
		t.Fatalf("exit code = %d, want 0", code)
	}
	responses := editorCLIResponses(t, out)
	wantIDs(t, responses, float64(1))
	if dataMap(t, responses[0])["dry_run"] != true {
		t.Errorf("data.dry_run = %v, want true", dataMap(t, responses[0])["dry_run"])
	}
	if responses[0].Changed == nil || *responses[0].Changed {
		t.Errorf("changed = %v, want false", responses[0].Changed)
	}
	if _, err := os.Stat(properties); err == nil {
		t.Error("the command's --dry-run wrote a file")
	}
}

// TestEditorCLIHeadlessOutTeesTheLog: `--out` reaches the session, whose file
// holds the request+response log in order (docs/EDITOR.md §6).
func TestEditorCLIHeadlessOutTeesTheLog(t *testing.T) {
	root := interactProject(t)
	logPath := filepath.Join(t.TempDir(), "session.jsonl")
	script := []string{
		`{"id":1,"cmd":"state"}`,
		`{"id":2,"cmd":"widget"}`,
	}

	code, out, _ := runEditorCLI(t, script,
		"editor", "--headless", "--out", logPath, "--project", root)
	if code != 1 {
		t.Fatalf("exit code = %d, want 1", code)
	}
	if responses := editorCLIResponses(t, out); len(responses) != 2 {
		t.Fatalf("responses = %d, want 2", len(responses))
	}

	content, err := os.ReadFile(logPath)
	if err != nil {
		t.Fatalf("read --out: %v", err)
	}
	lines := strings.Split(strings.TrimSuffix(string(content), "\n"), "\n")
	if len(lines) != 4 {
		t.Fatalf("--out has %d lines, want 4 (request+response twice):\n%s", len(lines), content)
	}
	if lines[0] != script[0] || lines[2] != script[1] {
		t.Errorf("--out did not keep the requests verbatim:\n%s", content)
	}
}

// TestEditorCLIEditorServerReachableShowsThePanel: the bare `kwik editor` form
// probes `GET /health` and reports the server; nothing offline is touched, and
// `--json` holds the document (docs/EDITOR.md §6, §8).
func TestEditorCLIEditorServerReachableShowsThePanel(t *testing.T) {
	stub := newCaptureServer(t)

	code, out, _ := runEditorCLI(t, nil, "editor", "--url", stub.URL, "--json")
	if code != 0 {
		t.Fatalf("exit code = %d, want 0", code)
	}

	request := stub.last(t)
	if request.method != "GET" || request.path != "/health" {
		t.Errorf("the probe was %s %s, want GET /health", request.method, request.path)
	}

	var document struct {
		URL       string         `json:"url"`
		Reachable bool           `json:"reachable"`
		Health    map[string]any `json:"health"`
	}
	if err := json.Unmarshal([]byte(out), &document); err != nil {
		t.Fatalf("output is not JSON: %v (%s)", err, out)
	}
	if !document.Reachable {
		t.Errorf("reachable = false, want true")
	}
	if document.URL != stub.URL {
		t.Errorf("url = %q, want %q", document.URL, stub.URL)
	}
	if document.Health["success"] != true {
		t.Errorf("health = %v, want the endpoint's own body", document.Health)
	}
}

// TestEditorCLIEditorServerUnreachableIsExit4: without a server the bare form is
// exit 4 with the `httpServer = true` hint — and the hint names the default the
// server binds (docs/EDITOR.md §6, §9 C1).
func TestEditorCLIEditorServerUnreachableIsExit4(t *testing.T) {
	code, _, stderr := runEditorCLI(t, nil, "editor", "--url", "http://127.0.0.1:1", "--timeout", "2")
	if code != 4 {
		t.Fatalf("exit code = %d, want 4 (%s)", code, stderr)
	}
	for _, want := range []string{"http://127.0.0.1:1", "httpServer = true", "http://127.0.0.1:9090"} {
		if !strings.Contains(stderr, want) {
			t.Errorf("stderr = %q, want it to name %q", stderr, want)
		}
	}
}

// TestEditorCLIHelpNamesTheDefaultURL: §9 C1 — the default server is the port
// the server binds and `interact`/`screenshot` use, not the first draft's 8080.
// Presentation only, so it needs no server.
func TestEditorCLIHelpNamesTheDefaultURL(t *testing.T) {
	code, out, _ := runEditorCLI(t, nil, "editor", "--help")
	if code != 0 {
		t.Fatalf("exit code = %d, want 0", code)
	}
	if !strings.Contains(out, "usage: kwik editor") {
		t.Errorf("--help did not print the usage:\n%s", out)
	}
	if !strings.Contains(out, "http://127.0.0.1:9090") {
		t.Errorf("--help does not name the default URL:\n%s", out)
	}
	if strings.Contains(out, "8080") {
		t.Errorf("--help names the first draft's port:\n%s", out)
	}
}
