package gotest

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"

	lua "github.com/yuin/gopher-lua"
)

// The headless protocol (docs/EDITOR.md §7, docs/EDITOR-TESTING.md §3.4) is
// driven the way a client drives it: a JSONL script on stdin, one response line
// per command on stdout. `editor_session.run` reads through `io.read` and writes
// through `print`, so the harness replaces both with a script and a collector —
// the real code path, no stub in the middle.
const editorSessionScript = `
local session = require("lib.editor_session")
local log = require("lib.log")
log.set_quiet(true)

local feed = KWIK_TEST_LINES
local cursor = 0
io.read = function()
  cursor = cursor + 1
  return feed[cursor]
end

local output = {}
print = function(text) output[#output + 1] = text end

local code = session.run{
  root = KWIK_TEST_ROOT,
  live = KWIK_TEST_LIVE,
  timeout = KWIK_TEST_TIMEOUT,
  book = KWIK_TEST_BOOK,
  page = KWIK_TEST_PAGE,
  dry_run = KWIK_TEST_DRY_RUN,
  continue_on_error = KWIK_TEST_CONTINUE,
  out = KWIK_TEST_OUT,
}
OUT = table.concat(output, "\n")
return code
`

// editorResponse is one answered line. `id` is `any` because the protocol echoes
// a number or a string, and answers null for a line it could not parse.
type editorResponse struct {
	ID       any            `json:"id"`
	OK       bool           `json:"ok"`
	Cmd      string         `json:"cmd"`
	Changed  *bool          `json:"changed"`
	Target   map[string]any `json:"target"`
	Data     any            `json:"data"`
	Warnings any            `json:"warnings"`
	Error    *editorError   `json:"error"`
}

type editorError struct {
	Code    int    `json:"code"`
	Message string `json:"message"`
	Hint    string `json:"hint"`
}

type editorSessionOptions struct {
	liveURL string // "" leaves the live config nil; otherwise { url, timeout }
	cont    bool
	out     string
	book    string
	page    string
	dryRun  bool
}

// runEditorSession feeds script (a JSONL text, one command per line) to
// lua/lib/editor_session.lua through the real entry point and returns the exit
// code plus every decoded response line, in order.
func runEditorSession(t *testing.T, root, script string, opts editorSessionOptions) (int, []editorResponse) {
	t.Helper()
	L := newLuaState(t)

	lines := L.NewTable()
	index := 0
	for _, line := range strings.Split(script, "\n") {
		if index == strings.Count(script, "\n") && line == "" {
			break // no trailing empty command for a trailing newline
		}
		index++
		lines.RawSetInt(index, lua.LString(line))
	}

	live := lua.LNil
	if opts.liveURL != "" {
		tbl := L.NewTable()
		tbl.RawSetString("url", lua.LString(opts.liveURL))
		tbl.RawSetString("timeout", lua.LNumber(2))
		live = tbl
	}

	L.SetGlobal("KWIK_TEST_LINES", lines)
	L.SetGlobal("KWIK_TEST_ROOT", lua.LString(root))
	L.SetGlobal("KWIK_TEST_LIVE", live)
	L.SetGlobal("KWIK_TEST_TIMEOUT", lua.LNumber(2))
	L.SetGlobal("KWIK_TEST_BOOK", optionalString(L, opts.book))
	L.SetGlobal("KWIK_TEST_PAGE", optionalString(L, opts.page))
	L.SetGlobal("KWIK_TEST_DRY_RUN", lua.LBool(opts.dryRun))
	L.SetGlobal("KWIK_TEST_CONTINUE", lua.LBool(opts.cont))
	L.SetGlobal("KWIK_TEST_OUT", optionalString(L, opts.out))

	if err := L.DoString(editorSessionScript); err != nil {
		t.Fatalf("lua error: %v", err)
	}
	code := int(lua.LVAsNumber(L.Get(-1)))

	raw := ""
	if v := L.GetGlobal("OUT"); v != lua.LNil {
		raw = lua.LVAsString(v)
	}

	var responses []editorResponse
	for _, line := range strings.Split(raw, "\n") {
		if strings.TrimSpace(line) == "" {
			continue
		}
		var response editorResponse
		if err := json.Unmarshal([]byte(line), &response); err != nil {
			t.Fatalf("response line is not JSON: %v (%s)", err, line)
		}
		responses = append(responses, response)
	}
	return code, responses
}

