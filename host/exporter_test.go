package host

import (
	"bytes"
	"encoding/json"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"testing"
	"time"

	lua "github.com/yuin/gopher-lua"
)

// exporter_test.go — the mailbox and the HTTP API (SPEC.md §28).
//
// The panel cannot be run here, so every test plays its side with plain Go file
// I/O: write a result, keep the heartbeat warm. That is exactly the contract the
// real panel implements (PROTOCOL.md §2.5), so a passing test means the CLI
// speaks the documented protocol, not that it speaks to a particular stub.

// playPlugin answers commands the way the panel does: parse the oldest outbox
// entry, write inbox/<id>.result.json, delete the command — in that order, so a
// result is durable before its command disappears.
func playPlugin(t *testing.T, root string, answer func(verb string, args map[string]any) map[string]any, stop <-chan struct{}) {
	t.Helper()
	p := newExporterPaths(root)

	go func() {
		for {
			select {
			case <-stop:
				return
			default:
			}

			_ = os.MkdirAll(p.inbox, 0o755)
			// Keep the heartbeat fresh, like a polling panel.
			_ = writeJSONAtomic(p.heartbeat, map[string]any{
				"protocol":  exporterProtocol,
				"plugin":    "0.1.0-test",
				"photoshop": "25.9.0",
				"at":        time.Now().UTC().Format(time.RFC3339),
			})

			names, err := exporterFiles(p.outbox, ".json")
			if err != nil || len(names) == 0 {
				time.Sleep(5 * time.Millisecond)
				continue
			}

			path := filepath.Join(p.outbox, names[0])
			var cmd map[string]any
			if err := readJSONFile(path, &cmd); err != nil {
				time.Sleep(5 * time.Millisecond)
				continue
			}
			id, _ := cmd["id"].(string)
			verb, _ := cmd["verb"].(string)
			args, _ := cmd["args"].(map[string]any)

			result := answer(verb, args)
			result["protocol"] = exporterProtocol
			result["id"] = id
			result["verb"] = verb
			_ = writeJSONAtomic(p.resultPath(id), result)
			_ = os.Remove(path)
		}
	}()
}

func testState(t *testing.T) *lua.LState {
	t.Helper()
	L := newTestState(t)
	return L
}

// TestExporterRunRoundTrip covers the whole blocking path: a command lands in the
// outbox, the "panel" answers, and the caller gets the result table with the
// envelope fields PROTOCOL.md fixes.
func TestExporterRunRoundTrip(t *testing.T) {
	root := t.TempDir()
	stop := make(chan struct{})
	defer close(stop)
	playPlugin(t, root, func(verb string, args map[string]any) map[string]any {
		if verb != "ping" {
			t.Errorf("plugin saw verb %q, want ping", verb)
		}
		return map[string]any{
			"ok":     true,
			"status": "done",
			"log":    []any{"pong"},
			"data":   map[string]any{"pong": true},
			"error":  nil,
		}
	}, stop)

	L := testState(t)
	if err := L.DoString(fmt.Sprintf(`
		result = kwik.exporter.run(%s, "ping", {}, 5)
	`, luaQuote(root))); err != nil {
		t.Fatalf("run: %v", err)
	}

	tbl, isTable := L.GetGlobal("result").(*lua.LTable)
	if !isTable {
		t.Fatalf("result = %v, want a table", L.GetGlobal("result"))
	}
	for _, want := range []string{"protocol", "id", "verb", "status", "data"} {
		if tbl.RawGetString(want) == lua.LNil {
			t.Errorf("result has no %q field", want)
		}
	}
	if got := tbl.RawGetString("status").String(); got != "done" {
		t.Errorf("status = %q, want done", got)
	}
	if got := tbl.RawGetString("verb").String(); got != "ping" {
		t.Errorf("verb = %q, want ping", got)
	}
	if got := tbl.RawGetString("id").String(); got == "" {
		t.Error("id is empty: the panel could not match a result to a command")
	}

	// Both files are consumed, so a re-run does not replay an answered command.
	p := newExporterPaths(root)
	if names, _ := exporterFiles(p.outbox, ".json"); len(names) != 0 {
		t.Errorf("outbox has %d entries after a completed command, want 0", len(names))
	}
	if names, _ := exporterFiles(p.inbox, ".result.json"); len(names) != 0 {
		t.Errorf("inbox has %d entries after a completed command, want 0", len(names))
	}
}

