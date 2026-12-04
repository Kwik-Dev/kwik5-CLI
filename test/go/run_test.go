package gotest

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	lua "github.com/yuin/gopher-lua"
)

// runProject builds the minimum `kwik run` needs: a manifest, a main.lua with
// the editor/production httpServer pair, and the installed module marker.
func runProject(t *testing.T, mainLua string) string {
	t.Helper()
	root := t.TempDir()

	mustWriteLua(t, filepath.Join(root, ".kwik", "project.json"),
		`{"manifestVersion":1,"project":"Scratch"}`)
	mustWriteLua(t, filepath.Join(root, "Solar2D", "main.lua"), mainLua)
	mustWriteLua(t, filepath.Join(root, "Solar2D", "lua_modules", "kwiksher", "kwik.lua"),
		"return {}\n")
	return root
}

// TestRunHTTPServerPatchesMainLua covers SPEC §8 Q30: `kwik run --http-server`
// sets the editor branch's httpServer to true before launching, so the endpoint
// is reachable without a hand edit. The launch itself is exercised with
// --solar2d /bin/echo (the documented stand-in), so no GUI opens.
func TestRunHTTPServerPatchesMainLua(t *testing.T) {
	root := runProject(t, "env.props = {\n    httpServer = false,\n}\n")

	code, _ := runCLI(t, "run", root, "--solar2d", "/bin/echo", "--http-server")
	if code != 0 {
		t.Fatalf("exit code = %d, want 0", code)
	}

	body := readFileString(t, filepath.Join(root, "Solar2D", "main.lua"))
	if !strings.Contains(body, "httpServer = true") {
		t.Errorf("main.lua was not patched:\n%s", body)
	}
}

// TestRunHTTPServerWithoutAssignmentIsExit3: a main.lua the flag cannot patch is
// refused, because launching with a silently unreachable endpoint is worse.
func TestRunHTTPServerWithoutAssignmentIsExit3(t *testing.T) {
	root := runProject(t, "env.props = {}\n")

	code, _ := runCLI(t, "run", root, "--solar2d", "/bin/echo", "--http-server")
	if code != 3 {
		t.Fatalf("exit code = %d, want 3", code)
	}
}

// TestRunHTTPServerIsIdempotent: the second run finds httpServer already true
// and must not rewrite the file.
func TestRunHTTPServerIsIdempotent(t *testing.T) {
	root := runProject(t, "env.props = {\n    httpServer = true,\n}\n")
	path := filepath.Join(root, "Solar2D", "main.lua")
	before := readFileString(t, path)

	code, _ := runCLI(t, "run", root, "--solar2d", "/bin/echo", "--http-server")
	if code != 0 {
		t.Fatalf("exit code = %d, want 0", code)
	}
	if after := readFileString(t, path); after != before {
		t.Errorf("main.lua changed on a no-op run:\nbefore:\n%s\nafter:\n%s", before, after)
	}
}

func readFileString(t *testing.T, path string) string {
	t.Helper()
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("read %s: %v", path, err)
	}
	return string(data)
}

// modeProject builds the pair `kwik run --mode` edits: a main.lua whose live
// `env.mode` sits between the two commented-out alternatives the template
// ships, and a config.lua whose `scale` has the same commented alternative.
// Both files are byte-compared after a run, so the fixture mirrors the
// template's indentation exactly.
func modeProject(t *testing.T) string {
	t.Helper()
	root := runProject(t, "local env = require(\"env\")\nenv.mode = \"development\"\n"+
		"-- env.mode = \"production\"\n-- env.mode = \"debug\"\n"+
		"env.props = {\n    scale      = 1,\n}\n")
	mustWriteLua(t, filepath.Join(root, "Solar2D", "config.lua"),
		"application = {\n\tcontent =\n\t{\n\t\tscale = \"adaptive\",\n"+
			"\t\t-- scale = \"letterbox\",\n\t},\n}\n")
	return root
}

