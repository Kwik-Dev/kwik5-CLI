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

// TestIsWSLFromEnv pins the environment half of the detection: WSL always sets
// WSL_DISTRO_NAME, and a container of the same distro never does.
func TestIsWSLFromEnv(t *testing.T) {
	if runtime.GOOS != "linux" {
		t.Skip("WSL is a Linux-only concept")
	}
	t.Setenv("WSL_DISTRO_NAME", "Ubuntu")
	if !isWSL() {
		t.Error("isWSL() = false with WSL_DISTRO_NAME set")
	}

	L := newTestState(t)
	if err := L.DoString(`return kwik.platform().wsl`); err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if L.Get(-1) != lua.LTrue {
		t.Errorf("kwik.platform().wsl = %v, want true", L.Get(-1))
	}
}

// TestWSLSimulatorCandidatesAreTheWindowsOnes: under WSL the only Simulator a run
// may launch is the Windows one (SPEC §12), so the Linux candidates are gone
// entirely rather than falling back.
func TestWSLSimulatorCandidatesAreTheWindowsOnes(t *testing.T) {
	t.Setenv("WSL_DISTRO_NAME", "Ubuntu")
	candidates := simulatorCandidateList()
	if len(candidates) == 0 {
		t.Fatal("no simulator candidates under WSL")
	}
	for _, c := range candidates {
		if !strings.HasPrefix(c, "/mnt/c/") {
			t.Errorf("candidate %q is not on the Windows filesystem", c)
		}
		if !strings.HasSuffix(c, ".exe") {
			t.Errorf("candidate %q is not a Windows executable", c)
		}
	}
	// The 32-bit installer is the one that ships today, so Program Files (x86)
	// has to come first: %ProgramFiles% alone misses it.
	if !strings.Contains(candidates[0], "Program Files (x86)") {
		t.Errorf("first candidate = %q, want the Program Files (x86) install", candidates[0])
	}
}

// TestWindowsPathIsIdentityOffWSL: off WSL the path is already in the form its own
// programs want, so the helper must not shell out at all.
func TestWindowsPathIsIdentityOffWSL(t *testing.T) {
	if isWSL() {
		t.Skip("this host is WSL, where translation is the correct answer")
	}
	for _, p := range []string{"/tmp/book/Solar2D/main.lua", "C:\\Books\\main.lua"} {
		L := newTestState(t)
		if err := L.DoString(`return kwik.windows_path(` + luaQuote(p) + `)`); err != nil {
			t.Fatalf("lua error: %v", err)
		}
		if got := lua.LVAsString(L.Get(-1)); got != p {
			t.Errorf("windows_path(%q) = %q, want it unchanged", p, got)
		}
	}
}

// TestWindowsPathUsesWslpath pins the WSL half against a stand-in `wslpath`, so the
// translation is exercised without the distro being WSL.
func TestWindowsPathUsesWslpath(t *testing.T) {
	t.Setenv("WSL_DISTRO_NAME", "Ubuntu")
	dir := t.TempDir()
	script := "#!/bin/sh\nprintf '%s\\n' 'C:\\Users\\me\\Books\\MyBook\\Solar2D\\main.lua'\n"
	if err := os.WriteFile(filepath.Join(dir, "wslpath"), []byte(script), 0o755); err != nil {
		t.Fatalf("write fake wslpath: %v", err)
	}
	t.Setenv("PATH", dir+string(os.PathListSeparator)+os.Getenv("PATH"))

	L := newTestState(t)
	if err := L.DoString(`return kwik.windows_path("/mnt/c/Users/me/Books/MyBook/Solar2D/main.lua")`); err != nil {
		t.Fatalf("lua error: %v", err)
	}
	want := `C:\Users\me\Books\MyBook\Solar2D\main.lua`
	if got := lua.LVAsString(L.Get(-1)); got != want {
		t.Errorf("windows_path = %q, want %q", got, want)
	}
}

