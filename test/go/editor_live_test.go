package gotest

import (
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"time"

	lua "github.com/yuin/gopher-lua"
)

// editorCallScript drives one controller call in a fresh Lua state. METHOD picks
// the sugar (`ed:select`, `ed:await`, …); "" is `ed:dispatch`, so both the
// catalog rows and the §4.6 methods are exercised. A success answers with the
// encoded result; a diagnosed failure with its code/message/hint.
const editorCallScript = `
local Editor = require("lib.editor_controller")
local log = require("lib.log")
log.set_quiet(true)
local ed = Editor.attach{ project = KWIK_TEST_ROOT, live = KWIK_TEST_LIVE }
local cmd = kwik.json_decode(KWIK_TEST_CMD)
local method = KWIK_TEST_METHOD
local fn
if method == "" then
  fn = function() return ed:dispatch(cmd) end
elseif method == "select" then
  fn = function() return ed:select(cmd.target, cmd.flags) end
elseif method == "rightClick" then
  fn = function() return ed:rightClick(cmd.target, cmd.flags) end
elseif method == "interact" then
  fn = function() return ed:interact(cmd.args) end
elseif method == "screenshot" then
  fn = function() return ed:screenshot(cmd.flags) end
elseif method == "await" then
  fn = function() return ed:await(ed:select(cmd.target, cmd.flags)) end
else
  error("unknown test method " .. method)
end
local ok, res = pcall(fn)
OUT = nil
if ok then
  OUT = kwik.json_encode(res)
  return 0
end
if type(res) ~= "table" or not res.kwikError then
  error(res, 0)
end
OUT = kwik.json_encode({ code = res.code, message = res.message, hint = res.hint })
return res.code
`

// editorCall is one controller answer: the exit-style code, plus either the
// result document or the failure's message/hint.
type editorCall struct {
	code    int
	result  map[string]any
	message string
	hint    string
}

// runEditorCall drives one controller call against root with a live config
// pointing at liveURL ("" means `ctx.live` is nil — the no-server case).
func runEditorCall(t *testing.T, root, liveURL string, timeout float64, method, cmdJSON string) editorCall {
	t.Helper()
	L := newLuaState(t)

	live := lua.LNil
	if liveURL != "" {
		tbl := L.NewTable()
		tbl.RawSetString("url", lua.LString(liveURL))
		if timeout > 0 {
			tbl.RawSetString("timeout", lua.LNumber(timeout))
		}
		live = tbl
	}
	L.SetGlobal("KWIK_TEST_LIVE", live)
	L.SetGlobal("KWIK_TEST_ROOT", lua.LString(root))
	L.SetGlobal("KWIK_TEST_METHOD", lua.LString(method))
	L.SetGlobal("KWIK_TEST_CMD", lua.LString(cmdJSON))

	if err := L.DoString(editorCallScript); err != nil {
		t.Fatalf("lua error: %v", err)
	}

	out := editorCall{code: int(lua.LVAsNumber(L.Get(-1)))}

	raw := ""
	if v := L.GetGlobal("OUT"); v != lua.LNil {
		raw = lua.LVAsString(v)
	}
	if raw == "" {
		if out.code != 0 {
			t.Fatalf("exit code = %d but no failure payload", out.code)
		}
		return out
	}

	var decoded map[string]any
	if err := json.Unmarshal([]byte(raw), &decoded); err != nil {
		t.Fatalf("output is not JSON: %v (%s)", err, raw)
	}
	if out.code == 0 {
		out.result = decoded
		return out
	}
	out.message = liveText(decoded["message"])
	out.hint = liveText(decoded["hint"])
	return out
}

func liveText(v any) string {
	if s, ok := v.(string); ok {
		return s
	}
	return ""
}

// liveData reads result.data, the endpoint body passed through unchanged.
func liveData(t *testing.T, got editorCall) map[string]any {
	t.Helper()
	data, ok := got.result["data"].(map[string]any)
	if !ok {
		t.Fatalf("result.data = %#v, want the endpoint body", got.result["data"])
	}
	return data
}

