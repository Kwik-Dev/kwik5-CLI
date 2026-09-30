package host

import (
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"testing"
	"time"

	lua "github.com/yuin/gopher-lua"
)

// newTestState builds a Lua state with the real `kwik` table registered, so
// these tests exercise the exact contract the Lua CLI depends on.
func newTestState(t *testing.T, args ...string) *lua.LState {
	t.Helper()
	L := lua.NewState()
	t.Cleanup(L.Close)
	Register(L, Options{Version: "test", Args: args})
	return L
}

func skipOnWindows(t *testing.T) {
	t.Helper()
	if runtime.GOOS == "windows" {
		t.Skip("these cases use POSIX shell syntax; Windows support is v2 (SPEC.md §12)")
	}
}

// TestExecCapturesExitCodeAndStdout: a non-zero exit is a result, not an error,
// because the Lua side decides what a failure means (SPEC.md §13).
func TestExecCapturesExitCodeAndStdout(t *testing.T) {
	skipOnWindows(t)
	L := newTestState(t)

	if err := L.DoString(`
		local r, err = kwik.exec("printf hello; exit 3")
		if err ~= nil then return "unexpected error: " .. tostring(err) end
		return string.format("%d|%s", r.code, r.stdout)
	`); err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got != "3|hello" {
		t.Errorf("got %q, want %q", got, "3|hello")
	}
}

// TestExecMissingCommandIsAnExitCode rather than a Go-level failure.
func TestExecMissingCommandIsAnExitCode(t *testing.T) {
	skipOnWindows(t)
	L := newTestState(t)

	if err := L.DoString(`
		local r, err = kwik.exec("kwik-no-such-command-zzz")
		if err ~= nil then return "unexpected error: " .. tostring(err) end
		return tostring(r.code)
	`); err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got != "127" {
		t.Errorf("exit code = %q, want 127", got)
	}
}

func TestExecCwd(t *testing.T) {
	skipOnWindows(t)
	dir := t.TempDir()
	L := newTestState(t)

	if err := L.DoString(`
		local r = kwik.exec("pwd", { cwd = ` + strconv.Quote(dir) + ` })
		return r.stdout
	`); err != nil {
		t.Fatalf("lua error: %v", err)
	}

	got := strings.TrimSpace(lua.LVAsString(L.Get(-1)))
	// t.TempDir() on macOS is under /var, which resolves to /private/var.
	wantResolved, err := filepath.EvalSymlinks(dir)
	if err != nil {
		t.Fatalf("EvalSymlinks: %v", err)
	}
	gotResolved, err := filepath.EvalSymlinks(got)
	if err != nil {
		t.Fatalf("EvalSymlinks(%q): %v", got, err)
	}
	if gotResolved != wantResolved {
		t.Errorf("cwd = %q, want %q", gotResolved, wantResolved)
	}
}

// TestExecEnvOverridesInherited pins the precedence: opts.env wins over the
// parent environment, which is what lets callers override a variable.
func TestExecEnvOverridesInherited(t *testing.T) {
	skipOnWindows(t)
	t.Setenv("KWIK_TEST_OVERRIDE", "outer")
	L := newTestState(t)

	if err := L.DoString(`
		local r = kwik.exec('printf %s "$KWIK_TEST_OVERRIDE"', { env = { KWIK_TEST_OVERRIDE = "inner" } })
		return r.stdout
	`); err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got != "inner" {
		t.Errorf("env override = %q, want %q", got, "inner")
	}
}

func TestExecInheritsEnvironment(t *testing.T) {
	skipOnWindows(t)
	t.Setenv("KWIK_TEST_INHERIT", "inherited")
	L := newTestState(t)

	if err := L.DoString(`
		local r = kwik.exec('printf %s "$KWIK_TEST_INHERIT"')
		return r.stdout
	`); err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got != "inherited" {
		t.Errorf("inherited env = %q, want %q", got, "inherited")
	}
}

// TestExecStreamReturnsCode: `kwik run` and the installer rely on this; output
// is inherited by the terminal, so it cannot be captured here.
func TestExecStreamReturnsCode(t *testing.T) {
	skipOnWindows(t)
	L := newTestState(t)

	if err := L.DoString(`
		local code, err = kwik.exec_stream("true")
		if err ~= nil then return "unexpected error: " .. tostring(err) end
		return tostring(code)
	`); err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got != "0" {
		t.Errorf("code = %q, want 0", got)
	}
}

// TestSpawnDoesNotWait: launching the Simulator must return immediately.
func TestSpawnDoesNotWait(t *testing.T) {
	skipOnWindows(t)
	L := newTestState(t)

	if err := L.DoString(`
		local pid, err = kwik.spawn("sleep 30")
		if err ~= nil then return "unexpected error: " .. tostring(err) end
		return tostring(pid)
	`); err != nil {
		t.Fatalf("lua error: %v", err)
	}

	pid := lua.LVAsString(L.Get(-1))
	if n, err := strconv.Atoi(pid); err != nil || n <= 0 {
		t.Fatalf("pid = %q, want a positive number", pid)
	}
	t.Cleanup(func() {
		if p, err := os.FindProcess(atoiOrZero(pid)); err == nil {
			_ = p.Kill()
		}
	})
}