func optionalString(L *lua.LState, value string) lua.LValue {
	if value == "" {
		return lua.LNil
	}
	return lua.LString(value)
}

// dataMap asserts the response's `data` is a report object (some rows —
// `book.list` — return a bare list, which is compared in its own shape).
func dataMap(t *testing.T, response editorResponse) map[string]any {
	t.Helper()
	data, ok := response.Data.(map[string]any)
	if !ok {
		t.Fatalf("data = %#v, want a report object", response.Data)
	}
	return data
}

// wantIDs asserts the mandatory id echo: every response repeats its request id,
// in order.
func wantIDs(t *testing.T, responses []editorResponse, ids ...any) {
	t.Helper()
	if len(responses) != len(ids) {
		t.Fatalf("responses = %d, want %d", len(responses), len(ids))
	}
	for i, want := range ids {
		if responses[i].ID != want {
			t.Errorf("response %d id = %#v, want %#v", i+1, responses[i].ID, want)
		}
	}
}

func wantError(t *testing.T, response editorResponse, code int) editorError {
	t.Helper()
	if response.OK {
		t.Fatalf("response is ok, want a failure with code %d", code)
	}
	if response.Error == nil {
		t.Fatalf("failure has no error object: %#v", response)
	}
	if response.Error.Code != code {
		t.Fatalf("error code = %d, want %d (%s)", response.Error.Code, code, response.Error.Message)
	}
	if response.Error.Message == "" {
		t.Error("error message is empty")
	}
	return *response.Error
}

// TestEditorSessionAnswersAHappyStreamEchoingTheId is the protocol's baseline:
// a script of offline commands answers one line each, in order, every one ok,
// with its own `id` echoed and its own `cmd` named.
func TestEditorSessionAnswersAHappyStreamEchoingTheId(t *testing.T) {
	root := interactProject(t)
	script := strings.Join([]string{
		`{"id":1,"cmd":"state"}`,
		`{"id":"two","cmd":"book.list"}`,
		`{"id":3,"cmd":"page.list","book":"B"}`,
		`{"id":4,"cmd":"layer.get","book":"B","page":"page1","layer":"bg"}`,
		`{"id":5,"cmd":"command.list","book":"B"}`,
	}, "\n")

	code, responses := runEditorSession(t, root, script, editorSessionOptions{})
	if code != 0 {
		t.Fatalf("exit code = %d, want 0", code)
	}
	wantIDs(t, responses, float64(1), "two", float64(3), float64(4), float64(5))

	wantCmds := []string{"state", "book.list", "page.list", "layer.get", "command.list"}
	for i, response := range responses {
		if !response.OK {
			t.Fatalf("response %d is not ok: %#v", i+1, response)
		}
		if response.Cmd != wantCmds[i] {
			t.Errorf("response %d cmd = %q, want %q", i+1, response.Cmd, wantCmds[i])
		}
		if response.Changed == nil || *response.Changed {
			t.Errorf("response %d changed = %v, want false", i+1, response.Changed)
		}
		if response.Error != nil {
			t.Errorf("response %d carries an error: %#v", i+1, response.Error)
		}
		if response.Data == nil {
			t.Errorf("response %d has no data", i+1)
		}
	}

	// state reports the fixture's book and its selection; the selection is
	// env.page because no page was addressed.
	state := dataMap(t, responses[0])
	if state["book"] != "B" || state["page"] != "page1" {
		t.Errorf("state data = %v, want book B page page1", state)
	}
	// book.list is a bare list of books (the `kwik book list --json` document)
	if _, ok := responses[1].Data.([]any); !ok {
		t.Errorf("book.list data = %#v, want a list", responses[1].Data)
	}
	if dataMap(t, responses[2])["book"] != "B" {
		t.Errorf("page.list book = %v, want B", dataMap(t, responses[2])["book"])
	}
}