// TestEditorLiveSelectPostsTheEditorEvent: `ed:select` posts one editor event to
// the interaction endpoint with the interaction verb's own body shape, and the
// endpoint body comes back as `data` (docs/EDITOR.md §4.5, §8).
func TestEditorLiveSelectPostsTheEditorEvent(t *testing.T) {
	root := interactProject(t)
	stub := newCaptureServer(t)
	stub.respond = func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`{"success":true,"channel":"select","route":"editor:row.touch",` +
			`"layer":"kwkwitch","stateAfter":{"isSelected":true},"sceneEvents":[],"warnings":[]}`))
	}

	got := runEditorCall(t, root, stub.URL, 5, "select",
		`{"target":{"layer":"kwkwitch","page":"page1"},"flags":{}}`)
	if got.code != 0 {
		t.Fatalf("exit code = %d, want 0 (%s)", got.code, got.message)
	}

	req := stub.last(t)
	if req.method != http.MethodPost {
		t.Errorf("method = %s, want POST", req.method)
	}
	if req.path != "/api/interaction/dispatch" {
		t.Errorf("path = %s, want /api/interaction/dispatch", req.path)
	}
	if req.contentType != "application/json" {
		t.Errorf("Content-Type = %q, want application/json", req.contentType)
	}

	body := decodeBody(t, req.body)
	for key, want := range map[string]any{
		"layer":   "kwkwitch",
		"channel": "select",
		"table":   "layerTable",
		"book":    "B",
		"page":    "page1",
		"target":  true,
	} {
		if body[key] != want {
			t.Errorf("body[%q] = %v, want %v", key, body[key], want)
		}
	}

	if got.result["cmd"] != "select" {
		t.Errorf("cmd = %v, want select", got.result["cmd"])
	}
	if got.result["changed"] != false {
		t.Errorf("changed = %v, want false", got.result["changed"])
	}
	data := liveData(t, got)
	if data["route"] != "editor:row.touch" {
		t.Errorf("data.route = %v, want editor:row.touch", data["route"])
	}
	if data["success"] != true {
		t.Errorf("data.success = %v, want true", data["success"])
	}
	target, ok := got.result["target"].(map[string]any)
	if !ok {
		t.Fatalf("result.target = %#v, want the normalized address", got.result["target"])
	}
	if target["layer"] != "kwkwitch" || target["book"] != "B" {
		t.Errorf("target = %v, want layer kwkwitch in book B", target)
	}
}

// TestEditorLiveSelectModifiers: `alt`/`control` are the select's modifier
// channels, `--no-target` opts out of the injected event target (SPEC §2.2), and
// the `table` option names another editor table.
func TestEditorLiveSelectModifiers(t *testing.T) {
	root := interactProject(t)
	stub := newCaptureServer(t)

	cases := []struct {
		name    string
		cmd     string
		channel string
		table   string
		target  any
	}{
		{
			name:    "alt",
			cmd:     `{"target":{"layer":"bg"},"flags":{"alt":true}}`,
			channel: "alt",
			table:   "layerTable",
			target:  true,
		},
		{
			name:    "control",
			cmd:     `{"target":{"layer":"bg"},"flags":{"control":true}}`,
			channel: "control",
			table:   "layerTable",
			target:  true,
		},
		{
			name:    "no target",
			cmd:     `{"target":{"layer":"bg"},"flags":{"noTarget":true}}`,
			channel: "select",
			table:   "layerTable",
			target:  false,
		},
		{
			name:    "another table",
			cmd:     `{"target":{"layer":"bg"},"flags":{"table":"assetTable"}}`,
			channel: "select",
			table:   "assetTable",
			target:  true,
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			got := runEditorCall(t, root, stub.URL, 5, "select", tc.cmd)
			if got.code != 0 {
				t.Fatalf("exit code = %d, want 0 (%s)", got.code, got.message)
			}
			body := decodeBody(t, stub.last(t).body)
			if body["channel"] != tc.channel {
				t.Errorf("channel = %v, want %s", body["channel"], tc.channel)
			}
			if body["table"] != tc.table {
				t.Errorf("table = %v, want %s", body["table"], tc.table)
			}
			if body["target"] != tc.target {
				t.Errorf("target = %v, want %v", body["target"], tc.target)
			}
		})
	}
}

