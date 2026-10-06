package host

import (
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	lua "github.com/yuin/gopher-lua"
)

// exporter.go — the kwik.exporter.* host API (SPEC.md §28).
//
// The CLI talks to the Kwik Exporter UXP panel through a **mailbox**: a command
// is written to <project>/.kwik/exporter/outbox/<id>.json and the panel answers
// with inbox/<id>.result.json. The panel cannot host a socket (UXP exposes a
// WebSocket client only), and a directory needs no network permission at all —
// the panel already has localFileSystem: "fullAccess".
//
// This file owns the mailbox mechanics (atomic writes, polling, sweeping) and an
// optional loopback HTTP API for tools and agents. The verb catalog stays in Lua
// (lua/lib/exporter.lua); it is handed to kwik.exporter.serve_start so Go never
// needs to know what a verb means.
//
// Everything here is deliberately dumb: layout, bytes and timeouts. Messages and
// exit codes are Lua's.

// exporterProtocol is PROTOCOL.md's version. A command carrying anything else is
// refused rather than mis-executed.
const exporterProtocol = 1

const (
	// exporterHeartbeatFresh decides "the panel is connected" (PROTOCOL.md §2.4).
	exporterHeartbeatFresh = 30 * time.Second
	// exporterPollInterval is how often a blocking command re-checks its inbox.
	exporterPollInterval = 25 * time.Millisecond
)

// exporterPaths is the on-disk layout. One project root, one mailbox.
type exporterPaths struct {
	root      string
	dir       string
	outbox    string
	inbox     string
	heartbeat string
}

func newExporterPaths(root string) exporterPaths {
	dir := filepath.Join(root, ".kwik", "exporter")
	return exporterPaths{
		root:      root,
		dir:       dir,
		outbox:    filepath.Join(dir, "outbox"),
		inbox:     filepath.Join(dir, "inbox"),
		heartbeat: filepath.Join(dir, "plugin.json"),
	}
}

func (p exporterPaths) ensure() error {
	return os.MkdirAll(p.outbox, 0o755)
}

// commandPath and resultPath are the two file names PROTOCOL.md §2 fixes.
func (p exporterPaths) commandPath(id string) string { return filepath.Join(p.outbox, id+".json") }
func (p exporterPaths) resultPath(id string) string  { return filepath.Join(p.inbox, id+".result.json") }

// ---------------------------------------------------------------------------
// small helpers
// ---------------------------------------------------------------------------

// writeJSONAtomic writes via a sibling temp file and a rename, so a reader never
// observes a partial command or result (PROTOCOL.md §2.5).
func writeJSONAtomic(path string, v any) error {
	data, err := json.MarshalIndent(v, "", "  ")
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return err
	}
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, append(data, '\n'), 0o600); err != nil {
		return err
	}
	if err := os.Rename(tmp, path); err != nil {
		_ = os.Remove(tmp)
		return err
	}
	return nil
}

func readJSONFile(path string, v any) error {
	data, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	return json.Unmarshal(data, v)
}

func exporterFiles(dir, suffix string) ([]string, error) {
	entries, err := os.ReadDir(dir)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return nil, nil
		}
		return nil, err
	}
	var names []string
	for _, e := range entries {
		if e.IsDir() || !strings.HasSuffix(e.Name(), suffix) {
			continue
		}
		names = append(names, e.Name())
	}
	sort.Strings(names)
	return names, nil
}

// newCommandID is opaque and unique across processes. The panel only needs it to
// be a file name and to match a result back to a command.
func newCommandID() string {
	var b [6]byte
	if _, err := rand.Read(b[:]); err != nil {
		return fmt.Sprintf("cmd-%d", time.Now().UnixNano())
	}
	return "cmd-" + hex.EncodeToString(b[:])
}

// ---------------------------------------------------------------------------
// kwik.exporter.paths / heartbeat / queue
// ---------------------------------------------------------------------------