// TestEditorSessionMapsTheRequestOntoTheCommandTable: the address keys at the
// top level become `target`, `args` are the verb's arguments, and every other
// key is the option set — `dryRun` plans, so the first write changes nothing and
// the second one does (docs/EDITOR.md §4.1, §7).
func TestEditorSessionMapsTheRequestOntoTheCommandTable(t *testing.T) {
	root := interactProject(t)
	properties := filepath.Join(root, "Solar2D", "App", "B", "components", "page1", "layers", "bg_properties.lua")

	// a dry-run plans the same write and touches nothing
	code, responses := runEditorSession(t, root,
		`{"id":1,"cmd":"layer.set","book":"B","page":"page1","layer":"bg","args":{"width":200},"dryRun":true}`,
		editorSessionOptions{})
	if code != 0 {
		t.Fatalf("exit code = %d, want 0", code)
	}
	wantIDs(t, responses, float64(1))
	dry := responses[0]
	if !dry.OK {
		t.Fatalf("the dry-run write failed: %#v", dry)
	}
	if dry.Changed == nil || *dry.Changed {
		t.Errorf("dry-run changed = %v, want false", dry.Changed)
	}
	if dataMap(t, dry)["dry_run"] != true {
		t.Errorf("dry-run data.dry_run = %v, want true", dataMap(t, dry)["dry_run"])
	}
	if _, err := os.Stat(properties); err == nil {
		t.Error("a --dry-run write created the properties file")
	}
	for key, want := range map[string]any{"book": "B", "page": "page1", "layer": "bg"} {
		if dry.Target[key] != want {
			t.Errorf("target[%q] = %v, want %v", key, dry.Target[key], want)
		}
	}

	// the same command without dryRun writes, and says so
	code, responses = runEditorSession(t, root,
		`{"id":2,"cmd":"layer.set","book":"B","page":"page1","layer":"bg","args":{"width":200}}`,
		editorSessionOptions{})
	if code != 0 {
		t.Fatalf("exit code = %d, want 0", code)
	}
	written := responses[0]
	if !written.OK {
		t.Fatalf("the write failed: %#v", written)
	}
	if written.Changed == nil || !*written.Changed {
		t.Errorf("a real write changed = %v, want true", written.Changed)
	}
	content, err := os.ReadFile(properties)
	if err != nil {
		t.Fatalf("the write left no properties file: %v", err)
	}
	if !strings.Contains(string(content), "width = 200") {
		t.Errorf("properties file = %s, want width = 200", content)
	}
}

// TestEditorSessionDryRunPlansEveryWrite: the session's `--dry-run` (the same
// default the CLI takes) turns every write into a plan, so a script that would
// write leaves the tree alone while still reporting `changed`.
func TestEditorSessionDryRunPlansEveryWrite(t *testing.T) {
	root := interactProject(t)
	properties := filepath.Join(root, "Solar2D", "App", "B", "components", "page1", "layers", "bg_properties.lua")

	code, responses := runEditorSession(t, root,
		`{"id":1,"cmd":"layer.set","book":"B","page":"page1","layer":"bg","args":{"width":200}}`,
		editorSessionOptions{dryRun: true})
	if code != 0 {
		t.Fatalf("exit code = %d, want 0", code)
	}
	if dataMap(t, responses[0])["dry_run"] != true {
		t.Errorf("data.dry_run = %v, want true", dataMap(t, responses[0])["dry_run"])
	}
	if responses[0].Changed == nil || *responses[0].Changed {
		t.Errorf("changed = %v, want false", responses[0].Changed)
	}
	if _, err := os.Stat(properties); err == nil {
		t.Error("the session's --dry-run wrote a file")
	}
}

// TestEditorSessionUnknownCommandIsExit1: `cmd` is a closed set (`cmd` and
// `noun.verb` name a catalog row), so an unknown one is a usage error — with the
// request's id echoed, so a client can still correlate it.
func TestEditorSessionUnknownCommandIsExit1(t *testing.T) {
	root := interactProject(t)
	code, responses := runEditorSession(t, root, `{"id":7,"cmd":"widget"}`, editorSessionOptions{})
	if code != 1 {
		t.Fatalf("exit code = %d, want 1", code)
	}
	wantIDs(t, responses, float64(7))
	err := wantError(t, responses[0], 1)
	if responses[0].Cmd != "widget" {
		t.Errorf("cmd = %q, want widget (the request's spelling)", responses[0].Cmd)
	}
	if !strings.Contains(err.Message, "unknown editor noun") {
		t.Errorf("message = %q, want the controller's own", err.Message)
	}

	// an unknown verb is the same code, and the request stays correlated
	code, responses = runEditorSession(t, root, `{"id":8,"cmd":"layer.explode","layer":"bg"}`,
		editorSessionOptions{})
	if code != 1 {
		t.Fatalf("exit code = %d, want 1", code)
	}
	err = wantError(t, responses[0], 1)
	if !strings.Contains(err.Message, "unknown editor command layer.explode") {
		t.Errorf("message = %q, want the verb named", err.Message)
	}
}