// TestEditorLiveRightClickPostsTheRightClickChannel: the right-click row is the
// same dispatch with `channel="rightClick"` (docs/EDITOR.md §4.7), and the table
// option is how a book or page row is right-clicked (SPEC §9.5).
func TestEditorLiveRightClickPostsTheRightClickChannel(t *testing.T) {
	root := interactProject(t)
	stub := newCaptureServer(t)

	got := runEditorCall(t, root, stub.URL, 5, "rightClick", `{"target":{"layer":"kwkwitch"},"flags":{}}`)
	if got.code != 0 {
		t.Fatalf("exit code = %d, want 0 (%s)", got.code, got.message)
	}
	body := decodeBody(t, stub.last(t).body)
	if body["channel"] != "rightClick" {
		t.Errorf("channel = %v, want rightClick", body["channel"])
	}
	if body["layer"] != "kwkwitch" || body["table"] != "layerTable" {
		t.Errorf("body = %v, want layer kwkwitch on layerTable", body)
	}

	got = runEditorCall(t, root, stub.URL, 5, "",
		`{"noun":"right-click","target":{"layer":"B"},"flags":{"table":"bookTable"}}`)
	if got.code != 0 {
		t.Fatalf("exit code = %d, want 0 (%s)", got.code, got.message)
	}
	body = decodeBody(t, stub.last(t).body)
	if body["channel"] != "rightClick" || body["table"] != "bookTable" {
		t.Errorf("body = %v, want rightClick on bookTable", body)
	}
}

// TestEditorLiveSelectBookAndPage: the two selection rows switch the store, so
// they name the row and fix the table (`bookTable`/`pageTable`, SPEC §9.0/§9.6).
func TestEditorLiveSelectBookAndPage(t *testing.T) {
	root := interactProject(t)
	stub := newCaptureServer(t)

	got := runEditorCall(t, root, stub.URL, 5, "",
		`{"noun":"select-book","target":{"book":"B"}}`)
	if got.code != 0 {
		t.Fatalf("select-book exit code = %d, want 0 (%s)", got.code, got.message)
	}
	body := decodeBody(t, stub.last(t).body)
	for key, want := range map[string]any{
		"channel": "select", "table": "bookTable", "layer": "B", "book": "B",
	} {
		if body[key] != want {
			t.Errorf("select-book body[%q] = %v, want %v", key, body[key], want)
		}
	}

	got = runEditorCall(t, root, stub.URL, 5, "",
		`{"noun":"select-page","target":{"page":"page2"}}`)
	if got.code != 0 {
		t.Fatalf("select-page exit code = %d, want 0 (%s)", got.code, got.message)
	}
	body = decodeBody(t, stub.last(t).body)
	for key, want := range map[string]any{
		"channel": "select", "table": "pageTable", "layer": "page2", "page": "page2",
	} {
		if body[key] != want {
			t.Errorf("select-page body[%q] = %v, want %v", key, body[key], want)
		}
	}
}

// TestEditorLiveInteractIsARawPassthrough: `ed:interact` sends the payload it is
// given, unchanged — no `target`/`numTaps` defaults are injected — and only the
// channel and table are validated.
func TestEditorLiveInteractIsARawPassthrough(t *testing.T) {
	root := interactProject(t)
	stub := newCaptureServer(t)

	got := runEditorCall(t, root, stub.URL, 5, "interact",
		`{"args":{"layer":"bg","channel":"tap","numTaps":2,"custom":"kept"}}`)
	if got.code != 0 {
		t.Fatalf("exit code = %d, want 0 (%s)", got.code, got.message)
	}

	body := decodeBody(t, stub.last(t).body)
	if body["custom"] != "kept" {
		t.Errorf("body = %v, want the payload's own custom field", body)
	}
	if body["numTaps"] != float64(2) {
		t.Errorf("numTaps = %v, want 2 (the payload's, not the default)", body["numTaps"])
	}
	if _, ok := body["target"]; ok {
		t.Errorf("body has an injected target: %v", body["target"])
	}
	if _, ok := body["table"]; ok {
		t.Errorf("body has a table the payload did not name: %v", body["table"])
	}

	target, ok := got.result["target"].(map[string]any)
	if !ok || target["layer"] != "bg" {
		t.Errorf("target = %#v, want the payload's own address", got.result["target"])
	}
}

// TestEditorLiveAwaitReturnsTheResult: the HTTP client is synchronous, so the
// handle *is* the result and `await` must accept it (docs/EDITOR.md §4.5).
func TestEditorLiveAwaitReturnsTheResult(t *testing.T) {
	root := interactProject(t)
	stub := newCaptureServer(t)
	stub.respond = func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`{"success":true,"channel":"select","route":"editor:row.touch"}`))
	}

	got := runEditorCall(t, root, stub.URL, 5, "await", `{"target":{"layer":"bg"},"flags":{}}`)
	if got.code != 0 {
		t.Fatalf("exit code = %d, want 0 (%s)", got.code, got.message)
	}
	if liveData(t, got)["route"] != "editor:row.touch" {
		t.Errorf("data = %v, want the select result", got.result["data"])
	}
}