// TestExporterRunTimesOutAndCancels: a timeout is a result, not an error, and it
// must remove the abandoned command — otherwise the panel would run an export
// the user has already been told failed.
func TestExporterRunTimesOutAndCancels(t *testing.T) {
	root := t.TempDir()

	L := testState(t)
	if err := L.DoString(fmt.Sprintf(`
		result = kwik.exporter.run(%s, "export.images", {}, 1)
	`, luaQuote(root))); err != nil {
		t.Fatalf("run: %v", err)
	}

	tbl, isTable := L.GetGlobal("result").(*lua.LTable)
	if !isTable {
		t.Fatalf("result = %v, want a table", L.GetGlobal("result"))
	}
	if got := tbl.RawGetString("status").String(); got != "timeout" {
		t.Errorf("status = %q, want timeout", got)
	}
	if tbl.RawGetString("ok") != lua.LFalse {
		t.Errorf("ok = %v, want false", tbl.RawGetString("ok"))
	}
	errTbl, isTable := tbl.RawGetString("error").(*lua.LTable)
	if !isTable || errTbl.RawGetString("code").String() != "timeout" {
		t.Errorf("error = %v, want {code: timeout}", tbl.RawGetString("error"))
	}

	p := newExporterPaths(root)
	if names, _ := exporterFiles(p.outbox, ".json"); len(names) != 0 {
		t.Errorf("outbox still has %d abandoned command(s), want 0", len(names))
	}
}

// TestExporterHeartbeatFreshness: "connected" is only ever "the heartbeat is
// under 30 s old", and a malformed stamp must not read as fresh.
func TestExporterHeartbeatFreshness(t *testing.T) {
	cases := []struct {
		name  string
		at    string
		fresh bool
	}{
		{"fresh", time.Now().UTC().Format(time.RFC3339), true},
		{"stale", time.Now().Add(-2 * time.Minute).UTC().Format(time.RFC3339), false},
		{"unparsable", "not a timestamp", false},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			root := t.TempDir()
			p := newExporterPaths(root)
			if err := writeJSONAtomic(p.heartbeat, map[string]any{
				"protocol": exporterProtocol,
				"at":       tc.at,
			}); err != nil {
				t.Fatalf("write heartbeat: %v", err)
			}

			L := testState(t)
			if err := L.DoString(fmt.Sprintf(`
				hb = kwik.exporter.heartbeat(%s)
			`, luaQuote(root))); err != nil {
				t.Fatalf("heartbeat: %v", err)
			}
			tbl, isTable := L.GetGlobal("hb").(*lua.LTable)
			if !isTable {
				t.Fatalf("heartbeat = %v, want a table", L.GetGlobal("hb"))
			}
			want := lua.LFalse
			if tc.fresh {
				want = lua.LTrue
			}
			if got := tbl.RawGetString("fresh"); got != want {
				t.Errorf("fresh = %v, want %v", got, want)
			}
		})
	}
}

// TestExporterHeartbeatMissing: no file is an error the caller must be able to
// distinguish from "present but stale" — the two produce different hints.
func TestExporterHeartbeatMissing(t *testing.T) {
	L := testState(t)
	err := L.DoString(fmt.Sprintf(`
		hb, herr = kwik.exporter.heartbeat(%s)
	`, luaQuote(t.TempDir())))
	if err != nil {
		t.Fatalf("heartbeat: %v", err)
	}
	if L.GetGlobal("hb") != lua.LNil {
		t.Errorf("hb = %v, want nil", L.GetGlobal("hb"))
	}
	if L.GetGlobal("herr") == lua.LNil {
		t.Error("herr is nil: a missing heartbeat must be reported, not returned as an empty table")
	}
}