// TestEditorSessionUnparsableLineIsIdNullAndExit1: a line that is not a JSON
// object answers `{"id":null,…}` with code 1 and the stream stays in sync — the
// following command is still read and answered (docs/EDITOR.md §7).
func TestEditorSessionUnparsableLineIsIdNullAndExit1(t *testing.T) {
	root := interactProject(t)
	script := strings.Join([]string{
		`{"id":1,"cmd":"state"}`,
		`not json`,
		`42`,
		`{"id":4,"cmd":"state"}`,
	}, "\n")

	code, responses := runEditorSession(t, root, script, editorSessionOptions{cont: true})
	if code != 1 {
		t.Fatalf("exit code = %d, want 1 (the first failure)", code)
	}
	wantIDs(t, responses, float64(1), nil, nil, float64(4))

	for _, index := range []int{1, 2} {
		err := wantError(t, responses[index], 1)
		if err.Message != "unparsable command" {
			t.Errorf("response %d message = %q, want unparsable command", index+1, err.Message)
		}
		if err.Hint != "one JSON object per line" {
			t.Errorf("response %d hint = %q, want one JSON object per line", index+1, err.Hint)
		}
		if responses[index].Cmd != "" {
			t.Errorf("response %d cmd = %q, want it absent", index+1, responses[index].Cmd)
		}
	}
	if !responses[3].OK {
		t.Errorf("the stream did not stay in sync: %#v", responses[3])
	}
}

// TestEditorSessionDefaultStopsOnErrorAndContinueKeepsReading: the default is a
// streaming gate — the first failure ends the session with that code; --continue
// answers every line and still exits with the first error's code.
func TestEditorSessionDefaultStopsOnErrorAndContinueKeepsReading(t *testing.T) {
	root := interactProject(t)
	script := strings.Join([]string{
		`{"id":1,"cmd":"state"}`,
		`{"id":2,"cmd":"widget"}`,
		`{"id":3,"cmd":"state"}`,
	}, "\n")

	code, responses := runEditorSession(t, root, script, editorSessionOptions{})
	if code != 1 {
		t.Fatalf("stop-on-error exit code = %d, want 1", code)
	}
	if len(responses) != 2 {
		t.Fatalf("stop-on-error answered %d lines, want 2", len(responses))
	}

	code, responses = runEditorSession(t, root, script, editorSessionOptions{cont: true})
	if code != 1 {
		t.Fatalf("--continue exit code = %d, want 1 (the first error's)", code)
	}
	wantIDs(t, responses, float64(1), float64(2), float64(3))
	if !responses[2].OK {
		t.Errorf("--continue stopped reading: %#v", responses[2])
	}
}

// TestEditorSessionQuitAnswersAndExitsZeroMidStream: `quit` ends the session as
// soon as it is read, answers, and exits 0 even though lines follow it.
func TestEditorSessionQuitAnswersAndExitsZeroMidStream(t *testing.T) {
	root := interactProject(t)
	script := strings.Join([]string{
		`{"id":1,"cmd":"state"}`,
		`{"id":2,"cmd":"quit"}`,
		`{"id":3,"cmd":"state"}`,
	}, "\n")

	code, responses := runEditorSession(t, root, script, editorSessionOptions{})
	if code != 0 {
		t.Fatalf("exit code = %d, want 0", code)
	}
	wantIDs(t, responses, float64(1), float64(2))
	if responses[1].Cmd != "quit" || !responses[1].OK {
		t.Errorf("quit answered %#v", responses[1])
	}
}

// TestEditorSessionOutTeesRequestsAndResponses: --out holds the log in order —
// the line as received, then the line answered (docs/EDITOR.md §6).
func TestEditorSessionOutTeesRequestsAndResponses(t *testing.T) {
	root := interactProject(t)
	out := filepath.Join(t.TempDir(), "session.jsonl")
	script := strings.Join([]string{
		`{"id":1,"cmd":"state"}`,
		`{"id":2,"cmd":"widget"}`,
	}, "\n")

	code, responses := runEditorSession(t, root, script, editorSessionOptions{out: out})
	if code != 1 {
		t.Fatalf("exit code = %d, want 1", code)
	}
	if len(responses) != 2 {
		t.Fatalf("responses = %d, want 2", len(responses))
	}

	content, err := os.ReadFile(out)
	if err != nil {
		t.Fatalf("read --out: %v", err)
	}
	lines := strings.Split(strings.TrimSuffix(string(content), "\n"), "\n")
	if len(lines) != 4 {
		t.Fatalf("--out has %d lines, want 4 (request+response twice):\n%s", len(lines), content)
	}
	if lines[0] != `{"id":1,"cmd":"state"}` || lines[2] != `{"id":2,"cmd":"widget"}` {
		t.Errorf("--out did not keep the requests verbatim:\n%s", content)
	}
	for i, want := range []float64{1, 2} {
		var answered editorResponse
		if err := json.Unmarshal([]byte(lines[i*2+1]), &answered); err != nil {
			t.Fatalf("--out line %d is not JSON: %v", i*2+2, err)
		}
		if answered.ID != want {
			t.Errorf("--out response %d id = %#v, want %v", i+1, answered.ID, want)
		}
	}
}

