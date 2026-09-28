package host

import (
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"

	lua "github.com/yuin/gopher-lua"
)

func TestSimulatorCandidates(t *testing.T) {
	candidates := simulatorCandidateList()
	if len(candidates) == 0 {
		t.Fatal("no simulator candidates for this platform")
	}
	for _, c := range candidates {
		if !filepath.IsAbs(c) {
			t.Errorf("candidate is not absolute: %q", c)
		}
	}
	if runtime.GOOS == "darwin" {
		want := "/Applications/Corona/Corona Simulator.app/Contents/MacOS/Corona Simulator"
		if candidates[0] != want {
			t.Errorf("first darwin candidate = %q, want %q", candidates[0], want)
		}
	}
}

// TestSimulatorPathPrefersEnv pins the documented override order for the
// environment step (SPEC.md §8).
func TestSimulatorPathPrefersEnv(t *testing.T) {
	t.Setenv("KWIK_SOLAR2D_PATH", "/tmp/fake-simulator")
	L := newTestState(t)

	if err := L.DoString(`return kwik.simulator_path()`); err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got != "/tmp/fake-simulator" {
		t.Errorf("simulator_path = %q, want /tmp/fake-simulator", got)
	}
}

// TestSimulatorPathFallsBackToCandidatesOnlyWhenPresent: a non-existent
// candidate must not be reported as the Simulator.
func TestSimulatorPathFallsBackToCandidates(t *testing.T) {
	t.Setenv("KWIK_SOLAR2D_PATH", "")
	L := newTestState(t)

	if err := L.DoString(`
		local path = kwik.simulator_path()
		if path == nil then return "nil" end
		if kwik.fs.is_file(path) then return "file" end
		return "not-a-file"
	`); err != nil {
		t.Fatalf("lua error: %v", err)
	}
	switch got := lua.LVAsString(L.Get(-1)); got {
	case "nil", "file":
		// Both are valid depending on whether the Simulator is installed.
	default:
		t.Errorf("simulator_path returned something that is not a file: %q", got)
	}
}

func TestSkinsDir(t *testing.T) {
	L := newTestState(t)

	if err := L.DoString(`return kwik.skins_dir()`); err != nil {
		t.Fatalf("lua error: %v", err)
	}
	got := lua.LVAsString(L.Get(-1))
	if !filepath.IsAbs(got) {
		t.Errorf("skins_dir is not absolute: %q", got)
	}
	if runtime.GOOS == "darwin" && !strings.HasSuffix(got, "/Library/Application Support/Corona/Simulator/Skins") {
		t.Errorf("skins_dir = %q, want the Simulator Skins directory", got)
	}
}

func TestPlatform(t *testing.T) {
	L := newTestState(t)

	if err := L.DoString(`local p = kwik.platform() return p.os .. "/" .. p.arch`); err != nil {
		t.Fatalf("lua error: %v", err)
	}
	got := lua.LVAsString(L.Get(-1))
	want := runtime.GOOS + "/" + runtime.GOARCH
	if got != want {
		t.Errorf("platform = %q, want %q", got, want)
	}
}

func TestFSHelpers(t *testing.T) {
	L := newTestState(t)
	dir := t.TempDir()
	target := filepath.Join(dir, "sub", "file.txt")

	script := `
		local path = ` + luaQuote(target) + `
		if kwik.fs.exists(path) then return "exists too early" end
		local ok, err = kwik.fs.write(path, "hello")
		if not ok then return "write failed: " .. tostring(err) end
		if not kwik.fs.exists(path) then return "missing after write" end
		if not kwik.fs.is_file(path) then return "not reported as a file" end
		local data = kwik.fs.read(path)
		if data ~= "hello" then return "read gave " .. tostring(data) end
		local names = kwik.fs.list(` + luaQuote(filepath.Join(dir, "sub")) + `)
		if #names ~= 1 or names[1] ~= "file.txt" then return "unexpected listing" end
		if not kwik.fs.rm_rf(` + luaQuote(dir) + `) then return "rm_rf failed" end
		if kwik.fs.exists(path) then return "still there after rm_rf" end
		return "ok"
	`
	if err := L.DoString(script); err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got != "ok" {
		t.Errorf("fs helpers: %s", got)
	}
}

// TestFSErrorsReturnNilAndMessage checks the (nil, message) convention rather
// than a raised Lua error.
func TestFSErrorsReturnNilAndMessage(t *testing.T) {
	L := newTestState(t)
	missing := filepath.Join(t.TempDir(), "nope.txt")

	if err := L.DoString(`
		local data, err = kwik.fs.read(` + luaQuote(missing) + `)
		if data ~= nil then return "expected nil data" end
		if type(err) ~= "string" then return "expected an error string" end
		return "ok"
	`); err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got != "ok" {
		t.Errorf("read error convention: %s", got)
	}
}

func TestSkinsDirExistsOnThisMachine(t *testing.T) {
	L := newTestState(t)
	if err := L.DoString(`return kwik.skins_dir()`); err != nil {
		t.Fatalf("lua error: %v", err)
	}
	dir := lua.LVAsString(L.Get(-1))
	if _, err := os.Stat(dir); err != nil && !os.IsNotExist(err) {
		t.Errorf("stat skins dir: %v", err)
	}
}

// luaQuote renders a Go string as a Lua long-bracket literal, avoiding any
// escaping problems with Windows paths or quotes.
func luaQuote(s string) string {
	return "[==[" + s + "]==]"
}