// TestSpawnWritesLog is the regression for docs/ISSUES.md #6: a detached process's
// output is only recoverable through opts.log, which is what makes `kwik run`
// usable from an agent.
func TestSpawnWritesLog(t *testing.T) {
	skipOnWindows(t)
	dir := t.TempDir()
	logPath := filepath.Join(dir, "nested", "simulator.log")
	L := newTestState(t)

	script := `
		local pid, err = kwik.spawn("printf 'sim stdout\n'; printf 'sim stderr\n' >&2", { log = ` + luaQuote(logPath) + ` })
		if err ~= nil then return "unexpected error: " .. tostring(err) end
		return tostring(pid)
	`
	if err := L.DoString(script); err != nil {
		t.Fatalf("lua error: %v", err)
	}

	// The child is detached, so poll briefly for its output to land.
	var content string
	for i := 0; i < 100; i++ {
		data, err := os.ReadFile(logPath)
		if err == nil && strings.Contains(string(data), "sim stderr") {
			content = string(data)
			break
		}
		time.Sleep(20 * time.Millisecond)
	}

	if !strings.Contains(content, "sim stdout") {
		t.Errorf("log is missing stdout, got %q", content)
	}
	if !strings.Contains(content, "sim stderr") {
		t.Errorf("log is missing stderr, got %q", content)
	}
}

// TestSpawnLogIsTruncated: the log path is fixed, so each run starts clean
// rather than accumulating output from previous runs.
func TestSpawnLogIsTruncated(t *testing.T) {
	skipOnWindows(t)
	dir := t.TempDir()
	logPath := filepath.Join(dir, "simulator.log")
	if err := os.WriteFile(logPath, []byte("previous run\n"), 0o644); err != nil {
		t.Fatalf("seed log: %v", err)
	}

	L := newTestState(t)
	script := `
		local pid = kwik.spawn("printf 'new run\n'", { log = ` + luaQuote(logPath) + ` })
		return tostring(pid)
	`
	if err := L.DoString(script); err != nil {
		t.Fatalf("lua error: %v", err)
	}

	var content string
	for i := 0; i < 100; i++ {
		data, err := os.ReadFile(logPath)
		if err == nil && strings.Contains(string(data), "new run") {
			content = string(data)
			break
		}
		time.Sleep(20 * time.Millisecond)
	}
	if strings.Contains(content, "previous run") {
		t.Errorf("log was appended to instead of truncated: %q", content)
	}
}

// TestExecStreamTeesLog: --follow shows output and records it at the same time.
func TestExecStreamTeesLog(t *testing.T) {
	skipOnWindows(t)
	dir := t.TempDir()
	logPath := filepath.Join(dir, "follow.log")
	L := newTestState(t)

	script := `
		local code, err = kwik.exec_stream("printf 'followed\n'", { log = ` + luaQuote(logPath) + ` })
		if err ~= nil then return "unexpected error: " .. tostring(err) end
		return tostring(code)
	`
	if err := L.DoString(script); err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got != "0" {
		t.Errorf("exit code = %q, want 0", got)
	}

	data, err := os.ReadFile(logPath)
	if err != nil {
		t.Fatalf("read log: %v", err)
	}
	if !strings.Contains(string(data), "followed") {
		t.Errorf("log = %q, want it to contain the streamed output", string(data))
	}
}

// TestSpawnRejectsUnwritableLog surfaces a bad log path as an error instead of
// silently losing the output.
func TestSpawnRejectsUnwritableLog(t *testing.T) {
	skipOnWindows(t)
	L := newTestState(t)

	err := L.DoString(`
		local pid, err = kwik.spawn("true", { log = "/dev/null/cannot/log" })
		if pid ~= nil then return "expected no pid" end
		if type(err) ~= "string" then return "expected an error string" end
		return "ok"
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got != "ok" {
		t.Errorf("unwritable log: %s", got)
	}
}

func atoiOrZero(s string) int {
	n, _ := strconv.Atoi(s)
	return n
}

func TestEnvLookup(t *testing.T) {
	t.Setenv("KWIK_TEST_PRESENT", "yes")
	L := newTestState(t)

	if err := L.DoString(`
		local present = kwik.env("KWIK_TEST_PRESENT")
		local absent = kwik.env("KWIK_TEST_DEFINITELY_ABSENT_ZZZ")
		return string.format("%s|%s", tostring(present), tostring(absent))
	`); err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got != "yes|nil" {
		t.Errorf("got %q, want %q", got, "yes|nil")
	}
}

func TestArgsTable(t *testing.T) {
	L := newTestState(t, "new", "MyBook", "--force")

	if err := L.DoString(`return table.concat(kwik.args(), " ") .. "|" .. tostring(#kwik.args())`); err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got != "new MyBook --force|3" {
		t.Errorf("got %q, want %q", got, "new MyBook --force|3")
	}
}

func TestHostVersion(t *testing.T) {
	L := newTestState(t)
	if err := L.DoString(`return kwik.host_version()`); err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got != "test" {
		t.Errorf("version = %q, want test", got)
	}
}