// TestEditorSessionExitCodes walks the SPEC.md §13 codes the protocol can
// answer: 0 all-ok, 1 usage, 3 a miss, 4 an unreachable server, 9 not a project.
func TestEditorSessionExitCodes(t *testing.T) {
	root := interactProject(t)

	cases := []struct {
		name    string
		root    string
		script  string
		liveURL string
		code    int
	}{
		{"all ok", root, `{"id":1,"cmd":"state"}`, "", 0},
		{"usage", root, `{"id":1,"cmd":"widget"}`, "", 1},
		{"miss", root, `{"id":1,"cmd":"layer.get","book":"B","page":"nosuch","layer":"bg"}`, "", 3},
		{"unreachable server", root, `{"id":1,"cmd":"select","layer":"bg"}`, "http://127.0.0.1:1", 4},
		{"not a project", t.TempDir(), `{"id":1,"cmd":"state"}`, "", 9},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			code, responses := runEditorSession(t, tc.root, tc.script,
				editorSessionOptions{liveURL: tc.liveURL})
			if code != tc.code {
				t.Fatalf("exit code = %d, want %d (%#v)", code, tc.code, responses)
			}
			if len(responses) != 1 {
				t.Fatalf("responses = %d, want 1", len(responses))
			}
			if tc.code == 0 {
				if !responses[0].OK {
					t.Fatalf("the ok case failed: %#v", responses[0])
				}
				return
			}
			err := wantError(t, responses[0], tc.code)
			if err.Hint == "" && tc.code != 3 {
				t.Errorf("failure %d has no hint", tc.code)
			}
		})
	}
}

// TestEditorSessionBookAndPageBecomeTheSessionDefaults: `--book`/`--page` select
// the session's default target, and a command that names its own keeps it
// (docs/EDITOR.md §6).
func TestEditorSessionBookAndPageBecomeTheSessionDefaults(t *testing.T) {
	root := interactProject(t)
	script := strings.Join([]string{
		`{"id":1,"cmd":"state"}`,
		`{"id":2,"cmd":"state","book":"B"}`,
	}, "\n")

	code, responses := runEditorSession(t, root, script, editorSessionOptions{book: "B", page: "page1"})
	if code != 0 {
		t.Fatalf("exit code = %d, want 0", code)
	}
	for i, response := range responses {
		if response.Target["book"] != "B" || response.Target["page"] != "page1" {
			t.Errorf("response %d target = %v, want book B page page1", i+1, response.Target)
		}
	}
}

// TestEditorSessionUnknownOptionIsExit1: an option no controller row reads is a
// usage error, so a typo cannot ride through to a write.
func TestEditorSessionUnknownOptionIsExit1(t *testing.T) {
	root := interactProject(t)
	code, responses := runEditorSession(t, root, `{"id":1,"cmd":"layer.get","layer":"bg","widht":200}`,
		editorSessionOptions{})
	if code != 1 {
		t.Fatalf("exit code = %d, want 1", code)
	}
	err := wantError(t, responses[0], 1)
	if !strings.Contains(err.Message, "widht") {
		t.Errorf("message = %q, want the offending option named", err.Message)
	}
}

// TestEditorSessionBlankLinesAreNotCommands: a formatted script (or a trailing
// newline) answers nothing for its blank lines, so it cannot fail a stream.
func TestEditorSessionBlankLinesAreNotCommands(t *testing.T) {
	root := interactProject(t)
	code, responses := runEditorSession(t, root, "{\"id\":1,\"cmd\":\"state\"}\n\n\n", editorSessionOptions{})
	if code != 0 {
		t.Fatalf("exit code = %d, want 0", code)
	}
	wantIDs(t, responses, float64(1))
}
