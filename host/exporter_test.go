package host

import (
	"bytes"
	"encoding/json"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"strings"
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
//
// The returned func stops the goroutine **and waits for it**, and every caller
// defers it. Closing a stop channel is not enough: the goroutine can be between
// `MkdirAll` and its write when the test returns, and then `t.TempDir`'s cleanup
// fails with "directory not empty" — measured on macOS CI, where the same commit
// was green on one run and red on the next (TestExporterRunRoundTrip, 2026-12-04).
func playPlugin(t *testing.T, root string, answer func(verb string, args map[string]any) map[string]any) func() {
	t.Helper()
	p := newExporterPaths(root)
	stop := make(chan struct{})
	done := make(chan struct{})

	go func() {
		defer close(done)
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

	return func() {
		close(stop)
		<-done
	}
}

// waitForPanel blocks until playPlugin has published a heartbeat, so a blocking
// enqueue is not refused for a panel that is one tick away from polling.
func waitForPanel(t *testing.T, root string) {
	t.Helper()
	p := newExporterPaths(root)
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		if hb, err := readJSONFileMap(p.heartbeat); err == nil {
			if exporterHeartbeatAge(hb) < exporterHeartbeatFresh {
				return
			}
		}
		time.Sleep(5 * time.Millisecond)
	}
	t.Fatal("the test panel never published a heartbeat")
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
	defer playPlugin(t, root, func(verb string, args map[string]any) map[string]any {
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
	})()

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
				{ verb = "ping", args = {}, data = {"pong"}, panel_action = "—" },
				{ verb = "project.open", args = { root = { type = "string", required = true } }, data = {"root"}, panel_action = "Select Folder" },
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
	if body["transport"] != "file" {
		t.Errorf("health transport = %v, want file (PROTOCOL.md §3.1)", body["transport"])
	}

	status, body = getJSON(t, base+"/verbs")
	if status != http.StatusOK {
		t.Errorf("verbs status = %d, want 200", status)
	}
	list, _ := body["verbs"].([]any)
	if len(list) != 2 {
		t.Errorf("verbs = %v, want the two the test supplied", body["verbs"])
	}
	// PROTOCOL.md §3.3: required args must be discoverable, or a client gets an
	// unexplained 400 from the check this same catalog drives.
	var open map[string]any
	for _, e := range list {
		if entry, ok := e.(map[string]any); ok && entry["verb"] == "project.open" {
			open, _ = entry["args"].(map[string]any)
		}
	}
	if open == nil {
		t.Fatalf("project.open has no args map: %v", list)
	}
	rootArg, _ := open["root"].(map[string]any)
	if rootArg == nil || rootArg["required"] != true || rootArg["type"] != "string" {
		t.Errorf("project.open args.root = %v, want {type:string, required:true}", open["root"])
	}

	status, body = getJSON(t, base+"/status")
	if status != http.StatusOK {
		t.Errorf("status = %d, want 200", status)
	}
	plugin, _ := body["plugin"].(map[string]any)
	if plugin == nil || plugin["connected"] != false {
		t.Errorf("plugin = %v, want connected:false with no heartbeat", body["plugin"])
	}
	for _, key := range []string{"book", "active_document"} {
		if _, present := body["project"].(map[string]any)[key]; !present {
			t.Errorf("status project.%s missing (PROTOCOL.md §3.2)", key)
		}
	}
	if _, present := body["photoshop"].(map[string]any); !present {
		t.Error("status photoshop missing (PROTOCOL.md §3.2)")
	}
	if _, present := body["queue"].(map[string]any)["completed"]; !present {
		t.Error("status queue.completed missing (PROTOCOL.md §3.2)")
	}
}

// TestExporterServeEnqueue: the blocking API path, including the required-arg
// check and the protocol guard.
func TestExporterServeEnqueue(t *testing.T) {
	root := t.TempDir()
	defer playPlugin(t, root, func(verb string, args map[string]any) map[string]any {
		return map[string]any{"ok": true, "status": "done", "log": []any{}, "data": map[string]any{"pong": true}}
	})()

	waitForPanel(t, root)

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

// TestExporterPathsAreTheDocumentedLayout pins the wire layout with literals.
//
// Everything else derives paths from newExporterPaths / kwik.exporter.paths, so
// without this a rename keeps the whole suite green while the real panel (which
// PROTOCOL.md §2.1 binds) stops finding commands.
func TestExporterPathsAreTheDocumentedLayout(t *testing.T) {
	root := t.TempDir()
	p := newExporterPaths(root)

	want := map[string]string{
		"dir":       filepath.Join(root, ".kwik", "exporter"),
		"outbox":    filepath.Join(root, ".kwik", "exporter", "outbox"),
		"inbox":     filepath.Join(root, ".kwik", "exporter", "inbox"),
		"heartbeat": filepath.Join(root, ".kwik", "exporter", "plugin.json"),
		"command":   filepath.Join(root, ".kwik", "exporter", "outbox", "cmd-1.json"),
		"result":    filepath.Join(root, ".kwik", "exporter", "inbox", "cmd-1.result.json"),
	}
	got := map[string]string{
		"dir":       p.dir,
		"outbox":    p.outbox,
		"inbox":     p.inbox,
		"heartbeat": p.heartbeat,
		"command":   p.commandPath("cmd-1"),
		"result":    p.resultPath("cmd-1"),
	}
	for key, expected := range want {
		if got[key] != expected {
			t.Errorf("%s = %s, want %s", key, got[key], expected)
		}
	}
}

// TestExporterTakeResultReadsOnce: a result is readable exactly once, so two
// pollers cannot both act on the same answer (PROTOCOL.md §3.5).
func TestExporterTakeResultReadsOnce(t *testing.T) {
	root := t.TempDir()
	p := newExporterPaths(root)
	if err := p.ensure(); err != nil {
		t.Fatalf("ensure: %v", err)
	}
	if err := writeJSONAtomic(p.resultPath("cmd-manual"), map[string]any{
		"protocol": exporterProtocol, "id": "cmd-manual", "ok": true, "status": "done",
	}); err != nil {
		t.Fatalf("write result: %v", err)
	}

	L := testState(t)
	if err := L.DoString(fmt.Sprintf(`
		first = kwik.exporter.take_result(%s, "cmd-manual")
		second = kwik.exporter.take_result(%s, "cmd-manual")
	`, luaQuote(root), luaQuote(root))); err != nil {
		t.Fatalf("take_result: %v", err)
	}

	if _, isTable := L.GetGlobal("first").(*lua.LTable); !isTable {
		t.Fatalf("first = %v, want a table", L.GetGlobal("first"))
	}
	if L.GetGlobal("second") != lua.LNil {
		t.Errorf("second = %v, want nil: a result must not be readable twice", L.GetGlobal("second"))
	}
}

// TestExporterFireAndForgetSurvivesStatus is the regression test for the sweep
// eating `wait: 0` commands: the command must still be there after a status
// read, because that is exactly when a dashboard would poll.
func TestExporterFireAndForgetSurvivesStatus(t *testing.T) {
	root := t.TempDir()
	_, _, port := serveStart(t, root)
	base := fmt.Sprintf("http://127.0.0.1:%d/exporter", port)

	status, body := postJSON(t, base+"/enqueue", map[string]any{
		"protocol": exporterProtocol, "verb": "ping", "args": map[string]any{}, "wait": 0,
	})
	if status != http.StatusAccepted {
		t.Fatalf("status = %d, want 202 (body %v)", status, body)
	}
	id, _ := body["id"].(string)
	if id == "" {
		t.Fatal("202 carried no id")
	}

	for i := 0; i < 3; i++ {
		code, statusBody := getJSON(t, base+"/status")
		if code != http.StatusOK {
			t.Fatalf("status = %d, want 200", code)
		}
		queue, _ := statusBody["queue"].(map[string]any)
		if queue["outbox"] != float64(1) {
			t.Fatalf("GET /status #%d left queue.outbox = %v, want 1: a read must not delete mail",
				i+1, queue["outbox"])
		}
		if queue["stale"] != float64(0) {
			t.Errorf("a freshly queued command is reported stale: queue.stale = %v", queue["stale"])
		}
	}

	p := newExporterPaths(root)
	var cmd map[string]any
	if err := readJSONFile(p.commandPath(id), &cmd); err != nil {
		t.Fatalf("command file gone: %v", err)
	}
	deadline, err := time.Parse(time.RFC3339, cmd["deadline"].(string))
	if err != nil {
		t.Fatalf("deadline %v: %v", cmd["deadline"], err)
	}
	if !deadline.After(time.Now()) {
		t.Errorf("deadline %s is in the past: the command expires before a panel can poll it", deadline)
	}
}

// TestExporterServeResultIsReadOnce drives the async path end to end: 202, the
// panel answers, the result is fetched once, then it is gone.
func TestExporterServeResultIsReadOnce(t *testing.T) {
	root := t.TempDir()
	defer playPlugin(t, root, func(verb string, args map[string]any) map[string]any {
		return map[string]any{"ok": true, "status": "done", "log": []any{}, "data": map[string]any{"pong": true}}
	})()

	_, _, port := serveStart(t, root)
	base := fmt.Sprintf("http://127.0.0.1:%d/exporter", port)

	status, body := postJSON(t, base+"/enqueue", map[string]any{
		"protocol": exporterProtocol, "verb": "ping", "args": map[string]any{}, "wait": 0,
	})
	if status != http.StatusAccepted {
		t.Fatalf("enqueue status = %d, want 202", status)
	}
	id := body["id"].(string)

	var result map[string]any
	deadline := time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) {
		code, got := getJSON(t, base+"/result/"+id)
		if code == http.StatusOK {
			result = got
			break
		}
		time.Sleep(20 * time.Millisecond)
	}
	if result == nil {
		t.Fatal("the result never became readable")
	}
	if result["status"] != "done" {
		t.Errorf("status = %v, want done", result["status"])
	}
	// §4.2: the envelope carries these even when the panel omits them.
	if result["verb"] != "ping" {
		t.Errorf("verb = %v, want ping", result["verb"])
	}
	if result["protocol"] != float64(exporterProtocol) {
		t.Errorf("protocol = %v, want %d", result["protocol"], exporterProtocol)
	}

	if code, _ := getJSON(t, base+"/result/"+id); code != http.StatusNotFound {
		t.Errorf("second read = %d, want 404 (a result is readable once)", code)
	}
}

// TestExporterRefusedRequestsWriteNothing: a refusal must not leave work in the
// mailbox for a panel that turns up later (SPEC.md §28.4).
func TestExporterServeRefusedRequestsWriteNothing(t *testing.T) {
	root := t.TempDir()
	_, _, port := serveStart(t, root)
	base := fmt.Sprintf("http://127.0.0.1:%d/exporter", port)

	cases := []struct {
		name string
		body map[string]any
		want int
	}{
		{"missing arg", map[string]any{"protocol": exporterProtocol, "verb": "project.open",
			"args": map[string]any{}, "wait": 5}, http.StatusBadRequest},
		{"protocol mismatch", map[string]any{"protocol": exporterProtocol + 1, "verb": "ping",
			"args": map[string]any{}, "wait": 5}, http.StatusBadRequest},
		{"unknown verb", map[string]any{"protocol": exporterProtocol, "verb": "export.everything",
			"args": map[string]any{}, "wait": 5}, http.StatusBadRequest},
		{"no plugin", map[string]any{"protocol": exporterProtocol, "verb": "ping",
			"args": map[string]any{}, "wait": 5}, http.StatusConflict},
		{"traversal id", map[string]any{"protocol": exporterProtocol, "verb": "ping",
			"args": map[string]any{}, "id": "../../project.json", "wait": 0}, http.StatusBadRequest},
	}

	p := newExporterPaths(root)
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			status, body := postJSON(t, base+"/enqueue", tc.body)
			if status != tc.want {
				t.Fatalf("status = %d, want %d (body %v)", status, tc.want, body)
			}
			if names, _ := exporterFiles(p.outbox, ".json"); len(names) != 0 {
				t.Errorf("a refused request wrote %v", names)
			}
		})
	}
}

