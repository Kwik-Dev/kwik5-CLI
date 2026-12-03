package gotest

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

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