// exporterPathsFn implements kwik.exporter.paths(root) -> {root, dir, outbox, inbox, heartbeat}.
//
// Lua composes the layout from this rather than hard-coding it, so the two
// sides cannot drift.
func exporterPathsFn(L *lua.LState) int {
	root := L.CheckString(1)
	p := newExporterPaths(root)
	return ok(L, toLua(L, map[string]any{
		"root":      p.root,
		"dir":       p.dir,
		"outbox":    p.outbox,
		"inbox":     p.inbox,
		"heartbeat": p.heartbeat,
	}))
}

// exporterHeartbeatFn implements kwik.exporter.heartbeat(root) -> table | nil, err.
//
// The table is plugin.json plus two derived fields: `fresh` (is `at` under 30 s
// old) and `age_s`. A missing file is (nil, err) — "no panel has ever run here".
func exporterHeartbeatFn(L *lua.LState) int {
	p := newExporterPaths(L.CheckString(1))

	var hb map[string]any
	if err := readJSONFile(p.heartbeat, &hb); err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return fail(L, "no plugin heartbeat in %s", p.dir)
		}
		return fail(L, "%v", err)
	}

	age := exporterHeartbeatAge(hb)
	hb["age_s"] = int(age.Seconds())
	hb["fresh"] = age < exporterHeartbeatFresh
	return ok(L, toLua(L, hb))
}

// exporterHeartbeatAge parses the heartbeat's `at`. An unreadable stamp counts as
// infinitely old rather than fresh, so a malformed file cannot fake a live panel.
func exporterHeartbeatAge(hb map[string]any) time.Duration {
	raw, _ := hb["at"].(string)
	at, err := time.Parse(time.RFC3339, raw)
	if err != nil {
		return time.Duration(1<<62 - 1)
	}
	age := time.Since(at)
	if age < 0 {
		return 0
	}
	return age
}

// exporterQueueFn implements kwik.exporter.queue(root) -> {outbox, inbox, stale, ids}.
//
// `stale` counts commands past their deadline that still have no result — the
// number `kwik exporter status` surfaces so a stuck export is visible.
func exporterQueueFn(L *lua.LState) int {
	p := newExporterPaths(L.CheckString(1))

	out, err := exporterFiles(p.outbox, ".json")
	if err != nil {
		return fail(L, "%v", err)
	}
	in, err := exporterFiles(p.inbox, ".result.json")
	if err != nil {
		return fail(L, "%v", err)
	}

	stale := 0
	ids := L.NewTable()
	for i, name := range out {
		id := strings.TrimSuffix(name, ".json")
		ids.RawSetInt(i+1, lua.LString(id))
		var cmd struct {
			Deadline string `json:"deadline"`
		}
		if err := readJSONFile(filepath.Join(p.outbox, name), &cmd); err != nil {
			continue
		}
		if at, perr := time.Parse(time.RFC3339, cmd.Deadline); perr == nil && at.Before(time.Now()) {
			if _, statErr := os.Stat(p.resultPath(id)); statErr != nil {
				stale++
			}
		}
	}

	return ok(L, toLua(L, map[string]any{
		"outbox": len(out),
		"inbox":  len(in),
		"stale":  stale,
		"ids":    luaValuesToAny(ids),
	}))
}

func luaValuesToAny(t *lua.LTable) []string {
	var out []string
	t.ForEach(func(_, v lua.LValue) { out = append(out, v.String()) })
	return out
}

// ---------------------------------------------------------------------------
// kwik.exporter.run — the blocking command
// ---------------------------------------------------------------------------

// exporterRunFn implements
// kwik.exporter.run(root, verb, args, timeout_s) -> result, err
//
// It writes the command, waits up to timeout_s for the panel's result, then
// consumes both files. A timeout is *not* an error: it returns a result with
// status="timeout" and removes the abandoned command, so a late panel cannot
// replay a command the caller has already given up on.
func exporterRunFn(L *lua.LState) int {
	root := L.CheckString(1)
	verb := L.CheckString(2)
	args := optionalTable(L, 3)
	timeout := time.Duration(L.OptInt(4, 120)) * time.Second

	result, err := exporterRun(root, verb, args, timeout)
	if err != nil {
		return fail(L, "%v", err)
	}
	return ok(L, toLua(L, result))
}