// TestExporterSweepRemovesOnlyStale: the sweep is what stops a dead export from
// sitting in the queue forever, so it must not touch live work.
func TestExporterSweepRemovesOnlyStale(t *testing.T) {
	root := t.TempDir()
	p := newExporterPaths(root)
	if err := p.ensure(); err != nil {
		t.Fatalf("ensure: %v", err)
	}

	stale := time.Now().Add(-time.Hour).UTC().Format(time.RFC3339)
	future := time.Now().Add(time.Hour).UTC().Format(time.RFC3339)
	for id, deadline := range map[string]string{"cmd-stale": stale, "cmd-live": future} {
		if err := writeJSONAtomic(p.commandPath(id), map[string]any{
			"protocol": exporterProtocol, "id": id, "verb": "ping", "deadline": deadline,
		}); err != nil {
			t.Fatalf("write command: %v", err)
		}
	}

	L := testState(t)
	if err := L.DoString(fmt.Sprintf(`
		swept = kwik.exporter.sweep(%s)
	`, luaQuote(root))); err != nil {
		t.Fatalf("sweep: %v", err)
	}
	tbl, _ := L.GetGlobal("swept").(*lua.LTable)
	if tbl == nil {
		t.Fatalf("swept = %v, want a table", L.GetGlobal("swept"))
	}
	if got := tbl.RawGetString("commands").String(); got != "1" {
		t.Errorf("swept commands = %s, want 1", got)
	}

	names, _ := exporterFiles(p.outbox, ".json")
	if len(names) != 1 || names[0] != "cmd-live.json" {
		t.Errorf("outbox = %v, want only the live command", names)
	}
}

// serveStart boots the HTTP API through the Lua binding and returns the handle
// plus the port the listener actually got.
func serveStart(t *testing.T, root string) (*lua.LState, int, int) {
	t.Helper()
	L := testState(t)
	err := L.DoString(fmt.Sprintf(`
		handle = kwik.exporter.serve_start{
			port = 0,
			root = %s,
			project = %s,
			verbs = {
				{ verb = "ping", required = {}, advisory = {}, data = {"pong"}, panel_action = "—" },
				{ verb = "project.open", required = {"root"}, data = {"root"}, panel_action = "Select Folder" },
			},
		}
		ev = kwik.exporter.serve_wait(handle, 2000)
	`, luaQuote(root), luaQuote(root)))
	if err != nil {
		t.Fatalf("serve_start: %v", err)
	}
	handle := int(lua.LVAsNumber(L.GetGlobal("handle")))
	if handle == 0 {
		t.Fatalf("handle = %v, want a number", L.GetGlobal("handle"))
	}
	ev, _ := L.GetGlobal("ev").(*lua.LTable)
	if ev == nil {
		t.Fatalf("listen event = %v, want a table", L.GetGlobal("ev"))
	}
	port := int(lua.LVAsNumber(ev.RawGetString("port")))
	if port == 0 {
		t.Fatal("listen event carried no port")
	}
	t.Cleanup(func() {
		// L is already closed by newTestState's own cleanup; only the server needs
		// stopping here.
		_ = L.DoString(`kwik.exporter.serve_stop(handle)`)
	})
	return L, handle, port
}

func getJSON(t *testing.T, url string) (int, map[string]any) {
	t.Helper()
	resp, err := http.Get(url)
	if err != nil {
		t.Fatalf("GET %s: %v", url, err)
	}
	defer resp.Body.Close()
	var body map[string]any
	if err := json.NewDecoder(resp.Body).Decode(&body); err != nil {
		t.Fatalf("decode %s: %v", url, err)
	}
	return resp.StatusCode, body
}

func postJSON(t *testing.T, url string, body any) (int, map[string]any) {
	t.Helper()
	data, err := json.Marshal(body)
	if err != nil {
		t.Fatalf("marshal: %v", err)
	}
	resp, err := http.Post(url, "application/json", bytes.NewReader(data))
	if err != nil {
		t.Fatalf("POST %s: %v", url, err)
	}
	defer resp.Body.Close()
	var out map[string]any
	_ = json.NewDecoder(resp.Body).Decode(&out)
	return resp.StatusCode, out
}