// TestExporterResultPathTraversalIsRefused: the id is a URL segment and a file
// name, so a dot segment must not escape the mailbox.
func TestExporterResultPathTraversalIsRefused(t *testing.T) {
	root := t.TempDir()
	_, _, port := serveStart(t, root)
	base := fmt.Sprintf("http://127.0.0.1:%d/exporter", port)

	outside := filepath.Join(root, ".kwik", "taken.result.json")
	if err := writeJSONAtomic(outside, map[string]any{"ok": true}); err != nil {
		t.Fatalf("seed: %v", err)
	}

	// The Go http client normalises the path, so it is sent raw.
	req, err := http.NewRequest("GET", base+"/result/..%2F..%2Ftaken", nil)
	if err != nil {
		t.Fatalf("request: %v", err)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatalf("GET: %v", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode == http.StatusOK {
		t.Error("a traversal id read a file outside the inbox")
	}
	if _, err := os.Stat(outside); err != nil {
		t.Errorf("the file outside the inbox was deleted: %v", err)
	}
}

// TestExporterResultJsonKeepsEmptyArrays covers a silent contract break found by
// driving a real panel: Lua cannot tell an empty JSON array from an empty table,
// so re-encoding a result turns "psds": [] into "psds": {}. The result therefore
// carries its own JSON text, and --json prints that.
func TestExporterResultJsonKeepsEmptyArrays(t *testing.T) {
	root := t.TempDir()
	defer playPlugin(t, root, func(verb string, args map[string]any) map[string]any {
		return map[string]any{
			"ok": true, "status": "done", "log": []any{},
			"data": map[string]any{"psds": []any{}},
		}
	})()

	L := testState(t)
	if err := L.DoString(fmt.Sprintf(`
		result = kwik.exporter.run(%s, "psd.scan", {}, 5)
	`, luaQuote(root))); err != nil {
		t.Fatalf("run: %v", err)
	}

	tbl, isTable := L.GetGlobal("result").(*lua.LTable)
	if !isTable {
		t.Fatalf("result = %v, want a table", L.GetGlobal("result"))
	}
	raw := tbl.RawGetString("_json")
	if raw == lua.LNil {
		t.Fatal("result has no _json, so --json would re-encode and lose empty arrays")
	}
	for _, want := range []string{`"psds":[]`, `"log":[]`} {
		if !strings.Contains(raw.String(), want) {
			t.Errorf("_json = %s, want it to contain %s", raw.String(), want)
		}
	}
}