// TestEditorLiveUnknownChannelOrTableIsAUsageError: the channel and table sets
// are fixed (SPEC §1.1, §9.0), so an unknown one is exit 1 and nothing is sent.
func TestEditorLiveUnknownChannelOrTableIsAUsageError(t *testing.T) {
	root := interactProject(t)
	stub := newCaptureServer(t)

	cases := []struct {
		name   string
		method string
		cmd    string
	}{
		{"scene channel on select", "select", `{"target":{"layer":"bg"},"flags":{"channel":"tap"}}`},
		{"unknown table", "select", `{"target":{"layer":"bg"},"flags":{"table":"nope"}}`},
		{"alt and control", "select", `{"target":{"layer":"bg"},"flags":{"alt":true,"control":true}}`},
		{"unknown channel on interact", "interact", `{"args":{"layer":"bg","channel":"mouse"}}`},
		{"unknown table on interact", "interact", `{"args":{"layer":"bg","channel":"tap","table":"nope"}}`},
		{"select without a layer", "select", `{"target":{"page":"page1"},"flags":{}}`},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			got := runEditorCall(t, root, stub.URL, 5, tc.method, tc.cmd)
			if got.code != 1 {
				t.Errorf("exit code = %d, want 1 (%s)", got.code, got.message)
			}
		})
	}

	if n := len(stub.requests); n != 0 {
		t.Errorf("stub received %d requests, want 0", n)
	}
}

// TestEditorLiveWithoutAConfiguredServerIsExit4: a live row with `ctx.live` nil
// tells the user how to reach the server instead of building a nil URL.
func TestEditorLiveWithoutAConfiguredServerIsExit4(t *testing.T) {
	root := interactProject(t)

	got := runEditorCall(t, root, "", 0, "select", `{"target":{"layer":"bg"},"flags":{}}`)
	if got.code != 4 {
		t.Fatalf("exit code = %d, want 4 (%s)", got.code, got.message)
	}
	if got.message == "" || got.hint == "" {
		t.Fatalf("failure = %q / %q, want a message and a hint", got.message, got.hint)
	}
	if !strings.Contains(got.hint, "--url") || !strings.Contains(got.hint, "httpServer = true") {
		t.Errorf("hint = %q, want --url and httpServer = true", got.hint)
	}
}

// TestEditorLiveUnreachableIsExit4: nothing is listening, and the failure names
// the URL and the httpServer hint (docs/EDITOR.md §3.7).
func TestEditorLiveUnreachableIsExit4(t *testing.T) {
	root := interactProject(t)

	got := runEditorCall(t, root, "http://127.0.0.1:1", 2, "select", `{"target":{"layer":"bg"},"flags":{}}`)
	if got.code != 4 {
		t.Fatalf("exit code = %d, want 4 (%s)", got.code, got.message)
	}
	if !strings.Contains(got.message, "http://127.0.0.1:1") {
		t.Errorf("message = %q, want the URL", got.message)
	}
	if !strings.Contains(got.hint, "httpServer = true") {
		t.Errorf("hint = %q, want the httpServer hint", got.hint)
	}
}

// TestEditorLiveNonJSONIsExit4: a response that is not a JSON object is a live
// transport failure, not a successful empty one.
func TestEditorLiveNonJSONIsExit4(t *testing.T) {
	root := interactProject(t)
	stub := newCaptureServer(t)
	stub.respond = func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`<html>not json</html>`))
	}

	got := runEditorCall(t, root, stub.URL, 5, "select", `{"target":{"layer":"bg"},"flags":{}}`)
	if got.code != 4 {
		t.Fatalf("exit code = %d, want 4 (%s)", got.code, got.message)
	}
}

// TestEditorLiveNon2xxIsExit4: the server answered with a status, not a body the
// endpoint contract allows.
func TestEditorLiveNon2xxIsExit4(t *testing.T) {
	root := interactProject(t)
	stub := newCaptureServer(t)
	stub.respond = func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusInternalServerError)
		_, _ = w.Write([]byte(`{"success":false,"error":"boom"}`))
	}

	got := runEditorCall(t, root, stub.URL, 5, "select", `{"target":{"layer":"bg"},"flags":{}}`)
	if got.code != 4 {
		t.Fatalf("exit code = %d, want 4 (%s)", got.code, got.message)
	}
}