// TestExporterServeHealthAndVerbs: the API answers without a plugin, which is
// what makes it usable for "why is nothing happening?".
func TestExporterServeHealthAndVerbs(t *testing.T) {
	root := t.TempDir()
	_, _, port := serveStart(t, root)
	base := fmt.Sprintf("http://127.0.0.1:%d/exporter", port)

	status, body := getJSON(t, base+"/health")
	if status != http.StatusOK {
		t.Errorf("health status = %d, want 200", status)
	}
	if body["protocol"] != float64(exporterProtocol) {
		t.Errorf("health protocol = %v, want %d", body["protocol"], exporterProtocol)
	}

	status, body = getJSON(t, base+"/verbs")
	if status != http.StatusOK {
		t.Errorf("verbs status = %d, want 200", status)
	}
	list, _ := body["verbs"].([]any)
	if len(list) != 2 {
		t.Errorf("verbs = %v, want the two the test supplied", body["verbs"])
	}

	status, body = getJSON(t, base+"/status")
	if status != http.StatusOK {
		t.Errorf("status = %d, want 200", status)
	}
	plugin, _ := body["plugin"].(map[string]any)
	if plugin == nil || plugin["connected"] != false {
		t.Errorf("plugin = %v, want connected:false with no heartbeat", body["plugin"])
	}
}

// TestExporterServeEnqueue: the blocking API path, including the required-arg
// check and the protocol guard.
func TestExporterServeEnqueue(t *testing.T) {
	root := t.TempDir()
	stop := make(chan struct{})
	defer close(stop)
	playPlugin(t, root, func(verb string, args map[string]any) map[string]any {
		return map[string]any{"ok": true, "status": "done", "log": []any{}, "data": map[string]any{"pong": true}}
	}, stop)

	_, _, port := serveStart(t, root)
	base := fmt.Sprintf("http://127.0.0.1:%d/exporter", port)

	status, body := postJSON(t, base+"/enqueue", map[string]any{
		"protocol": exporterProtocol, "verb": "ping", "args": map[string]any{}, "wait": 5,
	})
	if status != http.StatusOK {
		t.Fatalf("enqueue status = %d, want 200 (body %v)", status, body)
	}
	if body["status"] != "done" {
		t.Errorf("status = %v, want done", body["status"])
	}

	// A missing required arg is refused before anything is written.
	status, body = postJSON(t, base+"/enqueue", map[string]any{
		"protocol": exporterProtocol, "verb": "project.open", "args": map[string]any{}, "wait": 5,
	})
	if status != http.StatusBadRequest {
		t.Errorf("missing-arg status = %d, want 400", status)
	}
	if errObj, _ := body["error"].(map[string]any); errObj["code"] != "bad_request" {
		t.Errorf("error = %v, want bad_request", body["error"])
	}

	// A protocol from the future is refused rather than mis-executed.
	status, body = postJSON(t, base+"/enqueue", map[string]any{
		"protocol": exporterProtocol + 1, "verb": "ping", "args": map[string]any{}, "wait": 5,
	})
	if status != http.StatusBadRequest {
		t.Errorf("protocol-mismatch status = %d, want 400", status)
	}
	if errObj, _ := body["error"].(map[string]any); errObj["code"] != "protocol_mismatch" {
		t.Errorf("error = %v, want protocol_mismatch", body["error"])
	}

	// An unknown verb names the catalog.
	status, body = postJSON(t, base+"/enqueue", map[string]any{
		"protocol": exporterProtocol, "verb": "export.everything", "args": map[string]any{}, "wait": 5,
	})
	if status != http.StatusBadRequest {
		t.Errorf("unknown-verb status = %d, want 400", status)
	}
	if errObj, _ := body["error"].(map[string]any); errObj["code"] != "unknown_verb" {
		t.Errorf("error = %v, want unknown_verb", body["error"])
	}
}

// TestExporterServeNoPluginFailsFast: with no heartbeat, a blocking enqueue must
// not hold the caller for the full wait.
func TestExporterServeNoPluginFailsFast(t *testing.T) {
	root := t.TempDir()
	_, _, port := serveStart(t, root)
	base := fmt.Sprintf("http://127.0.0.1:%d/exporter", port)

	started := time.Now()
	status, body := postJSON(t, base+"/enqueue", map[string]any{
		"protocol": exporterProtocol, "verb": "ping", "args": map[string]any{}, "wait": 30,
	})
	elapsed := time.Since(started)

	if status != http.StatusConflict {
		t.Fatalf("status = %d, want 409 (body %v)", status, body)
	}
	if errObj, _ := body["error"].(map[string]any); errObj["code"] != "no_plugin" {
		t.Errorf("error = %v, want no_plugin", body["error"])
	}
	if elapsed > 5*time.Second {
		t.Errorf("took %s: a missing panel must fail fast, not wait out `wait`", elapsed)
	}
}