func exporterRun(root, verb string, args *lua.LTable, timeout time.Duration) (map[string]any, error) {
	p := newExporterPaths(root)
	if err := p.ensure(); err != nil {
		return nil, err
	}

	var argMap any
	if args != nil {
		argMap = fromLua(args)
	} else {
		argMap = map[string]any{}
	}

	id := newCommandID()
	now := time.Now()
	command := map[string]any{
		"protocol":   exporterProtocol,
		"id":         id,
		"verb":       verb,
		"args":       argMap,
		"enqueuedAt": now.UTC().Format(time.RFC3339),
		"deadline":   now.Add(timeout).UTC().Format(time.RFC3339),
	}
	if err := writeJSONAtomic(p.commandPath(id), command); err != nil {
		return nil, err
	}

	result, err := exporterAwait(p, id, timeout)
	if err != nil {
		return nil, err
	}
	if result == nil {
		// Give up: the command is cancelled rather than left for a late panel.
		_ = os.Remove(p.commandPath(id))
		return map[string]any{
			"protocol":    exporterProtocol,
			"id":          id,
			"verb":        verb,
			"ok":          false,
			"status":      "timeout",
			"duration_ms": int(timeout.Milliseconds()),
			"log":         []any{},
			"data":        map[string]any{},
			"error": map[string]any{
				"code":    "timeout",
				"message": fmt.Sprintf("the exporter panel did not answer within %s", timeout),
			},
		}, nil
	}
	return result, nil
}

// exporterAwait polls for the result file. The panel writes the result before
// deleting the command (§2.5), so a result always wins a race with its command.
func exporterAwait(p exporterPaths, id string, timeout time.Duration) (map[string]any, error) {
	deadline := time.Now().Add(timeout)
	for {
		var result map[string]any
		err := readJSONFile(p.resultPath(id), &result)
		switch {
		case err == nil:
			// Consumed: the result is reaped, and the command is removed even if
			// the panel did not get to it (it already answered).
			_ = os.Remove(p.resultPath(id))
			_ = os.Remove(p.commandPath(id))
			if result["id"] == nil {
				result["id"] = id
			}
			return result, nil
		case !errors.Is(err, os.ErrNotExist):
			return nil, err
		}
		if time.Now().After(deadline) {
			return nil, nil
		}
		time.Sleep(exporterPollInterval)
	}
}

// exporterTakeResultFn implements kwik.exporter.take_result(root, id) -> result | nil.
//
// Reads and reaps a result for a fire-and-forget command; nil when it is not
// there yet (the caller decides whether that is a 404 or a retry).
func exporterTakeResultFn(L *lua.LState) int {
	p := newExporterPaths(L.CheckString(1))
	id := L.CheckString(2)

	var result map[string]any
	if err := readJSONFile(p.resultPath(id), &result); err != nil {
		if errors.Is(err, os.ErrNotExist) {
			L.Push(lua.LNil)
			return 1
		}
		return fail(L, "%v", err)
	}
	_ = os.Remove(p.resultPath(id))
	_ = os.Remove(p.commandPath(id))
	return ok(L, toLua(L, result))
}

// exporterSweepFn implements kwik.exporter.sweep(root) -> {commands, results}.
//
// Removes commands past their deadline with no answer, and results nobody has
// read that are older than the same grace period — the §2.6 stale sweep.
func exporterSweepFn(L *lua.LState) int {
	p := newExporterPaths(L.CheckString(1))
	commands, results, err := exporterSweep(p)
	if err != nil {
		return fail(L, "%v", err)
	}
	return ok(L, toLua(L, map[string]any{"commands": commands, "results": results}))
}