// TestEditorLiveDispatchFailureIsExit3: the server's `{success=false,error=…}`
// is the only error shape it emits, and its string is what the user sees.
func TestEditorLiveDispatchFailureIsExit3(t *testing.T) {
	root := interactProject(t)
	stub := newCaptureServer(t)
	stub.respond = func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`{"success":false,"error":"layer not found for table 'layerTable': nope"}`))
	}

	got := runEditorCall(t, root, stub.URL, 5, "select", `{"target":{"layer":"nope"},"flags":{}}`)
	if got.code != 3 {
		t.Fatalf("exit code = %d, want 3 (%s)", got.code, got.message)
	}
	if !strings.Contains(got.message, "layer not found for table 'layerTable': nope") {
		t.Errorf("message = %q, want the server's error string", got.message)
	}
}

// TestEditorLiveLiteralNullIsExit3: the router writes the literal `null` for a
// handler that returned nothing — a cold editor — so it means "initialize the
// page first", not a malformed response (docs/EDITOR.md §8 surface 1).
func TestEditorLiveLiteralNullIsExit3(t *testing.T) {
	root := interactProject(t)
	stub := newCaptureServer(t)
	stub.respond = func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte("null"))
	}

	got := runEditorCall(t, root, stub.URL, 5, "select", `{"target":{"layer":"bg"},"flags":{}}`)
	if got.code != 3 {
		t.Fatalf("exit code = %d, want 3 (%s)", got.code, got.message)
	}
	if !strings.Contains(got.hint, "initialize the page first") {
		t.Errorf("hint = %q, want initialize the page first", got.hint)
	}
	if !strings.Contains(got.hint, "GET /<book>/<page>") {
		t.Errorf("hint = %q, want the GET route", got.hint)
	}
}

// TestEditorLiveDeferredResponseHonoursTheTimeout: the endpoint answers from a
// timer, so the socket is held; within the timeout the answer arrives, past it
// the request is exit 4.
func TestEditorLiveDeferredResponseHonoursTheTimeout(t *testing.T) {
	root := interactProject(t)
	stub := newCaptureServer(t)
	stub.respond = func(w http.ResponseWriter, r *http.Request) {
		time.Sleep(200 * time.Millisecond)
		_, _ = w.Write([]byte(`{"success":true,"channel":"select","route":"editor:row.touch"}`))
	}

	got := runEditorCall(t, root, stub.URL, 5, "select", `{"target":{"layer":"bg"},"flags":{}}`)
	if got.code != 0 {
		t.Fatalf("deferred but within the timeout: exit code = %d, want 0 (%s)", got.code, got.message)
	}

	got = runEditorCall(t, root, stub.URL, 0.05, "select", `{"target":{"layer":"bg"},"flags":{}}`)
	if got.code != 4 {
		t.Fatalf("past the timeout: exit code = %d, want 4 (%s)", got.code, got.message)
	}
}

// TestEditorLiveScreenshotWritesTheFixedPath: `ed:screenshot` fetches the PNG
// and writes `kwik screenshot`'s fixed path; the result reports the path, never
// the bytes.
func TestEditorLiveScreenshotWritesTheFixedPath(t *testing.T) {
	root := interactProject(t)
	stub := newCaptureServer(t)
	stub.respond = func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "image/png")
		_, _ = w.Write(pngBytes)
	}

	got := runEditorCall(t, root, stub.URL, 5, "screenshot", `{}`)
	if got.code != 0 {
		t.Fatalf("exit code = %d, want 0 (%s)", got.code, got.message)
	}

	req := stub.last(t)
	if req.method != http.MethodGet || req.path != "/api/screenshot" {
		t.Errorf("request = %s %s, want GET /api/screenshot", req.method, req.path)
	}

	data := liveData(t, got)
	want := filepath.Join(root, ".kwik", "logs", "screenshot.png")
	if data["path"] != want {
		t.Errorf("path = %v, want %s", data["path"], want)
	}
	if _, ok := data["base64"]; ok {
		t.Errorf("result carries base64: %v", data["base64"])
	}
	if data["bytes"] != float64(len(pngBytes)) {
		t.Errorf("bytes = %v, want %d", data["bytes"], len(pngBytes))
	}

	written, err := os.ReadFile(want)
	if err != nil {
		t.Fatalf("read %s: %v", want, err)
	}
	if string(written) != string(pngBytes) {
		t.Errorf("file = %q, want the server's bytes", written)
	}
}