// TestRunModePatchesBothFiles covers SPEC §8.2: `kwik run --mode prod` is the
// replacement for toggle_mode.command, which wrote env.mode in main.lua AND the
// content scale in config.lua. Half of it is a book that launches in one mode
// with the other mode's geometry, so both are asserted — including that the
// commented-out alternatives are left alone, since a `grep env.mode =` patch
// would have hit them first.
func TestRunModePatchesBothFiles(t *testing.T) {
	root := modeProject(t)

	code, _ := runCLI(t, "run", root, "--solar2d", "/bin/echo", "--mode", "prod")
	if code != 0 {
		t.Fatalf("exit code = %d, want 0", code)
	}

	main := readFileString(t, filepath.Join(root, "Solar2D", "main.lua"))
	wantMain := "local env = require(\"env\")\nenv.mode = \"production\"\n" +
		"-- env.mode = \"production\"\n-- env.mode = \"debug\"\n" +
		"env.props = {\n    scale      = 1,\n}\n"
	if main != wantMain {
		t.Errorf("main.lua:\n got %q\nwant %q", main, wantMain)
	}

	config := readFileString(t, filepath.Join(root, "Solar2D", "config.lua"))
	if !strings.Contains(config, "\t\tscale = \"letterbox\",") {
		t.Errorf("config.lua scale was not set to letterbox:\n%s", config)
	}
	if strings.Contains(config, "\t\tscale = \"adaptive\",") {
		t.Errorf("config.lua still has adaptive:\n%s", config)
	}
	if !strings.Contains(config, "-- scale = \"letterbox\",") {
		t.Errorf("the commented-out alternative was rewritten:\n%s", config)
	}
}

// TestRunModeIsIdempotent: the second run of the same mode must not rewrite
// either file — `run` is a launch command, and a launch that dirties a tracked
// file for no reason is a launch nobody trusts.
func TestRunModeIsIdempotent(t *testing.T) {
	root := modeProject(t)
	if code, _ := runCLI(t, "run", root, "--solar2d", "/bin/echo", "--mode", "debug"); code != 0 {
		t.Fatalf("first run exit = %d, want 0", code)
	}

	mainPath := filepath.Join(root, "Solar2D", "main.lua")
	configPath := filepath.Join(root, "Solar2D", "config.lua")
	beforeMain, beforeConfig := readFileString(t, mainPath), readFileString(t, configPath)

	code, _ := runCLI(t, "run", root, "--solar2d", "/bin/echo", "--mode", "debug")
	if code != 0 {
		t.Fatalf("second run exit = %d, want 0", code)
	}
	if after := readFileString(t, mainPath); after != beforeMain {
		t.Errorf("main.lua changed on a no-op run:\nbefore %q\nafter  %q", beforeMain, after)
	}
	if after := readFileString(t, configPath); after != beforeConfig {
		t.Errorf("config.lua changed on a no-op run:\nbefore %q\nafter  %q", beforeConfig, after)
	}
}

// TestRunModeAcceptsTheLongName: `prod` is what toggle_mode.command accepted,
// `production` is what env.mode actually contains. Both are the same mode, and
// a reader who types either should not have to learn the other.
func TestRunModeAcceptsTheLongName(t *testing.T) {
	root := modeProject(t)

	if code, _ := runCLI(t, "run", root, "--solar2d", "/bin/echo", "--mode", "production"); code != 0 {
		t.Fatalf("exit code = %d, want 0", code)
	}
	main := readFileString(t, filepath.Join(root, "Solar2D", "main.lua"))
	if !strings.Contains(main, "env.mode = \"production\"\n") {
		t.Errorf("env.mode was not set to production:\n%s", main)
	}
}

// TestRunModeInvalidIsExit1: a typo must fail before anything is written, so
// the project is not left half in a mode nobody named.
func TestRunModeInvalidIsExit1(t *testing.T) {
	root := modeProject(t)
	mainPath := filepath.Join(root, "Solar2D", "main.lua")
	configPath := filepath.Join(root, "Solar2D", "config.lua")
	beforeMain, beforeConfig := readFileString(t, mainPath), readFileString(t, configPath)

	code, _ := runCLI(t, "run", root, "--solar2d", "/bin/echo", "--mode", "staging")
	if code != 1 {
		t.Fatalf("exit code = %d, want 1", code)
	}
	if after := readFileString(t, mainPath); after != beforeMain {
		t.Errorf("main.lua was written by a rejected --mode:\n%s", after)
	}
	if after := readFileString(t, configPath); after != beforeConfig {
		t.Errorf("config.lua was written by a rejected --mode:\n%s", after)
	}
}

