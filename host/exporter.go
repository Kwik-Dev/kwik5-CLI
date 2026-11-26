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
	"regexp"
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
	// exporterResultGrace is how long an unread result, or an unanswered
	// fire-and-forget command, survives the sweep. It is deliberately unrelated
	// to heartbeat freshness: a client that polls for a result later than this
	// gets 404, which is why it is measured in minutes.
	exporterResultGrace = 10 * time.Minute
	// exporterFireAndForgetTTL is the default horizon for a `wait: 0` command:
	// the panel may be opened long after the command was written.
	exporterFireAndForgetTTL = 10 * time.Minute
	// exporterMaxBody caps a request body. The API is loopback-only but it is
	// still a socket that any local process (or web page) can write to.
	exporterMaxBody = 1 << 20
	// exporterMaxAgeS caps a reported heartbeat age, so an unparsable stamp does
	// not print "last heartbeat 4611686018s ago".
	exporterMaxAgeS = 86400
)

// exporterIDPattern is the only shape an id may take. It is a file name AND a
// URL path segment, so it must not contain a separator or a dot segment.
var exporterIDPattern = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$`)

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
	// A unique temp name, not the fixed `path + ".tmp"`: two writers racing on
	// the same target must not interleave into one partial file.
	f, err := os.CreateTemp(filepath.Dir(path), filepath.Base(path)+".*.tmp")
	if err != nil {
		return err
	}
	tmp := f.Name()
	if _, err := f.Write(append(data, '\n')); err != nil {
		f.Close()
		_ = os.Remove(tmp)
		return err
	}
	if err := f.Close(); err != nil {
		_ = os.Remove(tmp)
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
	hb["age_s"] = exporterReportableAge(age)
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
		// A stamp in the future is clock skew (or a hand-written file). Treating
		// it as perfectly fresh would pass every liveness check for the whole
		// skew, so it reads as stale instead.
		return time.Duration(1<<62 - 1)
	}
	return age
}

// exporterReportableAge is the age a user should be shown: capped, so a corrupt
// stamp cannot print an astronomically large (or, on a 32-bit int, negative)
// number of seconds.
func exporterReportableAge(age time.Duration) int {
	secs := int(age.Seconds())
	if secs > exporterMaxAgeS {
		return exporterMaxAgeS
	}
	return secs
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

	ids := make([]any, 0, len(out))
	for _, name := range out {
		ids = append(ids, strings.TrimSuffix(name, ".json"))
	}

	return ok(L, toLua(L, map[string]any{
		"outbox": len(out),
		"inbox":  len(in),
		"stale":  exporterStaleCount(p, out),
		"ids":    ids,
	}))
}

// exporterStaleCount counts commands past their deadline with no result — the
// number `status` reports. It never deletes: counting and reaping are separate
// on purpose, so a read endpoint cannot destroy work.
func exporterStaleCount(p exporterPaths, names []string) int {
	stale := 0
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
		if _, statErr := os.Stat(p.resultPath(id)); statErr != nil {
			stale++
		}
	}
	return stale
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
		"deadline":   now.Add(timeout + exporterResultGrace).UTC().Format(time.RFC3339),
	}
	if err := writeJSONAtomic(p.commandPath(id), command); err != nil {
		return nil, err
	}

	result, err := exporterAwait(p, id, verb, now, timeout)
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

// exporterEnqueueFn implements
// kwik.exporter.enqueue(root, verb, args, ttl_s) -> id | nil, err
//
// Fire-and-forget: the command is written with a real horizon and left for the
// panel. The id is the handle for take_result, and the point of the mode is that
// the panel need not be running yet.
func exporterEnqueueFn(L *lua.LState) int {
	root := L.CheckString(1)
	verb := L.CheckString(2)
	args := optionalTable(L, 3)
	ttl := time.Duration(L.OptInt(4, int(exporterFireAndForgetTTL.Seconds()))) * time.Second
	if ttl <= 0 {
		ttl = exporterFireAndForgetTTL
	}

	p := newExporterPaths(root)
	if err := p.ensure(); err != nil {
		return fail(L, "%v", err)
	}

	var argMap any = map[string]any{}
	if args != nil {
		argMap = fromLua(args)
	}

	id := newCommandID()
	now := time.Now()
	if err := writeJSONAtomic(p.commandPath(id), map[string]any{
		"protocol":   exporterProtocol,
		"id":         id,
		"verb":       verb,
		"args":       argMap,
		"enqueuedAt": now.UTC().Format(time.RFC3339),
		"deadline":   now.Add(ttl).UTC().Format(time.RFC3339),
	}); err != nil {
		return fail(L, "%v", err)
	}
	return ok(L, lua.LString(id))
}

// exporterAwait polls for the result file. The panel writes the result before
// deleting the command (§2.5), so a result always wins a race with its command.
func exporterAwait(p exporterPaths, id, verb string, started time.Time, timeout time.Duration) (map[string]any, error) {
	deadline := time.Now().Add(timeout)
	for {
		result, found, err := exporterClaimResult(p, id)
		if err != nil {
			return nil, err
		}
		if found {
			// Consumed: the command is removed even if the panel did not get to
			// it, because it has already answered.
			_ = os.Remove(p.commandPath(id))
			return exporterStampResult(result, id, verb, started), nil
		}
		if time.Now().After(deadline) {
			return nil, nil
		}
		time.Sleep(exporterPollInterval)
	}
}

// exporterClaimResult moves the result file aside before reading it, so two
// readers cannot both return the same Result (§3.5: a result is readable once).
// `found` is false when another consumer won the race, or there is nothing yet.
func exporterClaimResult(p exporterPaths, id string) (map[string]any, bool, error) {
	src := p.resultPath(id)
	claimed := fmt.Sprintf("%s.claim-%s", src, newClaimToken())

	if err := os.Rename(src, claimed); err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return nil, false, nil
		}
		return nil, false, err
	}
	defer os.Remove(claimed)

	var result map[string]any
	if err := readJSONFile(claimed, &result); err != nil {
		return nil, false, err
	}
	return result, true, nil
}

func newClaimToken() string {
	var b [4]byte
	if _, err := rand.Read(b[:]); err != nil {
		return strconv.FormatInt(time.Now().UnixNano(), 36)
	}
	return hex.EncodeToString(b[:])
}

// withRawJSON attaches the result's own JSON text under "_json".
//
// Lua cannot represent an empty array: an empty JSON array decodes to an empty
// table, which re-encodes as {}. Go can tell the difference, so the text is
// captured here and `--json` prints it verbatim — otherwise a caller sees
// "psds":{} where the wire said "psds":[].
func withRawJSON(result map[string]any) map[string]any {
	if _, exists := result["_json"]; exists {
		return result
	}
	if encoded, err := json.Marshal(result); err == nil {
		result["_json"] = string(encoded)
	}
	return result
}

// exporterStampResult fills the envelope fields a panel is not required to send,
// so §4.2 holds whether the result came from a real plugin or a minimal one.
func exporterStampResult(result map[string]any, id, verb string, started time.Time) map[string]any {
	if result["protocol"] == nil {
		result["protocol"] = exporterProtocol
	}
	if result["id"] == nil {
		result["id"] = id
	}
	if result["verb"] == nil {
		result["verb"] = verb
	}
	if result["duration_ms"] == nil {
		result["duration_ms"] = int(time.Since(started).Milliseconds())
	}
	if result["status"] == nil {
		if result["ok"] == true {
			result["status"] = "done"
		} else {
			result["status"] = "error"
		}
	}
	return withRawJSON(result)
}

// exporterTakeResultFn implements kwik.exporter.take_result(root, id) -> result | nil.
//
// Reads and reaps a result for a fire-and-forget command; nil when it is not
// there yet (the caller decides whether that is a 404 or a retry).
func exporterTakeResultFn(L *lua.LState) int {
	p := newExporterPaths(L.CheckString(1))
	id := L.CheckString(2)

	result, found, err := exporterClaimResult(p, id)
	if err != nil {
		return fail(L, "%v", err)
	}
	if !found {
		L.Push(lua.LNil)
		return 1
	}
	_ = os.Remove(p.commandPath(id))
	return ok(L, toLua(L, withRawJSON(result)))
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
		if statErr != nil || time.Since(info.ModTime()) < exporterResultGrace {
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
	root      string
	project   string
	version   string
	book      string
	psProcess string
	verbs     []map[string]any
	required  map[string]map[string]bool
	events    chan map[string]any
	server    *http.Server
	ln        net.Listener
	stopped   chan struct{}
	once      sync.Once

	// completed counts results this server consumed, and used remembers every id
	// it issued. Both are per-session: ids are single-use for the life of the
	// server, not just while their file happens to exist.
	mu        sync.Mutex
	completed int
	used      map[string]bool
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
		root:      root,
		project:   project,
		version:   lua.LVAsString(opts.RawGetString("version")),
		book:      lua.LVAsString(opts.RawGetString("book")),
		psProcess: lua.LVAsString(opts.RawGetString("photoshop_process")),
		events:    make(chan map[string]any, 256),
		stopped:   make(chan struct{}),
		required:  map[string]map[string]bool{},
		used:      map[string]bool{},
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

				// PROTOCOL.md §3.3: args is a per-name map, so a client can
				// discover every argument, not just the required ones.
				argsSpec := map[string]any{}
				if argsTbl, isTable := et.RawGetString("args").(*lua.LTable); isTable {
					argsTbl.ForEach(func(k, v lua.LValue) {
						entry, isEntry := v.(*lua.LTable)
						if !isEntry {
							return
						}
						arg := map[string]any{}
						if t := lua.LVAsString(entry.RawGetString("type")); t != "" {
							arg["type"] = t
						}
						if entry.RawGetString("required") == lua.LTrue {
							arg["required"] = true
							req[k.String()] = true
						}
						if entry.RawGetString("advisory") == lua.LTrue {
							arg["advisory"] = true
						}
						argsSpec[k.String()] = arg
					})
				}
				spec["args"] = argsSpec
				if dataTbl, isTable := et.RawGetString("data").(*lua.LTable); isTable {
					dataTbl.ForEach(func(_, v lua.LValue) { spec["data"] = appendAny(spec["data"], v.String()) })
				}
				if pa := lua.LVAsString(et.RawGetString("panel_action")); pa != "" {
					spec["panel_action"] = pa
				}
				if summary := lua.LVAsString(et.RawGetString("summary")); summary != "" {
					spec["summary"] = summary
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
		// A stopped server reports `stopped` rather than an error: Lua's loop
		// treats a nil event as "nothing happened", so an error would spin.
		return ok(L, toLua(L, map[string]any{"kind": "stopped", "reason": "unknown handle"}))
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
		exporterServersMu.Lock()
		delete(exporterServers, handle)
		exporterServersMu.Unlock()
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
		// The handle is deliberately NOT removed here: shutting down closes
		// `stopped`, and serve_wait must keep seeing that channel. Removing the
		// entry would make serve_wait return an error, which Lua treats as
		// "nothing happened" - a busy loop. serve_stop removes it.
	})
}

func (s *exporterServer) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	started := time.Now()
	path := strings.TrimPrefix(r.URL.Path, "/exporter")

	// Emitted before dispatch so an enqueue's own line does not print before
	// the request it belongs to.
	s.emit(map[string]any{"kind": "request", "method": r.Method, "path": "/exporter" + path})

	known := path == "/health" || path == "/status" || path == "/verbs" ||
		path == "/enqueue" || strings.HasPrefix(path, "/result/")

	status := 0
	switch {
	case r.Method == http.MethodOptions:
		// Every path, before anything else (PROTOCOL.md §4).
		w.WriteHeader(http.StatusNoContent)
		status = http.StatusNoContent
	case !known:
		status = s.respondErr(w, http.StatusNotFound, "unknown_path",
			"no such path "+r.URL.Path, "endpoints live under /exporter/")
	case path == "/health" && r.Method == http.MethodGet:
		status = s.handleHealth(w)
	case path == "/status" && r.Method == http.MethodGet:
		status = s.handleStatus(w)
	case path == "/verbs" && r.Method == http.MethodGet:
		status = s.handleVerbs(w)
	case path == "/enqueue" && r.Method == http.MethodPost:
		status = s.handleEnqueue(w, r)
	case strings.HasPrefix(path, "/result/") && r.Method == http.MethodGet:
		status = s.handleResult(w, strings.TrimPrefix(path, "/result/"))
	default:
		// A known path with the wrong method, including /result/<id>.
		status = s.respondErr(w, http.StatusMethodNotAllowed, "method_not_allowed",
			r.Method+" "+r.URL.Path, "")
	}

	s.emit(map[string]any{
		"kind":   "response",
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

// handleHealth answers §3.1. `protocol` here is what lets a mismatched client
// discover the version before sending anything.
func (s *exporterServer) handleHealth(w http.ResponseWriter) int {
	return s.respond(w, http.StatusOK, map[string]any{
		"protocol":  exporterProtocol,
		"cli":       s.version,
		"project":   s.project,
		"transport": "file",
	})
}

// handleVerbs answers §3.3: the catalog Lua supplied, unchanged.
func (s *exporterServer) handleVerbs(w http.ResponseWriter) int {
	return s.respond(w, http.StatusOK, map[string]any{
		"protocol": exporterProtocol,
		"verbs":    s.verbs,
	})
}

// handleStatus answers §3.2.
//
// It only reads: the stale count comes from exporterStaleCount, never from the
// sweep. A GET that deletes mail is precisely the bug this endpoint had, and it
// ate fire-and-forget commands before the panel could poll them.
func (s *exporterServer) handleStatus(w http.ResponseWriter) int {
	p := newExporterPaths(s.root)

	plugin := map[string]any{"connected": false}
	activeDocument := ""
	if hb, err := readJSONFileMap(p.heartbeat); err != nil {
		plugin["error"] = "no plugin heartbeat"
	} else {
		age := exporterHeartbeatAge(hb)
		plugin["connected"] = age < exporterHeartbeatFresh
		plugin["plugin"] = hb["plugin"]
		plugin["photoshop"] = hb["photoshop"]
		plugin["heartbeat_age_s"] = exporterReportableAge(age)
		activeDocument, _ = hb["activeDocument"].(string)
	}

	out, _ := exporterFiles(p.outbox, ".json")
	in, _ := exporterFiles(p.inbox, ".result.json")

	return s.respond(w, http.StatusOK, map[string]any{
		"protocol":  exporterProtocol,
		"transport": "file",
		"project": map[string]any{
			"root":            s.project,
			"book":            s.book,
			"active_document": activeDocument,
		},
		"plugin": plugin,
		"queue": map[string]any{
			"outbox":    len(out),
			"inbox":     len(in),
			"stale":     exporterStaleCount(p, out),
			"completed": s.completedCount(),
		},
		"photoshop": map[string]any{
			"running": s.psProcess != "" && appRunning(s.psProcess),
		},
	})
}

func (s *exporterServer) completedCount() int {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.completed
}

func readJSONFileMap(path string) (map[string]any, error) {
	var m map[string]any
	if err := readJSONFile(path, &m); err != nil {
		return nil, err
	}
	return m, nil
}

func (s *exporterServer) handleEnqueue(w http.ResponseWriter, r *http.Request) int {
	r.Body = http.MaxBytesReader(w, r.Body, exporterMaxBody)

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

	id, _ := body["id"].(string)
	if id == "" {
		id = newCommandID()
	} else if !exporterIDPattern.MatchString(id) {
		// The id is both a file name and a URL segment, so it may not contain a
		// separator or a dot segment: `..` would escape the mailbox.
		return s.respondErr(w, http.StatusBadRequest, "bad_request",
			"id may contain only letters, digits, dot, underscore and hyphen", "")
	}
	if s.claimID(id) {
		return s.respondErr(w, http.StatusBadRequest, "bad_request",
			"id "+id+" was already used", "ids are single-use")
	}

	p := newExporterPaths(s.root)

	// Fail fast *before* writing: a refused command must never be left in the
	// mailbox for a panel that turns up later (PROTOCOL.md §2.4).
	if wait > 0 && !s.panelConnected(p) {
		return s.respondErr(w, http.StatusConflict, "no_plugin",
			"no exporter plugin is connected",
			"open Photoshop and the Kwik Exporter panel (its heartbeat is stale)")
	}

	if err := p.ensure(); err != nil {
		return s.respondErr(w, http.StatusInternalServerError, "io_error", err.Error(), "")
	}

	now := time.Now()
	horizon := time.Duration(wait)*time.Second + exporterResultGrace
	if wait == 0 {
		// Fire-and-forget: the panel may be opened long after this call, so the
		// command needs a real horizon, not "expires immediately".
		horizon = exporterFireAndForgetTTL
	}
	command := map[string]any{
		"protocol":   exporterProtocol,
		"id":         id,
		"verb":       verb,
		"args":       args,
		"enqueuedAt": now.UTC().Format(time.RFC3339),
		"deadline":   now.Add(horizon).UTC().Format(time.RFC3339),
	}
	if err := writeJSONAtomic(p.commandPath(id), command); err != nil {
		return s.respondErr(w, http.StatusInternalServerError, "io_error", err.Error(), "")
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

	result, err := exporterAwait(p, id, verb, now, time.Duration(wait)*time.Second)
	if err != nil {
		return s.respondErr(w, http.StatusInternalServerError, "io_error", err.Error(), "")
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
	s.bumpCompleted()
	s.emit(map[string]any{
		"kind": "answered",
		"id":   id,
		"verb": verb,
		"ok":   result["ok"],
	})
	return s.respond(w, http.StatusOK, result)
}

// claimID records an id as used, reporting whether it had been used before.
func (s *exporterServer) claimID(id string) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.used[id] {
		return true
	}
	s.used[id] = true
	return false
}

func (s *exporterServer) bumpCompleted() {
	s.mu.Lock()
	s.completed++
	s.mu.Unlock()
}

func (s *exporterServer) handleResult(w http.ResponseWriter, id string) int {
	if id == "" || !exporterIDPattern.MatchString(id) {
		return s.respondErr(w, http.StatusBadRequest, "bad_request", "result requires a valid id", "")
	}
	p := newExporterPaths(s.root)
	result, found, err := exporterClaimResult(p, id)
	if err != nil {
		return s.respondErr(w, http.StatusInternalServerError, "io_error", err.Error(), "")
	}
	if !found {
		return s.respondErr(w, http.StatusNotFound, "unknown_id",
			"no stored result for "+id, "results are reaped once read")
	}
	_ = os.Remove(p.commandPath(id))
	s.bumpCompleted()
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
