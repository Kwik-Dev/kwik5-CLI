package kwik

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/kwiksher/kwik5-CLI/host"

	lua "github.com/yuin/gopher-lua"
)

// newLuaState builds a state with the real host table and the embedded Lua
// modules preloaded, so tests see exactly what the CLI sees.
func newLuaState(t *testing.T, args ...string) *lua.LState {
	t.Helper()
	L := lua.NewState()
	t.Cleanup(L.Close)

	host.Register(L, host.Options{Version: "test", Args: args})
	if err := PreloadLua(L, ""); err != nil {
		t.Fatalf("PreloadLua: %v", err)
	}
	return L
}

// TestArgsParsing drives lib/args.lua through the real entry point and compares
// the encoded parse result. JSON output is used because Go's encoder sorts
// object keys, which makes the expectation deterministic.
func TestArgsParsing(t *testing.T) {
	cases := []struct {
		name string
		argv []string
		want string
	}{
		{
			name: "command and positional",
			argv: []string{"new", "MyBook"},
			want: `{"flags":{},"positional":["new","MyBook"]}`,
		},
		{
			name: "boolean flag",
			argv: []string{"new", "MyBook", "--force"},
			want: `{"flags":{"force":true},"positional":["new","MyBook"]}`,
		},
		{
			name: "flag with separate value",
			argv: []string{"new", "MyBook", "--dir", "/tmp/x"},
			want: `{"flags":{"dir":"/tmp/x"},"positional":["new","MyBook"]}`,
		},
		{
			name: "flag with equals",
			argv: []string{"new", "--dir=/tmp/y", "MyBook"},
			want: `{"flags":{"dir":"/tmp/y"},"positional":["new","MyBook"]}`,
		},
		{
			name: "global flags before the command",
			argv: []string{"--branch", "develop", "update", "."},
			want: `{"flags":{"branch":"develop"},"positional":["update","."]}`,
		},
		{
			name: "short flag",
			argv: []string{"new", "-f"},
			want: `{"flags":{"f":true},"positional":["new"]}`,
		},
		{
			name: "double dash stops flag parsing",
			argv: []string{"--", "new", "--force"},
			want: `{"flags":{},"positional":["new","--force"]}`,
		},
		{
			name: "no arguments",
			argv: []string{},
			// An empty Lua table is indistinguishable from an empty object, so
			// the encoder emits {} rather than [] (see fromLua and
			// host/json_test.go). Harmless here: an empty positional list is
			// only the no-arguments case.
			want: `{"flags":{},"positional":{}}`,
		},
	}

	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			L := newLuaState(t, c.argv...)
			err := L.DoString(`
				local args = require("lib.args")
				return kwik.json_encode(args.parse(kwik.args()))
			`)
			if err != nil {
				t.Fatalf("lua error: %v", err)
			}
			if got := lua.LVAsString(L.Get(-1)); got != c.want {
				t.Errorf("got  %s\nwant %s", got, c.want)
			}
		})
	}
}