// TestRunModeWithoutConfigIsExit3: both files are read and validated before
// either is written, so a project whose config.lua cannot be patched keeps the
// main.lua it had. This is the pairing the old two-sed script did not guarantee.
func TestRunModeWithoutConfigIsExit3(t *testing.T) {
	root := runProject(t, "env.mode = \"development\"\n")
	mainPath := filepath.Join(root, "Solar2D", "main.lua")
	before := readFileString(t, mainPath)

	code, _ := runCLI(t, "run", root, "--solar2d", "/bin/echo", "--mode", "prod")
	if code != 3 {
		t.Fatalf("exit code = %d, want 3", code)
	}
	if after := readFileString(t, mainPath); after != before {
		t.Errorf("main.lua was written although config.lua could not be patched:\n%s", after)
	}
}

// TestRunModeWithoutAssignmentIsExit3 is the mirror: a main.lua with no live
// env.mode is refused, and config.lua is not touched either.
func TestRunModeWithoutAssignmentIsExit3(t *testing.T) {
	root := modeProject(t)
	mustWriteLua(t, filepath.Join(root, "Solar2D", "main.lua"),
		"-- env.mode = \"development\"\nenv.props = {}\n")
	configPath := filepath.Join(root, "Solar2D", "config.lua")
	beforeConfig := readFileString(t, configPath)

	code, _ := runCLI(t, "run", root, "--solar2d", "/bin/echo", "--mode", "prod")
	if code != 3 {
		t.Fatalf("exit code = %d, want 3", code)
	}
	if after := readFileString(t, configPath); after != beforeConfig {
		t.Errorf("config.lua was written although main.lua could not be patched:\n%s", after)
	}
}