// TestEditorLiveResponseIsPassedThroughUnchanged: `data` is the endpoint body as
// it arrived — every key, nested, unknown and empty ones included — so the
// protocol never invents a third dialect (docs/EDITOR.md §7, §8). The body's own
// `warnings` are lifted into the result, and the normalized `target` is a field
// of the *response*, not something the controller adds to the body.
func TestEditorLiveResponseIsPassedThroughUnchanged(t *testing.T) {
	root := interactProject(t)
	stub := newCaptureServer(t)
	body := `{"success":true,"channel":"select","route":"editor:row.touch",` +
		`"editorState":{"isSelected":true,"currentLayer":"kwkwitch","depth":{"level":2}},` +
		`"appEvents":[{"name":"a"}],"sceneEvents":["actWitch"],` +
		`"warnings":["kwkwitch is not in the page's layers"],"unknownField":42}`
	stub.respond = func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(body))
	}

	got := runEditorCall(t, root, stub.URL, 5, "select",
		`{"target":{"layer":"kwkwitch","page":"page1"},"flags":{}}`)
	if got.code != 0 {
		t.Fatalf("exit code = %d, want 0 (%s)", got.code, got.message)
	}

	var want map[string]any
	if err := json.Unmarshal([]byte(body), &want); err != nil {
		t.Fatalf("the stub's body is not JSON: %v", err)
	}
	data := liveData(t, got)
	if !reflect.DeepEqual(data, want) {
		t.Errorf("data = %#v, want the body unchanged %#v", data, want)
	}
	if _, injected := data["target"]; injected {
		t.Errorf("data gained a target the endpoint did not send: %#v", data["target"])
	}

	warnings, ok := got.result["warnings"].([]any)
	if !ok || len(warnings) != 1 {
		t.Fatalf("result.warnings = %#v, want the body's one warning", got.result["warnings"])
	}
	if warnings[0] != "kwkwitch is not in the page's layers" {
		t.Errorf("warning = %v, want the endpoint's own string", warnings[0])
	}

	target, ok := got.result["target"].(map[string]any)
	if !ok {
		t.Fatalf("result.target = %#v, want the normalized address", got.result["target"])
	}
	if target["layer"] != "kwkwitch" || target["book"] != "B" {
		t.Errorf("target = %v, want layer kwkwitch in book B", target)
	}
}

// ---------------------------------------------------------------------------
// D13: one row of any editor table (docs/EDITOR.md §4.10)
// ---------------------------------------------------------------------------
//
// The address grows `action` and `command`, and `--asset` stops being dead
// weight: every address field that names a row travels in the body beside
// `layer`, which is the key the endpoint's `matchRow` compares
// (interactionManager.lua:114-127). The two action tables are not in the
// plugin's whitelist yet, so they are refused here (exit 4, kwik5-plugin#45)
// rather than sent as a request the endpoint answers with `unknown table`.

// TestEditorLiveSelectAssetAddressesTheAssetRow: `--asset` names an `assetTable`
// row, and the body carries it both as the row key (`layer`) and as the address
// field it was spelled with.
func TestEditorLiveSelectAssetAddressesTheAssetRow(t *testing.T) {
	root := interactProject(t)
	stub := newCaptureServer(t)

	got := runEditorCall(t, root, stub.URL, 5, "select",
		`{"target":{"asset":"intro.mp4","page":"page1"},"flags":{}}`)
	if got.code != 0 {
		t.Fatalf("exit code = %d, want 0 (%s)", got.code, got.message)
	}

	body := decodeBody(t, stub.last(t).body)
	for key, want := range map[string]any{
		"layer":   "intro.mp4",
		"asset":   "intro.mp4",
		"table":   "assetTable",
		"channel": "select",
	} {
		if body[key] != want {
			t.Errorf("body[%q] = %v, want %v", key, body[key], want)
		}
	}

	target, ok := got.result["target"].(map[string]any)
	if !ok || target["asset"] != "intro.mp4" {
		t.Errorf("target = %#v, want the asset address", got.result["target"])
	}
}