func exporterSweep(p exporterPaths) (int, int, error) {
	commands := 0
	names, err := exporterFiles(p.outbox, ".json")
	if err != nil {
		return 0, 0, err
	}
	for _, name := range names {
		id := strings.TrimSuffix(name, ".json")
		var cmd struct {
			Deadline string `json:"deadline"`
		}
		if err := readJSONFile(filepath.Join(p.outbox, name), &cmd); err != nil {
			continue
		}
		at, perr := time.Parse(time.RFC3339, cmd.Deadline)
		if perr != nil || !at.Before(time.Now()) {
			continue
		}
		if _, statErr := os.Stat(p.resultPath(id)); statErr == nil {
			continue // answered: exporterRun or the reader will consume it
		}
		if err := os.Remove(filepath.Join(p.outbox, name)); err == nil {
			commands++
		}
	}

	results := 0
	resultsNames, err := exporterFiles(p.inbox, ".result.json")
	if err != nil {
		return commands, 0, err
	}
	for _, name := range resultsNames {
		info, statErr := os.Stat(filepath.Join(p.inbox, name))
		if statErr != nil || time.Since(info.ModTime()) < exporterHeartbeatFresh*4 {
			continue
		}
		if err := os.Remove(filepath.Join(p.inbox, name)); err == nil {
			results++
		}
	}
	return commands, results, nil
}

// ---------------------------------------------------------------------------
// kwik.exporter.serve_start / serve_wait / serve_stop — the HTTP API
// ---------------------------------------------------------------------------

// exporterServer is one running HTTP API. Lua holds an opaque integer handle;
// the server itself lives here, because gopher-lua is single-threaded and the
// HTTP goroutine must never call back into Lua. Lua drains events instead.
type exporterServer struct {
	root     string
	project  string
	verbs    []map[string]any
	required map[string]map[string]bool
	events   chan map[string]any
	server   *http.Server
	ln       net.Listener
	stopped  chan struct{}
	once     sync.Once
}

var (
	exporterServers   = map[int]*exporterServer{}
	exporterServerSeq int
	exporterServersMu sync.Mutex
)

// exporterServeStartFn implements
// kwik.exporter.serve_start{port, root, project, verbs} -> handle | nil, err.
func exporterServeStartFn(L *lua.LState) int {
	opts := L.CheckTable(1)
	port := int(lua.LNumber(0))
	if v := opts.RawGetString("port"); v != lua.LNil {
		port = int(lua.LVAsNumber(v))
	}
	root := lua.LVAsString(opts.RawGetString("root"))
	project := lua.LVAsString(opts.RawGetString("project"))
	if root == "" {
		return fail(L, "serve_start requires a root")
	}

	srv := &exporterServer{
		root:     root,
		project:  project,
		events:   make(chan map[string]any, 256),
		stopped:  make(chan struct{}),
		required: map[string]map[string]bool{},
	}

	// The verb catalog comes from Lua (the CLI's own view), which is what keeps
	// this file from knowing what any verb means. It backs GET /exporter/verbs
	// and the required-arg check.
	if tbl := opts.RawGetString("verbs"); tbl != lua.LNil {
		if vt, isTable := tbl.(*lua.LTable); isTable {
			vt.ForEach(func(_, entry lua.LValue) {
				et, isTable := entry.(*lua.LTable)
				if !isTable {
					return
				}
				spec := map[string]any{}
				name := lua.LVAsString(et.RawGetString("verb"))
				spec["verb"] = name
				req := map[string]bool{}
				if reqTbl, isTable := et.RawGetString("required").(*lua.LTable); isTable {
					reqTbl.ForEach(func(_, v lua.LValue) { req[v.String()] = true })
				}
				if advTbl, isTable := et.RawGetString("advisory").(*lua.LTable); isTable {
					advTbl.ForEach(func(_, v lua.LValue) { spec["advisory"] = appendAny(spec["advisory"], v.String()) })
				}
				if dataTbl, isTable := et.RawGetString("data").(*lua.LTable); isTable {
					dataTbl.ForEach(func(_, v lua.LValue) { spec["data"] = appendAny(spec["data"], v.String()) })
				}
				if pa := lua.LVAsString(et.RawGetString("panel_action")); pa != "" {
					spec["panel_action"] = pa
				}
				srv.required[name] = req
				srv.verbs = append(srv.verbs, spec)
			})
		}
	}

	ln, err := net.Listen("tcp", fmt.Sprintf("127.0.0.1:%d", port))
	if err != nil {
		return fail(L, "cannot listen on port %d: %v", port, err)
	}
	srv.ln = ln
	srv.server = &http.Server{Handler: srv, ReadHeaderTimeout: 5 * time.Second}

	go func() { _ = srv.server.Serve(ln) }()
	go srv.watchSignals()

	exporterServersMu.Lock()
	exporterServerSeq++
	handle := exporterServerSeq
	exporterServers[handle] = srv
	exporterServersMu.Unlock()

	srv.emit(map[string]any{"kind": "listen", "port": ln.Addr().(*net.TCPAddr).Port})
	return ok(L, lua.LNumber(handle))
}

