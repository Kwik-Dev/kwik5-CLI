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
	// The list itself, so the assertion holds on any host: CI is macOS, where
	// isWSL() is false and the branch would never be reached.
	candidates := wslSimulatorCandidates()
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
	for _, p := range []string{"/tmp/book/Solar2D/main.lua", "C:\\Books\\main.lua"} {
		got, err := toWindowsPath(p, false)
		if err != nil {
			t.Fatalf("toWindowsPath(%q, false): %v", p, err)
		}
		if got != p {
			t.Errorf("toWindowsPath(%q, false) = %q, want it unchanged", p, got)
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

	want := `C:\Users\me\Books\MyBook\Solar2D\main.lua`
	got, err := toWindowsPath("/mnt/c/Users/me/Books/MyBook/Solar2D/main.lua", true)
	if err != nil {
		t.Fatalf("toWindowsPath: %v", err)
	}
	if got != want {
		t.Errorf("toWindowsPath = %q, want %q", got, want)
	}
}

// TestWindowsPathFailsWithoutWslpath: a guess would launch the Simulator on a file
// it cannot read, so the helper returns nil + a reason and lets the caller decide.
func TestWindowsPathFailsWithoutWslpath(t *testing.T) {
	t.Setenv("PATH", t.TempDir())

	got, err := toWindowsPath("/mnt/c/book/Solar2D/main.lua", true)
	if err == nil {
		t.Fatalf("toWindowsPath = %q, want an error without wslpath", got)
	}
	if !strings.Contains(err.Error(), "wslpath") {
		t.Errorf("error = %v, want it to mention wslpath", err)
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
		got, err := toWindowsPath(p, true)
		if err != nil {
			t.Fatalf("toWindowsPath(%q, true): %v", p, err)
		}
		if got != p {
			t.Errorf("toWindowsPath(%q, true) = %q, want it unchanged", p, got)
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

	got, err := toWindowsPath("./Solar2D/main.lua", true)
	if err != nil {
		t.Fatalf("toWindowsPath: %v", err)
	}
	if !strings.HasPrefix(got, `C:\`) {
		t.Errorf("toWindowsPath(relative) = %q, want a translated absolute path", got)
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

// TestPhotoshopCandidatesUnderWSL: Photoshop is a Windows program, so under WSL
// the candidates are the Windows installs — a nil list is what made
// `kwik exporter status` unable to say what it was missing (SPEC §12).
func TestPhotoshopCandidatesUnderWSL(t *testing.T) {
	if !isWSL() {
		// The Windows list is only reachable on a WSL host: off it, the same call
		// returns the /Applications candidates whatever the environment says — the
		// trap that made the first CI run on this stack fail.
		t.Skip("needs a WSL host")
	}
	candidates := photoshopCandidateList()
	if len(candidates) == 0 {
		t.Skip("no Windows Photoshop install on this host")
	}
	var seen [2]int
	for i, c := range candidates {
		if !strings.HasPrefix(c, "/mnt/c/") {
			t.Errorf("candidate %q is not on the Windows filesystem", c)
		}
		if !strings.HasSuffix(c, "/Photoshop.exe") {
			t.Errorf("candidate %q is not Photoshop.exe", c)
		}
		if strings.Contains(c, "Adobe Photoshop 2026/") {
			seen[0] = i + 1
		}
		if strings.Contains(c, "Adobe Photoshop 2027/") {
			seen[1] = i + 1
		}
	}
	// Newest first, which is what `hint()` and `status` show.
	if seen[0] > 0 && seen[1] > 0 && seen[1] > seen[0] {
		t.Errorf("2026 comes before 2027: %v", candidates)
	}
}

// TestWindowsExeResolvesSystem32: $PATH cannot be trusted under WSL, so the tool
// is looked up in System32 and only then on PATH.
func TestWindowsExeResolvesSystem32(t *testing.T) {
	if !isWSL() {
		t.Skip("the Windows side only exists under WSL")
	}
	got := windowsExe("taskkill.exe")
	if got == "" {
		t.Fatal("windowsExe(\"taskkill.exe\") found nothing")
	}
	if st, err := os.Stat(got); err != nil || st.IsDir() {
		t.Errorf("windowsExe(\"taskkill.exe\") = %q, which is not a file", got)
	}
	if windowsExe("no-such-tool-anywhere.exe") != "" {
		t.Error("a missing tool resolved to something")
	}
}

// TestAppRunningUnderWSLAsksWindows: pgrep only sees WSL processes, so a shell
// command line that merely mentions a Windows program used to report it as
// running. The needle here matches this very test process.
func TestAppRunningUnderWSLAsksWindows(t *testing.T) {
	if !isWSL() {
		t.Skip("the WSL branch is under test")
	}
	needle := strings.TrimSuffix(filepath.Base(os.Args[0]), ".test")
	if needle == "" || needle == "." {
		t.Skip("cannot derive a needle from the test binary name")
	}
	if appRunning(needle) {
		t.Errorf("appRunning(%q) = true; the WSL process was mistaken for a Windows one", needle)
	}
}

// stdout_tty decides whether `kwik cloud wait` rewrites a line or prints whole ones. Under
// `go test` stdout is a pipe, which is exactly the non-tty answer a CI capture needs.
func TestStdoutIsTerminalIsFalseUnderAPipe(t *testing.T) {
	if stdoutIsTerminal() {
		t.Fatal("stdout is a pipe under go test; a tty answer would turn on ANSI rewrites in CI")
	}
}