// TestEditorLiveSelectClassAloneResolvesTheLayerRow: the endpoint only drills a
// class down *from* a layer (`findRow` then `findClassRow`), so a class with no
// layer is resolved into one here and posted as `{layer, class}` (docs/EDITOR.md
// §4.10 rule 2). An ambiguous class is refused with its candidates, and nothing
// is sent.
func TestEditorLiveSelectClassAloneResolvesTheLayerRow(t *testing.T) {
	root := interactProject(t)
	stub := newCaptureServer(t)

	got := runEditorCall(t, root, stub.URL, 5, "select",
		`{"target":{"class":"button","page":"page1"},"flags":{}}`)
	if got.code != 0 {
		t.Fatalf("exit code = %d, want 0 (%s)", got.code, got.message)
	}
	body := decodeBody(t, stub.last(t).body)
	for key, want := range map[string]any{
		"layer": "kwkwitch", "class": "button", "table": "layerTable",
	} {
		if body[key] != want {
			t.Errorf("body[%q] = %v, want %v", key, body[key], want)
		}
	}
	if target := got.result["target"]; target == nil {
		t.Errorf("result.target = %#v, want the resolved address", target)
	} else if layer := target.(map[string]any)["layer"]; layer != "kwkwitch" {
		t.Errorf("target.layer = %v, want the resolved row kwkwitch", layer)
	}

	// a class no layer carries is a miss, and the endpoint is not asked
	got = runEditorCall(t, root, stub.URL, 5, "select",
		`{"target":{"class":"ghost","page":"page1"},"flags":{}}`)
	if got.code != 3 {
		t.Fatalf("missing class: exit code = %d, want 3 (%s)", got.code, got.message)
	}
	if !strings.Contains(got.message, "no layer carries the class ghost") {
		t.Errorf("message = %q, want the class miss", got.message)
	}

	// two rows carry `button`: refuse and name them
	mustWriteLua(t, filepath.Join(root, "Solar2D", "App", "B", "page1.lua"),
		"local sceneName = ...\n"+
			"local scene = { components = { layers = {\n"+
			"  { kwkwitch = { class = { \"button\" } } },\n"+
			"  { menu = { class = { \"button\" } } },\n"+
			"} }, commands = { } }\n")
	got = runEditorCall(t, root, stub.URL, 5, "select",
		`{"target":{"class":"button","page":"page1"},"flags":{}}`)
	if got.code != 3 {
		t.Fatalf("ambiguous class: exit code = %d, want 3 (%s)", got.code, got.message)
	}
	if !strings.Contains(got.message, "kwkwitch") || !strings.Contains(got.message, "menu") {
		t.Errorf("message = %q, want both candidate rows", got.message)
	}
	if n := len(stub.requests); n != 1 {
		t.Errorf("stub received %d requests, want 1 (only the resolved one)", n)
	}
}

// TestEditorLiveSelectActionAddressesAreRefusedUntilThePluginServesThem:
// `--action`/`--command` resolve to `actionTable`/`actionCommandTable`, which the
// endpoint's own table list does not hold. The refusal is exit 4 with the
// tracking issue, and no request is sent (docs/EDITOR.md §4.10).
func TestEditorLiveSelectActionAddressesAreRefusedUntilThePluginServesThem(t *testing.T) {
	root := interactProject(t)
	stub := newCaptureServer(t)

	cases := []struct {
		name   string
		method string
		cmd    string
		table  string
	}{
		{"action", "select", `{"target":{"action":"page","page":"page1"},"flags":{}}`, "actionTable"},
		{"command", "select", `{"target":{"command":"autoPlay","page":"page1"},"flags":{}}`, "actionCommandTable"},
		{"right-click action", "", `{"noun":"right-click","target":{"action":"page"},"flags":{}}`, "actionTable"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			got := runEditorCall(t, root, stub.URL, 5, tc.method, tc.cmd)
			if got.code != 4 {
				t.Fatalf("exit code = %d, want 4 (%s)", got.code, got.message)
			}
			if !strings.Contains(got.message, "cannot select in "+tc.table) {
				t.Errorf("message = %q, want the table %s", got.message, tc.table)
			}
			if !strings.Contains(got.hint, "kwik5-plugin#45") {
				t.Errorf("hint = %q, want the tracking issue", got.hint)
			}
		})
	}

	if n := len(stub.requests); n != 0 {
		t.Errorf("stub received %d requests, want 0", n)
	}
}