func appendAny(existing any, v string) []any {
	list, _ := existing.([]any)
	return append(list, v)
}

// exporterServeWaitFn implements
// kwik.exporter.serve_wait(handle, timeout_ms) -> event | nil.
//
// nil means "nothing happened within the timeout", which lets Lua keep its own
// progress output while `serve` runs.
func exporterServeWaitFn(L *lua.LState) int {
	handle := L.CheckInt(1)
	timeout := time.Duration(L.OptInt(2, 500)) * time.Millisecond

	srv := exporterServerFor(handle)
	if srv == nil {
		return fail(L, "unknown serve handle %d", handle)
	}

	select {
	case ev := <-srv.events:
		return ok(L, toLua(L, ev))
	case <-srv.stopped:
		return ok(L, toLua(L, map[string]any{"kind": "stopped"}))
	case <-time.After(timeout):
		L.Push(lua.LNil)
		return 1
	}
}

// exporterServeStopFn implements kwik.exporter.serve_stop(handle) -> true.
func exporterServeStopFn(L *lua.LState) int {
	handle := L.CheckInt(1)
	if srv := exporterServerFor(handle); srv != nil {
		srv.shutdown()
	}
	return ok(L, lua.LTrue)
}

func exporterServerFor(handle int) *exporterServer {
	exporterServersMu.Lock()
	defer exporterServersMu.Unlock()
	return exporterServers[handle]
}

func (s *exporterServer) emit(ev map[string]any) {
	select {
	case s.events <- ev:
	case <-s.stopped:
	}
}

func (s *exporterServer) watchSignals() {
	ch := make(chan os.Signal, 1)
	signal.Notify(ch, os.Interrupt, syscall.SIGTERM)
	defer signal.Stop(ch)
	select {
	case <-ch:
		s.shutdown()
	case <-s.stopped:
	}
}

func (s *exporterServer) shutdown() {
	s.once.Do(func() {
		close(s.stopped)
		_ = s.server.Close()
		exporterServersMu.Lock()
		for handle, srv := range exporterServers {
			if srv == s {
				delete(exporterServers, handle)
			}
		}
		exporterServersMu.Unlock()
	})
}

func (s *exporterServer) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	started := time.Now()
	path := strings.TrimPrefix(r.URL.Path, "/exporter")
	status := 0

	switch {
	case r.Method == http.MethodOptions:
		w.WriteHeader(http.StatusNoContent)
		status = http.StatusNoContent
	case path == "/health" && r.Method == http.MethodGet:
		status = s.respond(w, http.StatusOK, map[string]any{
			"protocol": exporterProtocol,
			"cli":      "kwik",
			"project":  s.project,
		})
	case path == "/status" && r.Method == http.MethodGet:
		status = s.handleStatus(w)
	case path == "/verbs" && r.Method == http.MethodGet:
		status = s.respond(w, http.StatusOK, map[string]any{
			"protocol": exporterProtocol,
			"verbs":    s.verbs,
		})
	case path == "/enqueue" && r.Method == http.MethodPost:
		status = s.handleEnqueue(w, r)
	case strings.HasPrefix(path, "/result/") && r.Method == http.MethodGet:
		status = s.handleResult(w, strings.TrimPrefix(path, "/result/"))
	case path == "/health" || path == "/status" || path == "/verbs" || path == "/enqueue":
		status = s.respondErr(w, http.StatusMethodNotAllowed, "method_not_allowed",
			r.Method+" "+r.URL.Path, "")
	default:
		status = s.respondErr(w, http.StatusNotFound, "unknown_path",
			"no such path "+r.URL.Path, "endpoints live under /exporter/")
	}

	s.emit(map[string]any{
		"kind":   "request",
		"method": r.Method,
		"path":   "/exporter" + path,
		"status": status,
		"ms":     time.Since(started).Milliseconds(),
	})
}