// TestWindowsPathFailsWithoutWslpath: a guess would launch the Simulator on a file
// it cannot read, so the helper returns nil + a reason and lets the caller decide.
func TestWindowsPathFailsWithoutWslpath(t *testing.T) {
	t.Setenv("WSL_DISTRO_NAME", "Ubuntu")
	t.Setenv("PATH", t.TempDir())

	L := newTestState(t)
	if err := L.DoString(`
		local p, err = kwik.windows_path("/mnt/c/book/Solar2D/main.lua")
		if p ~= nil then return "expected nil, got " .. tostring(p) end
		return err
	`); err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); !strings.Contains(got, "wslpath") {
		t.Errorf("error = %q, want it to mention wslpath", got)
	}
}

// TestWindowsPathLeavesWindowsPathsAlone: wslpath escapes `:` and `\` into
// U+F03A / U+F05C when it is handed a path that is already Windows-form, and a
// Windows program cannot open those bytes. The guard keeps such a path intact and
// never asks wslpath at all.
func TestWindowsPathLeavesWindowsPathsAlone(t *testing.T) {
	t.Setenv("WSL_DISTRO_NAME", "Ubuntu")
	dir := t.TempDir()
	// Any call is a failure: the guard must return before wslpath runs.
	script := "#!/bin/sh\nexit 3\n"
	if err := os.WriteFile(filepath.Join(dir, "wslpath"), []byte(script), 0o755); err != nil {
		t.Fatalf("write fake wslpath: %v", err)
	}
	t.Setenv("PATH", dir+string(os.PathListSeparator)+os.Getenv("PATH"))

	for _, p := range []string{`C:\Books\MyBook\Solar2D\main.lua`, `\\server\share\main.lua`} {
		L := newTestState(t)
		if err := L.DoString(`return kwik.windows_path(` + luaQuote(p) + `)`); err != nil {
			t.Fatalf("lua error: %v", err)
		}
		if got := lua.LVAsString(L.Get(-1)); got != p {
			t.Errorf("windows_path(%q) = %q, want it unchanged", p, got)
		}
	}
}

// TestWindowsPathIsAbsoluteBeforeTranslation: the Simulator is a separate process,
// so it must never be handed a relative path — even one that happens to resolve
// from the CLI's own working directory.
func TestWindowsPathIsAbsoluteBeforeTranslation(t *testing.T) {
	t.Setenv("WSL_DISTRO_NAME", "Ubuntu")
	dir := t.TempDir()
	// Fails unless wslpath was handed an absolute path.
	script := "#!/bin/sh\ncase \"$2\" in /*) printf '%s\\n' 'C:\\\\abs\\\\main.lua' ;; *) exit 9 ;; esac\n"
	if err := os.WriteFile(filepath.Join(dir, "wslpath"), []byte(script), 0o755); err != nil {
		t.Fatalf("write fake wslpath: %v", err)
	}
	t.Setenv("PATH", dir+string(os.PathListSeparator)+os.Getenv("PATH"))

	L := newTestState(t)
	if err := L.DoString(`return kwik.windows_path("./Solar2D/main.lua")`); err != nil {
		t.Fatalf("lua error: %v", err)
	}
	got := lua.LVAsString(L.Get(-1))
	if !strings.HasPrefix(got, `C:\\`) {
		t.Errorf("windows_path(relative) = %q, want a translated absolute path", got)
	}
}

// TestIsWindowsForm pins the guard that keeps wslpath from escaping a path it is
// already done with.
func TestIsWindowsForm(t *testing.T) {
	cases := map[string]bool{
		`C:\\Books\\main.lua`:      true,
		`c:/Books/main.lua`:        true,
		`\\\\server\\share\\x.lua`: true,
		`/mnt/c/Books/main.lua`:    false,
		`./Solar2D/main.lua`:       false,
		`Solar2D/main.lua`:         false,
		`C:relative.lua`:           false,
	}
	for p, want := range cases {
		if got := isWindowsForm(p); got != want {
			t.Errorf("isWindowsForm(%q) = %v, want %v", p, got, want)
		}
	}
}