// TestEditorLiveSelectCommandSurfacesAreRefusedUntilThePluginServesThem: D14
// (docs/EDITOR.md §4.11) makes the action panel's `commandView` and `commandbox`
// addressable by `--table` plus a *command* class, in either mode (`--new` is the
// create flow); the endpoint's table list holds neither, so every form is refused
// before a request is sent — exit 4 with kwik5-plugin#47, and the stub sees
// nothing. `--index` addresses an entry inside a `commandbox` class, so with
// `commandView` it is a usage error, and `--class` without `--table` stays
// §4.10's layerTable filter.
func TestEditorLiveSelectCommandSurfacesAreRefusedUntilThePluginServesThem(t *testing.T) {
	root := interactProject(t)
	stub := newCaptureServer(t)

	refused := []struct{ name, cmd string }{
		{"commandView", `{"target":{"class":"page.autoPlay","page":"page1"},"flags":{"table":"commandView"}}`},
		{"commandbox", `{"target":{"class":"page.autoPlay","page":"page1"},"flags":{"table":"commandbox","index":1}}`},
		{"commandView new", `{"target":{"class":"page.autoPlay","page":"page1"},"flags":{"table":"commandView","new":true}}`},
		{"commandbox new", `{"target":{"class":"page.autoPlay","page":"page1"},"flags":{"table":"commandbox","index":2,"new":true}}`},
	}
	for _, tc := range refused {
		t.Run(tc.name, func(t *testing.T) {
			got := runEditorCall(t, root, stub.URL, 5, "select", tc.cmd)
			if got.code != 4 {
				t.Fatalf("exit code = %d, want 4 (%s)", got.code, got.message)
			}
			if !strings.Contains(got.message, "cannot select in command") {
				t.Errorf("message = %q, want the table refusal", got.message)
			}
			if !strings.Contains(got.hint, "kwik5-plugin#47") {
				t.Errorf("hint = %q, want the tracking issue", got.hint)
			}
		})
	}
	if n := len(stub.requests); n != 0 {
		t.Errorf("stub received %d requests, want 0", n)
	}

	// commandView's rows are the classes, so a position inside one is a usage error
	got := runEditorCall(t, root, stub.URL, 5, "select",
		`{"target":{"class":"page.autoPlay","page":"page1"},"flags":{"table":"commandView","index":1}}`)
	if got.code != 1 {
		t.Fatalf("commandView --index: exit code = %d, want 1 (%s)", got.code, got.message)
	}
	if !strings.Contains(got.message, "--index picks an entry inside a commandbox class") {
		t.Errorf("message = %q, want the commandbox-only rule", got.message)
	}
	if n := len(stub.requests); n != 0 {
		t.Errorf("stub received %d requests, want 0 after a usage error", n)
	}

	// --class without --table is still §4.10's layer filter: the fixture's
	// `kwkwitch` row carries class `button`, so this one resolves and is sent
	got = runEditorCall(t, root, stub.URL, 5, "select",
		`{"target":{"class":"button","page":"page1"},"flags":{}}`)
	if got.code != 0 {
		t.Fatalf("class alone: exit code = %d, want 0 (%s)", got.code, got.message)
	}
	if n := len(stub.requests); n != 1 {
		t.Errorf("stub received %d requests, want 1 (the layer filter only)", n)
	}
	if body := decodeBody(t, stub.last(t).body); body["table"] != "layerTable" {
		t.Errorf("body[table] = %v, want layerTable", body["table"])
	}
}

// TestEditorLiveSelectTwoAddressesNeedsTheTable: two address fields name two
// different rows, so one of them has to go — or `--table` has to say which row
// was meant (docs/EDITOR.md §4.10).
func TestEditorLiveSelectTwoAddressesNeedsTheTable(t *testing.T) {
	root := interactProject(t)
	stub := newCaptureServer(t)

	got := runEditorCall(t, root, stub.URL, 5, "select",
		`{"target":{"layer":"bg","asset":"intro.mp4"},"flags":{}}`)
	if got.code != 1 {
		t.Fatalf("exit code = %d, want 1 (%s)", got.code, got.message)
	}
	if n := len(stub.requests); n != 0 {
		t.Errorf("stub received %d requests, want 0", n)
	}

	got = runEditorCall(t, root, stub.URL, 5, "select",
		`{"target":{"layer":"bg","asset":"intro.mp4"},"flags":{"table":"assetTable"}}`)
	if got.code != 0 {
		t.Fatalf("exit code = %d, want 0 (%s)", got.code, got.message)
	}
	body := decodeBody(t, stub.last(t).body)
	if body["table"] != "assetTable" || body["layer"] != "intro.mp4" {
		t.Errorf("body = %v, want the asset row on assetTable", body)
	}
}