// TestEditorSetModeRefusesAmbiguity: two live assignments mean nobody can say
// which one is in force, so the CLI refuses instead of picking the first. The
// old script made the same check (`-ne 1`); this pins it.
func TestEditorSetModeRefusesAmbiguity(t *testing.T) {
	dir := t.TempDir()
	mustWriteLua(t, filepath.Join(dir, "Solar2D", "main.lua"),
		"env.mode = \"development\"\nenv.mode = \"production\"\n")
	mustWriteLua(t, filepath.Join(dir, "Solar2D", "config.lua"), "scale = \"adaptive\"\n")

	L := newLuaState(t)
	err := L.DoString(`
		local editor = require("lib.editor")
		local changed, err = editor.set_mode(` + luaString(dir) + `, "prod")
		if changed ~= nil then return "expected nil, got " .. tostring(changed) end
		if type(err) ~= "string" then return "expected an error string" end
		if kwik.fs.read(` + luaString(dir) + ` .. "/Solar2D/config.lua") ~= "scale = \"adaptive\"\n" then
			return "config.lua was written"
		end
		return "ok"
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got != "ok" {
		t.Errorf("ambiguous assignment: %s", got)
	}
}

// fakeWslpath puts a `wslpath` on PATH that answers with one fixed path, the way
// WSL's own does (`wslpath -w /mnt/c/x` -> `C:\x`), so the Linux CI can exercise
// the WSL branch of `run` without WSL.
func fakeWslpath(t *testing.T, answer string) {
	t.Helper()
	dir := t.TempDir()
	script := "#!/bin/sh\n[ \"$1\" = \"-w\" ] || { echo \"unexpected args: $*\" >&2; exit 1; }\nprintf '%s\\n' '" + answer + "'\n"
	if err := os.WriteFile(filepath.Join(dir, "wslpath"), []byte(script), 0o755); err != nil {
		t.Fatalf("write fake wslpath: %v", err)
	}
	t.Setenv("PATH", dir+string(os.PathListSeparator)+os.Getenv("PATH"))
}

// waitForLog returns the log's contents once the spawned child has written them.
// The launch is detached, so the file exists before its reader does (lib/run).
func waitForLog(t *testing.T, path string) string {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) {
		if data, err := os.ReadFile(path); err == nil && len(data) > 0 {
			return string(data)
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.Fatalf("log %s stayed empty", path)
	return ""
}

// TestRunUnderWSLPassesWindowsFormToTheSimulator pins SPEC §12's Windows split: the
// CLI is the Linux build, the Simulator is a Windows program, so argv follows
// Windows -- `-no-console` with no value, and the project path translated by
// wslpath. /bin/echo prints exactly what it was handed.
func TestRunUnderWSLPassesWindowsFormToTheSimulator(t *testing.T) {
	// An integration test, and honestly one: the WSL branch is reachable only
	// where the host really is WSL (CI is macOS). The logic underneath — the
	// translation, the console flag — is covered portably by host/platform_test.go
	// through toWindowsPath, which takes the decision as an argument.
	if !inWSL() {
		t.Skip("needs a WSL host: t.Setenv cannot make isWSL() true on macOS")
	}
	root := runProject(t, "env.props = {}\n")

	const windowsPath = `C:\Users\me\Books\Scratch\Solar2D\main.lua`
	fakeWslpath(t, windowsPath)

	logPath := filepath.Join(t.TempDir(), "simulator.log")
	if code, _ := runCLI(t, "run", root, "--solar2d", "/bin/echo", "--log-file", logPath); code != 0 {
		t.Fatalf("exit code = %d, want 0", code)
	}

	got := waitForLog(t, logPath)
	if !strings.Contains(got, windowsPath) {
		t.Errorf("the Simulator was not handed the Windows path; argv: %q", got)
	}
	if strings.Contains(got, "/mnt/c") {
		t.Errorf("a WSL path leaked through to the Windows Simulator: %q", got)
	}
	if strings.Contains(got, "YES") {
		t.Errorf("-no-console carried a value, which the Windows Simulator reads as a project path: %q", got)
	}
	if !strings.Contains(got, "-no-console") {
		t.Errorf("-no-console missing from argv: %q", got)
	}
}

// inWSL mirrors host.isWSL for the tests that assert the *other* branch: this
// suite runs on Linux, macOS and inside WSL, and only the last one has to skip.
func inWSL() bool {
	if os.Getenv("WSL_DISTRO_NAME") != "" || os.Getenv("WSL_INTEROP") != "" {
		return true
	}
	for _, p := range []string{"/proc/sys/kernel/osrelease", "/proc/version"} {
		if b, err := os.ReadFile(p); err == nil && strings.Contains(strings.ToLower(string(b)), "microsoft") {
			return true
		}
	}
	return false
}

// TestRunOffWSLKeepsTheMacOSConsoleForm is the other half: off WSL nothing changes,
// so the flag keeps its macOS spelling.
func TestRunOffWSLKeepsTheMacOSConsoleForm(t *testing.T) {
	if inWSL() {
		t.Skip("running inside WSL; the non-WSL form cannot be produced here")
	}
	root := runProject(t, "env.props = {}\n")

	logPath := filepath.Join(t.TempDir(), "simulator.log")
	if code, _ := runCLI(t, "run", root, "--solar2d", "/bin/echo", "--log-file", logPath); code != 0 {
		t.Fatalf("exit code = %d, want 0", code)
	}
	if got := waitForLog(t, logPath); !strings.Contains(got, "-no-console YES") {
		t.Errorf("argv = %q, want the macOS form -no-console YES", got)
	}
}

// TestRunUnderWSLFailsWhenThePathCannotBeTranslated: a Simulator launched on a path
// it cannot read looks like a broken project, so an untranslatable path is exit 7
// before anything is launched.
func TestRunUnderWSLFailsWhenThePathCannotBeTranslated(t *testing.T) {
	if !inWSL() {
		t.Skip("needs a WSL host: t.Setenv cannot make isWSL() true on macOS")
	}
	root := runProject(t, "env.props = {}\n")
	t.Setenv("PATH", t.TempDir()) // no wslpath anywhere

	logPath := filepath.Join(t.TempDir(), "simulator.log")
	code, _ := runCLI(t, "run", root, "--solar2d", "/bin/echo", "--log-file", logPath)
	if code != 7 {
		t.Fatalf("exit code = %d, want 7", code)
	}
	if data, err := os.ReadFile(logPath); err == nil && len(data) > 0 {
		t.Errorf("the Simulator was launched anyway: %q", data)
	}
}

// TestPhotoshopRunningUnderWSLAsksWindows: the exporter bridge's process check
// used pgrep, which cannot see a Windows program and did see a *WSL* command line
// that mentioned one (SPEC §12/§28).
func TestPhotoshopRunningUnderWSLAsksWindows(t *testing.T) {
	if !inWSL() {
		t.Skip("the WSL branch is under test")
	}
	L := newLuaState(t)
	if err := L.DoString(`
		local photoshop = require("lib.photoshop")
		return tostring(photoshop.running())
	`); err != nil {
		t.Fatalf("lua error: %v", err)
	}
	// Either answer is legitimate (Photoshop may genuinely be open); what must not
	// happen is an error escaping the check.
	if got := lua.LVAsString(L.Get(-1)); got != "true" && got != "false" {
		t.Errorf("photoshop.running() = %q, want a boolean", got)
	}
}

// TestPanelConfigStorageRootUnderWSL: %APPDATA% is a Windows variable, so the
// PluginsStorage tree has to be resolved through the Windows side.
func TestPanelConfigStorageRootUnderWSL(t *testing.T) {
	if !inWSL() {
		t.Skip("the WSL branch is under test")
	}
	L := newLuaState(t)
	if err := L.DoString(`
		local panelconfig = require("lib.panelconfig")
		return tostring(panelconfig.storage_root())
	`); err != nil {
		t.Fatalf("lua error: %v", err)
	}
	got := lua.LVAsString(L.Get(-1))
	if !strings.HasPrefix(got, "/mnt/c/") {
		t.Errorf("storage_root() = %q, want a path under /mnt/c", got)
	}
	if !strings.HasSuffix(got, "/Adobe/UXP/PluginsStorage") {
		t.Errorf("storage_root() = %q, want it to end with the UXP PluginsStorage directory", got)
	}
}

// TestPhotoshopResolveReportsItsSource: the source decides whether a path becomes
// the project's default, so it has to be honest about where it came from.
func TestPhotoshopResolveReportsItsSource(t *testing.T) {
	L := newLuaState(t)
	if err := L.DoString(`
		local photoshop = require("lib.photoshop")
		local path, source = photoshop.resolve("/tmp/explicit-photoshop", nil)
		if path ~= "/tmp/explicit-photoshop" then return "explicit lost: " .. tostring(path) end
		if source ~= "--path" then return "source = " .. tostring(source) end
		return "ok"
	`); err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got != "ok" {
		t.Errorf("%s", got)
	}

	// A remembered path that no longer exists must fall through, not fail.
	L2 := newLuaState(t)
	if err := L2.DoString(`
		local photoshop = require("lib.photoshop")
		local path, source = photoshop.resolve(nil, "/tmp/gone-photoshop")
		if path == "/tmp/gone-photoshop" then return "a stale manifest path was returned" end
		return "ok"
	`); err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L2.Get(-1)); got != "ok" {
		t.Errorf("%s", got)
	}
}

// TestPhotoshopRememberable: only discovery is written back to the manifest —
// the rule --solar2d follows (SPEC §8), which `launch --path` used to break.
func TestPhotoshopRememberable(t *testing.T) {
	L := newLuaState(t)
	if err := L.DoString(`
		local photoshop = require("lib.photoshop")
		local cases = {
			["--path"] = false,
			["KWIK_PHOTOSHOP_PATH"] = false,
			["default"] = true,
			["manifest"] = true,
		}
		for source, want in pairs(cases) do
			if photoshop.rememberable(source) ~= want then
				return source .. " -> " .. tostring(photoshop.rememberable(source))
			end
		end
		return "ok"
	`); err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got != "ok" {
		t.Errorf("%s", got)
	}
}