// TestArgsValueDefaults covers the accessors commands actually use.
func TestArgsValueDefaults(t *testing.T) {
	L := newLuaState(t, "new", "MyBook", "--branch", "develop", "--force")

	err := L.DoString(`
		local args = require("lib.args")
		local ctx = args.parse(kwik.args())
		return table.concat({
			args.value(ctx, "branch", "main"),
			args.value(ctx, "missing", "fallback"),
			tostring(args.bool(ctx, "force")),
			tostring(args.bool(ctx, "offline")),
			-- a boolean flag has no value, so the default must win
			args.value(ctx, "force", "default-wins"),
		}, "|")
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	want := "develop|fallback|true|false|default-wins"
	if got := lua.LVAsString(L.Get(-1)); got != want {
		t.Errorf("got %q, want %q", got, want)
	}
}

// TestProjectManifestRoundTrip exercises lib/project against the real
// filesystem host functions.
func TestProjectManifestRoundTrip(t *testing.T) {
	dir := t.TempDir()
	L := newLuaState(t)

	err := L.DoString(`
		local project = require("lib.project")
		local root = ` + luaString(dir) + `
		local manifest = {
			manifestVersion = 1,
			project = "T",
			plugin = { tag = "v1" },
			files = { "a", "b" },
		}
		project.save(root, manifest)

		local back = project.load(root)
		if back == nil then return "load returned nil" end
		return table.concat({
			back.project,
			back.plugin.tag,
			table.concat(back.files, ","),
			string.format("%d", back.manifestVersion),
		}, "|")
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got != "T|v1|a,b|1" {
		t.Errorf("round trip = %q, want %q", got, "T|v1|a,b|1")
	}

	// The manifest must live at <root>/.kwik/project.json (SPEC.md §11).
	if got := filepath.Join(dir, ".kwik", "project.json"); !fileExists(got) {
		t.Errorf("manifest not written to %s", got)
	}
}

// TestRequireProjectFailureContract pins exit code 9 and the structured error
// shape that cli.lua turns into stderr output (SPEC.md §13).
func TestRequireProjectFailureContract(t *testing.T) {
	empty := t.TempDir()
	L := newLuaState(t)

	err := L.DoString(`
		local project = require("lib.project")
		local ok, err = pcall(function()
			project.require_project(` + luaString(empty) + `)
		end)
		if ok then return "no error raised" end
		if type(err) ~= "table" then return "error is not a table: " .. type(err) end
		return table.concat({
			tostring(err.kwikError),
			tostring(err.code),
			tostring(err.hint ~= nil),
		}, "|")
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got != "true|9|true" {
		t.Errorf("failure contract = %q, want %q", got, "true|9|true")
	}
}

// TestCLIDispatch covers cli.main for the paths that need no network: version,
// help, an unknown command and a missing project.
func TestCLIDispatch(t *testing.T) {
	cases := []struct {
		name string
		argv []string
		want int
	}{
		{name: "version", argv: []string{"version"}, want: 0},
		{name: "help", argv: []string{"help"}, want: 0},
		{name: "no arguments defaults to version", argv: []string{}, want: 0},
		{name: "unknown command", argv: []string{"nope"}, want: 1},
		{name: "alias resolves", argv: []string{"open"}, want: 9}, // run, but not a project
		{name: "run outside a project", argv: []string{"run"}, want: 9},
		{name: "update outside a project", argv: []string{"update"}, want: 9},
		{name: "new without a name", argv: []string{"new"}, want: 1},
		{name: "doctor skips the network", argv: []string{"doctor", "--offline"}, want: 0},
	}

	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			L := newLuaState(t, c.argv...)

			// Command output is not suppressed: io.stdout is userdata in
			// gopher-lua, so it cannot be patched from Lua. These cases assert
			// exit codes only and print a few harmless lines.
			if err := L.DoString(`
				local cli = require("cli")
				return cli.main(kwik.args())
			`); err != nil {
				t.Fatalf("lua error: %v", err)
			}
			if got := int(lua.LVAsNumber(L.Get(-1))); got != c.want {
				t.Errorf("exit code = %d, want %d", got, c.want)
			}
		})
	}
}

// TestEnsureGitignored keeps `kwik run` from dirtying the tree when it writes a
// log: the entry is added once, and never duplicated (SPEC.md §18.2).
func TestEnsureGitignored(t *testing.T) {
	dir := t.TempDir()
	L := newLuaState(t)

	err := L.DoString(`
		local project = require("lib.project")
		local root = ` + luaString(dir) + `

		-- .gitignore does not exist yet
		local first = project.ensure_gitignored(root, ".kwik/logs/")
		-- already listed: no change reported
		local second = project.ensure_gitignored(root, ".kwik/logs/")
		-- a second entry is appended
		local third = project.ensure_gitignored(root, "other/")

		local data = kwik.fs.read(root .. "/.gitignore")
		-- Plain (non-pattern) search so the entry is counted literally.
		local count, pos = 0, 1
		while true do
			local s, e = data:find(".kwik/logs/", pos, true)
			if not s then break end
			count = count + 1
			pos = e + 1
		end

		return table.concat({
			tostring(first), tostring(second), tostring(third),
			tostring(count),
			tostring(data:sub(-1) == "\n"),
		}, "|")
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}

	// first run writes it, the second is a no-op, the third appends another entry,
	// the log entry appears exactly once, and the file ends with a newline.
	want := "true|false|true|1|true"
	if got := lua.LVAsString(L.Get(-1)); got != want {
		t.Errorf("got %q, want %q", got, want)
	}
}

// TestEnsureGitignoredAppendsToExistingFile does not clobber a populated
// .gitignore (the template ships one).
func TestEnsureGitignoredAppendsToExistingFile(t *testing.T) {
	dir := t.TempDir()
	existing := ".DS_Store\n/Solar2D/lua_modules"
	if err := os.WriteFile(filepath.Join(dir, ".gitignore"), []byte(existing), 0o644); err != nil {
		t.Fatalf("seed: %v", err)
	}

	L := newLuaState(t)
	err := L.DoString(`
		local project = require("lib.project")
		local root = ` + luaString(dir) + `
		project.ensure_gitignored(root, ".kwik/logs/")
		return kwik.fs.read(root .. "/.gitignore")
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	got := lua.LVAsString(L.Get(-1))
	if !strings.HasPrefix(got, existing) {
		t.Errorf("existing content was not preserved: %q", got)
	}
	if !strings.Contains(got, ".kwik/logs/") {
		t.Errorf("entry was not appended: %q", got)
	}
}

// TestLogPathIsFixedAndInProject pins the path an agent is told to read.
func TestLogPathIsFixedAndInProject(t *testing.T) {
	L := newLuaState(t)

	err := L.DoString(`
		local project = require("lib.project")
		return project.log_path("MyBook")
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got != "MyBook/.kwik/logs/simulator.log" {
		t.Errorf("log_path = %q, want MyBook/.kwik/logs/simulator.log", got)
	}
}

// TestSimResolveSkipsStaleManifestPath: a moved or uninstalled Simulator must
// fall through to discovery rather than failing the launch.
func TestSimResolveSkipsStaleManifestPath(t *testing.T) {
	t.Setenv("KWIK_SOLAR2D_PATH", "")
	dir := t.TempDir()
	real := filepath.Join(dir, "real-simulator")
	if err := os.WriteFile(real, []byte("#!/bin/sh\n"), 0o755); err != nil {
		t.Fatalf("seed: %v", err)
	}

	L := newLuaState(t)
	err := L.DoString(`
		local sim = require("lib.sim")
		local stale = ` + luaString(filepath.Join(dir, "gone", "Simulator")) + `

		-- a manifest path that no longer exists is ignored
		local path, source = sim.resolve({ manifest = stale })
		if source == "manifest" then return "used a stale manifest path" end

		-- an explicit flag always wins, without checking the filesystem
		local flagged, fsource = sim.resolve({ flag = "/tmp/whatever", manifest = stale })
		if flagged ~= "/tmp/whatever" or fsource ~= "--solar2d" then
			return "flag was not honoured"
		end

		return "ok"
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got != "ok" {
		t.Errorf("sim.resolve: %s", got)
	}
}

func fileExists(path string) bool {
	_, err := os.Stat(path)
	return err == nil
}

// TestPreloadLuaFromDir covers the --lua-dir development override, which reads
// the scripts from disk instead of the embedded copy.
func TestPreloadLuaFromDir(t *testing.T) {
	dir := t.TempDir()
	mustWriteLua(t, filepath.Join(dir, "probe.lua"), `return { value = "from disk" }`)
	mustWriteLua(t, filepath.Join(dir, "lib", "nested.lua"), `return { value = "nested" }`)

	L := lua.NewState()
	t.Cleanup(L.Close)
	if err := PreloadLua(L, dir); err != nil {
		t.Fatalf("PreloadLua: %v", err)
	}

	if err := L.DoString(`
		local probe = require("probe")
		local nested = require("lib.nested")
		return probe.value .. "|" .. nested.value
	`); err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got != "from disk|nested" {
		t.Errorf("got %q, want %q", got, "from disk|nested")
	}
}

func TestPreloadLuaRejectsBadDir(t *testing.T) {
	missing := filepath.Join(t.TempDir(), "nope")
	file := filepath.Join(t.TempDir(), "a-file")
	mustWriteLua(t, file, `return {}`)

	for _, dir := range []string{missing, file} {
		L := lua.NewState()
		if err := PreloadLua(L, dir); err == nil {
			t.Errorf("PreloadLua(%q) = nil error, want a failure", dir)
		}
		L.Close()
	}
}

func mustWriteLua(t *testing.T, path, content string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatalf("mkdir: %v", err)
	}
	if err := os.WriteFile(path, []byte(content), 0o644); err != nil {
		t.Fatalf("write: %v", err)
	}
}

// luaString renders a Go string as a Lua long-bracket literal.
func luaString(s string) string {
	return "[==[" + s + "]==]"
}
