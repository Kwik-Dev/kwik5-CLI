package gotest

import (
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"sync"
	"testing"

	lua "github.com/yuin/gopher-lua"
)

// interactProject builds the minimum a project needs for `kwik interact`:
// a manifest, a book with two pages, and a scene naming a few layers.
func interactProject(t *testing.T) string {
	t.Helper()
	root := t.TempDir()

	mustWriteLua(t, filepath.Join(root, ".kwik", "project.json"),
		`{"manifestVersion":1,"project":"Scratch"}`)
	mustWriteLua(t, filepath.Join(root, "Solar2D", "main.lua"),
		"local env = require(\"env\")\nenv.book = \"B\"\nenv.page = \"page1\"\n")
	mustWriteLua(t, filepath.Join(root, "Solar2D", "App", "B", "index.lua"),
		"local scenes = {\n  'page1',\n  'page2',\n}\nreturn scenes\n")
	mustWriteLua(t, filepath.Join(root, "Solar2D", "App", "B", "page1.lua"),
		"local sceneName = ...\n"+
			"local scene = { components = { layers = {\n"+
			"  { bg = {} },\n"+
			"  { kwkwitch = { class = { \"button\" } } },\n"+
			"} }, commands = { } }\n")
	mustWriteLua(t, filepath.Join(root, "Solar2D", "App", "B", "page2.lua"),
		"local sceneName = ...\n"+
			"local scene = { components = { layers = {\n"+
			"  { mask = {} },\n"+
			"} }, commands = { } }\n")

	return root
}

// captureServer is a stub interaction endpoint. Every request is recorded and
// answered with a canned JSON body, so the CLI's request shape can be asserted
// without a running Simulator.
type captureServer struct {
	*httptest.Server

	mu       sync.Mutex
	requests []capturedRequest
	respond  func(w http.ResponseWriter, r *http.Request)
}

type capturedRequest struct {
	method      string
	path        string
	contentType string
	body        []byte
}

func newCaptureServer(t *testing.T) *captureServer {
	t.Helper()
	cs := &captureServer{}
	cs.Server = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		cs.mu.Lock()
		cs.requests = append(cs.requests, capturedRequest{
			method:      r.Method,
			path:        r.URL.Path,
			contentType: r.Header.Get("Content-Type"),
			body:        body,
		})
		respond := cs.respond
		cs.mu.Unlock()

		w.Header().Set("Content-Type", "application/json")
		if respond != nil {
			respond(w, r)
			return
		}
		_, _ = w.Write([]byte(`{"success":true,"channel":"tap","route":"scene:dispatchEvent:tap","sceneEvents":["actWitch"]}`))
	}))
	t.Cleanup(cs.Close)
	return cs
}

func (cs *captureServer) last(t *testing.T) capturedRequest {
	t.Helper()
	cs.mu.Lock()
	defer cs.mu.Unlock()
	if len(cs.requests) == 0 {
		t.Fatal("no request reached the stub server")
	}
	return cs.requests[len(cs.requests)-1]
}