func (s *exporterServer) respond(w http.ResponseWriter, status int, body any) int {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(body)
	return status
}

func (s *exporterServer) respondErr(w http.ResponseWriter, status int, code, message, hint string) int {
	errBody := map[string]any{"code": code, "message": message}
	if hint != "" {
		errBody["hint"] = hint
	}
	return s.respond(w, status, map[string]any{"protocol": exporterProtocol, "error": errBody})
}

func (s *exporterServer) handleStatus(w http.ResponseWriter) int {
	p := newExporterPaths(s.root)

	plugin := map[string]any{"connected": false}
	if hb, _ := readJSONFileMap(p.heartbeat); hb != nil {
		age := exporterHeartbeatAge(hb)
		plugin["connected"] = age < exporterHeartbeatFresh
		plugin["plugin"] = hb["plugin"]
		plugin["photoshop"] = hb["photoshop"]
		plugin["heartbeat_age_s"] = int(age.Seconds())
	}

	out, _ := exporterFiles(p.outbox, ".json")
	in, _ := exporterFiles(p.inbox, ".result.json")
	_, stale, _ := exporterSweep(p) // counts are what matter here

	return s.respond(w, http.StatusOK, map[string]any{
		"protocol":  exporterProtocol,
		"transport": "file",
		"project":   map[string]any{"root": s.project},
		"plugin":    plugin,
		"queue": map[string]any{
			"outbox": len(out),
			"inbox":  len(in),
			"stale":  stale,
		},
	})
}

func readJSONFileMap(path string) (map[string]any, error) {
	var m map[string]any
	if err := readJSONFile(path, &m); err != nil {
		return nil, err
	}
	return m, nil
}

