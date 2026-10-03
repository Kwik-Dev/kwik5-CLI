package gotest

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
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