// runCLI runs cli.main in a fresh Lua state, with output suppressed except for
// the JSON the command passes to `print`, which is returned.
func runCLI(t *testing.T, args ...string) (int, string) {
	t.Helper()
	L := newLuaState(t, args...)

	err := L.DoString(`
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

func decodeBody(t *testing.T, raw []byte) map[string]any {
	t.Helper()
	var got map[string]any
	if err := json.Unmarshal(raw, &got); err != nil {
		t.Fatalf("request body is not JSON: %v (%s)", err, raw)
	}
	return got
}

// TestInteractListListsProjectLayers: `interact list` reads the project's
// scenes, so a caller can see the layer objects it may dispatch to.
func TestInteractListListsProjectLayers(t *testing.T) {
	root := interactProject(t)

	code, out := runCLI(t, "interact", "list", "--project", root, "--json")
	if code != 0 {
		t.Fatalf("exit code = %d, want 0", code)
	}

	var decoded struct {
		Book  string `json:"book"`
		Pages []struct {
			Page   string `json:"page"`
			Layers []struct {
				Name    string `json:"name"`
				Classes any    `json:"classes"`
			} `json:"layers"`
		} `json:"pages"`
	}
	if err := json.Unmarshal([]byte(out), &decoded); err != nil {
		t.Fatalf("output is not JSON: %v (%s)", err, out)
	}
	if decoded.Book != "B" {
		t.Errorf("book = %q, want B", decoded.Book)
	}
	if len(decoded.Pages) != 2 {
		t.Fatalf("pages = %d, want 2", len(decoded.Pages))
	}
	if decoded.Pages[0].Page != "page1" {
		t.Errorf("first page = %q, want page1", decoded.Pages[0].Page)
	}
	if got := len(decoded.Pages[0].Layers); got != 2 {
		t.Fatalf("page1 layers = %d, want 2", got)
	}
	if decoded.Pages[0].Layers[1].Name != "kwkwitch" {
		t.Errorf("layer = %q, want kwkwitch", decoded.Pages[0].Layers[1].Name)
	}
	// An empty Lua list encodes as {} (SPEC gotcha), so the classes field is
	// either an array or an empty object; only the populated case matters here.
	if got := classNames(decoded.Pages[0].Layers[1].Classes); len(got) != 1 || got[0] != "button" {
		t.Errorf("classes = %v, want [button]", got)
	}
}

// classNames normalises the two shapes an empty Lua list can take in the CLI's
// JSON output.
func classNames(v any) []string {
	switch t := v.(type) {
	case []any:
		out := make([]string, 0, len(t))
		for _, item := range t {
			out = append(out, item.(string))
		}
		return out
	case map[string]any:
		return nil
	default:
		return nil
	}
}

// TestInteractSendPostsDispatch: the command posts one event for the named
// layer to /api/interaction/dispatch and reports the stub's response.
func TestInteractSendPostsDispatch(t *testing.T) {
	root := interactProject(t)
	stub := newCaptureServer(t)

	code, _ := runCLI(t, "interact", "send", "kwkwitch",
		"--project", root, "--url", stub.URL)
	if code != 0 {
		t.Fatalf("exit code = %d, want 0", code)
	}

	got := stub.last(t)
	if got.method != http.MethodPost {
		t.Errorf("method = %s, want POST", got.method)
	}
	if got.path != "/api/interaction/dispatch" {
		t.Errorf("path = %s, want /api/interaction/dispatch", got.path)
	}
	if got.contentType != "application/json" {
		t.Errorf("Content-Type = %q, want application/json", got.contentType)
	}

	body := decodeBody(t, got.body)
	for key, want := range map[string]any{
		"layer":   "kwkwitch",
		"channel": "tap",
		"target":  true,
		"book":    "B",
		"page":    "page1",
	} {
		if body[key] != want {
			t.Errorf("body[%q] = %v, want %v", key, body[key], want)
		}
	}
	if body["numTaps"] != float64(1) {
		t.Errorf("body[numTaps] = %v, want 1", body["numTaps"])
	}
}

// TestInteractSendResolvesThePageFromTheLayer: without --page the layer's own
// page is used, which is the point of reading the project's layer list.
func TestInteractSendResolvesThePageFromTheLayer(t *testing.T) {
	root := interactProject(t)
	stub := newCaptureServer(t)

	code, _ := runCLI(t, "interact", "send", "mask", "--project", root, "--url", stub.URL)
	if code != 0 {
		t.Fatalf("exit code = %d, want 0", code)
	}
	body := decodeBody(t, stub.last(t).body)
	if body["page"] != "page2" {
		t.Errorf("page = %v, want page2 (resolved from the layer)", body["page"])
	}
}

// TestInteractSendCarriesChannelFields: the touch channel's load-bearing fields
// (phase, id, coordinates) and the target opt-out all reach the endpoint.
func TestInteractSendCarriesChannelFields(t *testing.T) {
	root := interactProject(t)
	stub := newCaptureServer(t)

	code, _ := runCLI(t, "interact", "send", "bg", "--project", root, "--url", stub.URL,
		"--channel", "touch", "--phase", "began", "--x", "12", "--y", "34",
		"--id", "7", "--no-target")
	if code != 0 {
		t.Fatalf("exit code = %d, want 0", code)
	}

	body := decodeBody(t, stub.last(t).body)
	for key, want := range map[string]any{
		"channel": "touch",
		"phase":   "began",
		"x":       float64(12),
		"y":       float64(34),
		"id":      float64(7),
		"target":  false,
	} {
		if body[key] != want {
			t.Errorf("body[%q] = %v, want %v", key, body[key], want)
		}
	}
	if _, ok := body["numTaps"]; ok {
		t.Errorf("body has numTaps for a non-tap channel: %v", body["numTaps"])
	}
}

// TestInteractUnknownChannelIsRejected: the mapping is fixed, so an unknown
// channel is a usage error and nothing is sent.
func TestInteractUnknownChannelIsRejected(t *testing.T) {
	root := interactProject(t)
	stub := newCaptureServer(t)

	code, _ := runCLI(t, "interact", "send", "kwkwitch",
		"--project", root, "--url", stub.URL, "--channel", "mouse")
	if code != 1 {
		t.Errorf("exit code = %d, want 1", code)
	}
	if got := len(stub.requests); got != 0 {
		t.Errorf("stub received %d requests, want 0", got)
	}
}

// TestInteractDispatchFailureIsAFailure: an endpoint that answers success:false
// must not look like success, even on HTTP 200.
func TestInteractDispatchFailureIsAFailure(t *testing.T) {
	root := interactProject(t)
	stub := newCaptureServer(t)
	stub.respond = func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`{"success":false,"error":"layer not found for channel 'swipe'"}`))
	}

	code, _ := runCLI(t, "interact", "send", "nope",
		"--project", root, "--url", stub.URL, "--channel", "swipe")
	if code != 3 {
		t.Errorf("exit code = %d, want 3", code)
	}
}

// TestInteractSilenceIsNotSuccess: an empty sceneEvents list is the endpoint's
// silent-failure mode, so --expect-events turns it into an exit code.
func TestInteractSilenceIsNotSuccess(t *testing.T) {
	root := interactProject(t)
	stub := newCaptureServer(t)
	stub.respond = func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`{"success":true,"channel":"tap","sceneEvents":[]}`))
	}

	code, _ := runCLI(t, "interact", "send", "kwkwitch",
		"--project", root, "--url", stub.URL, "--expect-events")
	if code != 3 {
		t.Errorf("exit code = %d, want 3", code)
	}
}

// TestInteractNamelessEventIsNotEvidence: the endpoint reports the relayed
// event's `params.name`, so a class bound to an empty action comes back as
// `sceneEvents = [""]`. That is a non-empty list but not evidence, so
// --expect-events still fails and --expect-no-events still passes.
func TestInteractNamelessEventIsNotEvidence(t *testing.T) {
	root := interactProject(t)
	stub := newCaptureServer(t)
	stub.respond = func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`{"success":true,"channel":"tap","sceneEvents":[""]}`))
	}

	code, _ := runCLI(t, "interact", "send", "kwkwitch",
		"--project", root, "--url", stub.URL, "--expect-events")
	if code != 3 {
		t.Errorf("exit code = %d, want 3 (a nameless event is not evidence)", code)
	}

	code, _ = runCLI(t, "interact", "send", "kwkwitch",
		"--project", root, "--url", stub.URL, "--expect-no-events")
	if code != 0 {
		t.Errorf("exit code = %d, want 0 (a nameless event is not a scene event)", code)
	}
}

// TestInteractUnreachableEndpointIsNetworkFailure covers the under-construction
// case: nothing is listening, and the CLI says so instead of pretending.
func TestInteractUnreachableEndpointIsNetworkFailure(t *testing.T) {
	root := interactProject(t)

	code, _ := runCLI(t, "interact", "send", "kwkwitch",
		"--project", root, "--url", "http://127.0.0.1:1")
	if code != 4 {
		t.Errorf("exit code = %d, want 4", code)
	}
}

// TestInteractDryRunSendsNothing keeps the endpoint off the critical path while
// it is under construction.
func TestInteractDryRunSendsNothing(t *testing.T) {
	root := interactProject(t)
	stub := newCaptureServer(t)

	code, out := runCLI(t, "interact", "send", "kwkwitch",
		"--project", root, "--url", stub.URL, "--dry-run", "--json")
	if code != 0 {
		t.Fatalf("exit code = %d, want 0", code)
	}
	if got := len(stub.requests); got != 0 {
		t.Errorf("stub received %d requests, want 0", got)
	}

	var decoded struct {
		URL  string         `json:"url"`
		Body map[string]any `json:"body"`
	}
	if err := json.Unmarshal([]byte(out), &decoded); err != nil {
		t.Fatalf("output is not JSON: %v (%s)", err, out)
	}
	if decoded.Body["layer"] != "kwkwitch" {
		t.Errorf("dry-run body layer = %v, want kwkwitch", decoded.Body["layer"])
	}
}

// TestInteractSequencePostsTheList: drag and swipe need more than one event.
func TestInteractSequencePostsTheList(t *testing.T) {
	root := interactProject(t)
	stub := newCaptureServer(t)

	events := `{"events":[{"layer":"bg","channel":"touch","phase":"began"},{"layer":"bg","channel":"touch","phase":"ended"}],"stepMs":50}`
	code, _ := runCLI(t, "interact", "sequence",
		"--project", root, "--url", stub.URL, "--events", events)
	if code != 0 {
		t.Fatalf("exit code = %d, want 0", code)
	}

	got := stub.last(t)
	if got.path != "/api/interaction/sequence" {
		t.Errorf("path = %s, want /api/interaction/sequence", got.path)
	}
	body := decodeBody(t, got.body)
	if body["stepMs"] != float64(50) {
		t.Errorf("stepMs = %v, want 50", body["stepMs"])
	}
	list, ok := body["events"].([]any)
	if !ok || len(list) != 2 {
		t.Fatalf("events = %v, want a list of 2", body["events"])
	}
}

// TestRequestCommandPostsJSON is the generic verb the endpoint work needs: it
// sends a body and returns the response for inspection.
func TestRequestCommandPostsJSON(t *testing.T) {
	stub := newCaptureServer(t)
	stub.respond = func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`{"echo":true}`))
	}

	code, out := runCLI(t, "request", "POST", stub.URL+"/anything",
		"--json-body", `{"a":1}`, "--json")
	if code != 0 {
		t.Fatalf("exit code = %d, want 0", code)
	}

	got := stub.last(t)
	if got.method != http.MethodPost || got.contentType != "application/json" {
		t.Errorf("request = %s %s (Content-Type %q)", got.method, got.path, got.contentType)
	}
	if string(got.body) == "" {
		t.Error("request body is empty")
	}

	var decoded struct {
		Status int    `json:"status"`
		OK     bool   `json:"ok"`
		Body   string `json:"body"`
	}
	if err := json.Unmarshal([]byte(out), &decoded); err != nil {
		t.Fatalf("output is not JSON: %v (%s)", err, out)
	}
	if decoded.Status != 200 || !decoded.OK {
		t.Errorf("status/ok = %d/%v, want 200/true", decoded.Status, decoded.OK)
	}
	if decoded.Body != `{"echo":true}` {
		t.Errorf("body = %q, want the endpoint's response", decoded.Body)
	}
}