func (s *exporterServer) handleEnqueue(w http.ResponseWriter, r *http.Request) int {
	var body map[string]any
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
		return s.respondErr(w, http.StatusBadRequest, "bad_request", "body is not valid JSON", "")
	}
	if int(numField(body, "protocol")) != exporterProtocol {
		return s.respondErr(w, http.StatusBadRequest, "protocol_mismatch",
			fmt.Sprintf("expected protocol %d", exporterProtocol),
			"GET /exporter/health reports the server's protocol without needing one")
	}

	verb, _ := body["verb"].(string)
	if verb == "" {
		return s.respondErr(w, http.StatusBadRequest, "bad_request", "enqueue is missing `verb`", "")
	}
	if _, known := s.required[verb]; !known {
		return s.respondErr(w, http.StatusBadRequest, "unknown_verb",
			verb+" is not a verb", "GET /exporter/verbs lists them")
	}

	args, _ := body["args"].(map[string]any)
	if raw, present := body["args"]; present && raw != nil {
		if _, isMap := raw.(map[string]any); !isMap {
			return s.respondErr(w, http.StatusBadRequest, "bad_request", "`args` must be an object", "")
		}
	}
	if args == nil {
		args = map[string]any{}
	}
	for field := range s.required[verb] {
		if _, present := args[field]; !present {
			return s.respondErr(w, http.StatusBadRequest, "bad_request",
				fmt.Sprintf("%s requires args.%s", verb, field), "")
		}
	}

	wait := numField(body, "wait")
	if wait < 0 {
		return s.respondErr(w, http.StatusBadRequest, "bad_request", "wait must be a non-negative number", "")
	}

	p := newExporterPaths(s.root)
	if err := p.ensure(); err != nil {
		return s.respondErr(w, http.StatusInternalServerError, "bad_request", err.Error(), "")
	}

	id, _ := body["id"].(string)
	if id == "" {
		id = newCommandID()
	} else if _, err := os.Stat(p.commandPath(id)); err == nil {
		return s.respondErr(w, http.StatusBadRequest, "bad_request", "id "+id+" was already used", "ids are single-use")
	} else if _, err := os.Stat(p.resultPath(id)); err == nil {
		return s.respondErr(w, http.StatusBadRequest, "bad_request", "id "+id+" was already used", "ids are single-use")
	}

	now := time.Now()
	command := map[string]any{
		"protocol":   exporterProtocol,
		"id":         id,
		"verb":       verb,
		"args":       args,
		"enqueuedAt": now.UTC().Format(time.RFC3339),
		"deadline":   now.Add(time.Duration(wait) * time.Second).UTC().Format(time.RFC3339),
	}
	if err := writeJSONAtomic(p.commandPath(id), command); err != nil {
		return s.respondErr(w, http.StatusInternalServerError, "bad_request", err.Error(), "")
	}
	s.emit(map[string]any{"kind": "enqueue", "id": id, "verb": verb})

	if wait == 0 {
		return s.respond(w, http.StatusAccepted, map[string]any{
			"protocol": exporterProtocol,
			"id":       id,
			"verb":     verb,
			"status":   "queued",
		})
	}

	if !s.panelConnected(p) {
		_ = os.Remove(p.commandPath(id))
		return s.respondErr(w, http.StatusConflict, "no_plugin",
			"no exporter plugin is connected",
			"open Photoshop and the Kwik Exporter panel (its heartbeat is stale)")
	}

	result, err := exporterAwait(p, id, time.Duration(wait)*time.Second)
	if err != nil {
		return s.respondErr(w, http.StatusInternalServerError, "bad_request", err.Error(), "")
	}
	if result == nil {
		_ = os.Remove(p.commandPath(id))
		return s.respond(w, http.StatusOK, map[string]any{
			"protocol":    exporterProtocol,
			"id":          id,
			"verb":        verb,
			"ok":          false,
			"status":      "timeout",
			"duration_ms": int(wait * 1000),
			"log":         []any{},
			"data":        map[string]any{},
			"error": map[string]any{
				"code":    "timeout",
				"message": fmt.Sprintf("the panel did not answer within %ds", int(wait)),
			},
		})
	}
	s.emit(map[string]any{
		"kind": "answered",
		"id":   id,
		"verb": verb,
		"ok":   result["ok"],
	})
	return s.respond(w, http.StatusOK, result)
}

func (s *exporterServer) handleResult(w http.ResponseWriter, id string) int {
	if id == "" {
		return s.respondErr(w, http.StatusBadRequest, "bad_request", "result requires an id", "")
	}
	p := newExporterPaths(s.root)
	var result map[string]any
	if err := readJSONFile(p.resultPath(id), &result); err != nil {
		return s.respondErr(w, http.StatusNotFound, "unknown_id",
			"no stored result for "+id, "results are reaped once read")
	}
	_ = os.Remove(p.resultPath(id))
	_ = os.Remove(p.commandPath(id))
	return s.respond(w, http.StatusOK, result)
}

func (s *exporterServer) panelConnected(p exporterPaths) bool {
	hb, err := readJSONFileMap(p.heartbeat)
	if err != nil {
		return false
	}
	return exporterHeartbeatAge(hb) < exporterHeartbeatFresh
}

func numField(m map[string]any, key string) float64 {
	switch v := m[key].(type) {
	case float64:
		return v
	case json.Number:
		f, _ := v.Float64()
		return f
	case string:
		f, _ := strconv.ParseFloat(v, 64)
		return f
	}
	return 0
}
