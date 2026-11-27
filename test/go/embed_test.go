package gotest

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"

	kwik "github.com/Kwik-Dev/kwik5-CLI"
	"github.com/Kwik-Dev/kwik5-CLI/host"

	lua "github.com/yuin/gopher-lua"
)

// newLuaState builds a state with the real host table and the embedded Lua
// modules preloaded, so tests see exactly what the CLI sees.
func newLuaState(t *testing.T, args ...string) *lua.LState {
	t.Helper()
	return newLuaStateWithVersion(t, "test", args...)
}

// newLuaStateWithVersion is the same state with a chosen CLI version, for the
// checks that compare it — `requires.cli` cannot be exercised by a version the
// comparison cannot read.
func newLuaStateWithVersion(t *testing.T, version string, args ...string) *lua.LState {
	t.Helper()
	L := lua.NewState()
	t.Cleanup(L.Close)

	host.Register(L, host.Options{Version: version, Args: args, Resources: kwik.ShareFS})
	if err := kwik.PreloadLua(L, ""); err != nil {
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
		-- Saved with a stale version on purpose: save() is the one place that
		-- stamps the shape, so a caller cannot write a file a later CLI has to
		-- guess about (docs/ci-and-deploy.md §9.6.3).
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
	// Everything the caller set round-trips, and the version comes back as the
	// one this CLI writes — v1 in, v2 out.
	if got := lua.LVAsString(L.Get(-1)); got != "T|v1|a,b|2" {
		t.Errorf("round trip = %q, want %q", got, "T|v1|a,b|2")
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

// TestRequireProjectCwdHint covers ISSUES #11: the resolved root must not be
// interpolated into the hint when it is the current directory, because
// `kwik new .` is not a usable command.
func TestRequireProjectCwdHint(t *testing.T) {
	L := newLuaState(t)

	err := L.DoString(`
		local project = require("lib.project")
		local ok, err = pcall(function() project.require_project(".") end)
		if ok then return "skip" end
		return tostring(err.hint)
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	got := lua.LVAsString(L.Get(-1))
	if got == "skip" {
		t.Skip("the test working directory is a kwik project")
	}
	if want := "create one with: kwik new <name>"; got != want {
		t.Errorf("hint = %q, want %q", got, want)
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
		// `doctor` is covered by TestDoctorOfflineSkipsTheReleaseCheck: its exit
		// code depends on what the host has installed, so it cannot be a fixed
		// constant here.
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

// TestDoctorOfflineSkipsTheReleaseCheck covers `doctor --offline`: the release
// lookup must be skipped and said to be skipped. It asserts the machine-readable
// document rather than the exit code, because doctor's exit status depends on
// what the host has installed — a CI runner has no Solar2D Simulator, so it
// exits 2 there while a developer machine with everything installed exits 0.
// Pinning the exit code made this test fail on CI for no real reason.
func TestDoctorOfflineSkipsTheReleaseCheck(t *testing.T) {
	// A scratch directory keeps the project check environment-independent: it is
	// always "not a kwik project", which is a warn, never a failure.
	code, out := runCLI(t, "doctor", t.TempDir(), "--offline", "--json")

	var report struct {
		OK       bool `json:"ok"`
		Failures int  `json:"failures"`
		Checks   []struct {
			Name    string `json:"name"`
			Status  string `json:"status"`
			Message string `json:"message"`
			Offline bool   `json:"offline"`
		} `json:"checks"`
	}
	if err := json.Unmarshal([]byte(out), &report); err != nil {
		t.Fatalf("doctor --json is not JSON: %v (%q)", err, out)
	}

	// The exit code must agree with the document, and a skipped network check
	// must never read as a network failure (exit 4).
	if code != 0 && code != 2 {
		t.Fatalf("exit code = %d, want 0 (healthy) or 2 (a check failed)", code)
	}
	if report.OK != (code == 0) {
		t.Errorf("ok = %v, but exit code = %d", report.OK, code)
	}
	if (report.Failures > 0) != (code == 2) {
		t.Errorf("failures = %d, but exit code = %d", report.Failures, code)
	}

	release := -1
	for i := range report.Checks {
		if report.Checks[i].Name == "channels" {
			release = i
		}
	}
	if release < 0 {
		t.Fatalf("doctor reported no release check (%q)", out)
	}
	check := report.Checks[release]
	if !check.Offline {
		t.Errorf("release check is not marked offline: %+v", check)
	}
	if !strings.Contains(check.Message, "--offline") {
		t.Errorf("release message = %q, want it to mention --offline", check.Message)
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

// TestEditorSkinMapping pins the script's -scale to skin mapping (SPEC.md §8.1).
func TestEditorSkinMapping(t *testing.T) {
	cases := []struct {
		scale string
		skin  string
	}{
		{"1x", "KwikEditorLandscape"},
		{"1", "KwikEditorLandscape"},
		{"2x", "KwikEditorLandscape2x"},
		{"2", "KwikEditorLandscape2x"},
	}

	for _, c := range cases {
		t.Run(c.scale, func(t *testing.T) {
			L := newLuaState(t)
			err := L.DoString(`
				local editor = require("lib.editor")
				local skin, err = editor.skin_for_scale(` + luaString(c.scale) + `)
				if skin == nil then return "error: " .. tostring(err) end
				local n = editor.scale_number(` + luaString(c.scale) + `)
				return skin .. "|" .. tostring(n)
			`)
			if err != nil {
				t.Fatalf("lua error: %v", err)
			}
			want := c.skin + "|" + strings.TrimSuffix(c.scale, "x")
			if got := lua.LVAsString(L.Get(-1)); got != want {
				t.Errorf("got %q, want %q", got, want)
			}
		})
	}
}

func TestEditorRejectsInvalidScale(t *testing.T) {
	L := newLuaState(t)
	err := L.DoString(`
		local editor = require("lib.editor")
		local skin, err = editor.skin_for_scale("3x")
		if skin ~= nil then return "expected no skin" end
		if type(err) ~= "string" then return "expected an error string" end
		return "ok"
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got != "ok" {
		t.Errorf("invalid scale: %s", got)
	}
}

// TestEditorSetScale covers the sed replacement the script performs: the first
// `scale = N` is patched, the surrounding formatting is preserved, and a second
// call with the same value is a no-op.
func TestEditorSetScale(t *testing.T) {
	// Mirrors the template's Solar2D/main.lua, indentation included.
	original := "local env = require(\"env\")\nenv.props = {\n    name = env.book,\n    scale      = 1,\n    editor = true,\n}\n"

	dir := t.TempDir()
	mustWriteLua(t, filepath.Join(dir, "Solar2D", "main.lua"), original)

	L := newLuaState(t)
	err := L.DoString(`
		local editor = require("lib.editor")
		local root = ` + luaString(dir) + `

		local before = editor.current_scale(root)
		local first = editor.set_scale(root, 2)
		local second = editor.set_scale(root, 2)
		local after = editor.current_scale(root)
		local body = kwik.fs.read(editor.main_lua(root))

		return table.concat({
			tostring(before), tostring(first), tostring(second), tostring(after),
			tostring(body:find("scale      = 2,", 1, true) ~= nil),
			tostring(body:find("editor = true,", 1, true) ~= nil),
		}, "|")
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}

	// current 1, changed, then a no-op, now 2, formatting preserved, rest intact.
	want := "1|true|false|2|true|true"
	if got := lua.LVAsString(L.Get(-1)); got != want {
		t.Errorf("got %q, want %q", got, want)
	}
}

// TestEditorSetScalePatchesOnlyTheFirstMatch matches the script's
// `sed '1,/scale = N/s/.../'`: only the first occurrence changes.
func TestEditorSetScalePatchesOnlyTheFirstMatch(t *testing.T) {
	original := "scale = 1\n...\nscale = 1\n"
	dir := t.TempDir()
	mustWriteLua(t, filepath.Join(dir, "Solar2D", "main.lua"), original)

	L := newLuaState(t)
	err := L.DoString(`
		local editor = require("lib.editor")
		local root = ` + luaString(dir) + `
		editor.set_scale(root, 2)
		return kwik.fs.read(editor.main_lua(root))
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got != "scale = 2\n...\nscale = 1\n" {
		t.Errorf("got %q, want only the first occurrence patched", got)
	}
}

// TestEditorSetScaleWithoutAssignmentFails: launching at an unknown scale would
// be worse than failing, so this is an error rather than a silent no-op.
func TestEditorSetScaleWithoutAssignmentFails(t *testing.T) {
	dir := t.TempDir()
	mustWriteLua(t, filepath.Join(dir, "Solar2D", "main.lua"), "env.props = {}\n")

	L := newLuaState(t)
	err := L.DoString(`
		local editor = require("lib.editor")
		local changed, err = editor.set_scale(` + luaString(dir) + `, 2)
		if changed ~= nil then return "expected nil, got " .. tostring(changed) end
		if type(err) ~= "string" then return "expected an error string" end
		if editor.current_scale(` + luaString(dir) + `) ~= nil then return "expected no current scale" end
		return "ok"
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got != "ok" {
		t.Errorf("missing assignment: %s", got)
	}
}

// TestEditorSetHTTPServer covers `kwik run --http-server` (SPEC §8, Q30): the
// first `httpServer = false` becomes true, a later copy is left alone, and a
// second call is a no-op. The two blocks differ so "which one changed" is
// asserted, not just "exactly one changed".
func TestEditorSetHTTPServer(t *testing.T) {
	original := "env.props = {\n    httpServer = false,\n    scale      = 1,\n}\nenv.props = {\n    httpServer = false,\n    scale      = 2,\n}\n"
	dir := t.TempDir()
	mustWriteLua(t, filepath.Join(dir, "Solar2D", "main.lua"), original)

	L := newLuaState(t)
	err := L.DoString(`
		local editor = require("lib.editor")
		local root = ` + luaString(dir) + `

		local first = editor.set_http_server(root, true)
		local second = editor.set_http_server(root, true)
		local body = kwik.fs.read(editor.main_lua(root))

		return table.concat({
			tostring(first), tostring(second),
			tostring(select(2, body:gsub("httpServer = true", ""))),
			tostring(select(2, body:gsub("httpServer = false", ""))),
			tostring(body:find("scale      = 2,", 1, true) ~= nil),
		}, "|")
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}

	// changed, then a no-op, exactly one true, the second still false, and the
	// second block's own field untouched.
	want := "true|false|1|1|true"
	if got := lua.LVAsString(L.Get(-1)); got != want {
		t.Errorf("got %q, want %q", got, want)
	}
}

// TestEditorSetHTTPServerWithoutAssignmentFails mirrors set_scale: a main.lua
// the flag cannot patch is an error, not a silent no-op.
func TestEditorSetHTTPServerWithoutAssignmentFails(t *testing.T) {
	dir := t.TempDir()
	mustWriteLua(t, filepath.Join(dir, "Solar2D", "main.lua"), "env.props = {}\n")

	L := newLuaState(t)
	err := L.DoString(`
		local editor = require("lib.editor")
		local changed, err = editor.set_http_server(` + luaString(dir) + `, true)
		if changed ~= nil then return "expected nil, got " .. tostring(changed) end
		if type(err) ~= "string" then return "expected an error string" end
		return "ok"
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got != "ok" {
		t.Errorf("missing assignment: %s", got)
	}
}

// TestTemplateMergeMissing is the core of `--force` (docs/ISSUES.md #2): a merge may
// only add what is missing, and must never overwrite or delete what is already
// in the target.
func TestTemplateMergeMissing(t *testing.T) {
	src := t.TempDir()
	dst := t.TempDir()

	// Template checkout, including a .git that must never be copied.
	mustWriteLua(t, filepath.Join(src, "README.md"), "template readme")
	mustWriteLua(t, filepath.Join(src, "Solar2D", "main.lua"), "template main")
	mustWriteLua(t, filepath.Join(src, "img", "logo.png"), "template image")
	mustWriteLua(t, filepath.Join(src, ".git", "HEAD"), "ref: refs/heads/develop")

	// The user's directory, with a same-named file and a same-named directory.
	mustWriteLua(t, filepath.Join(dst, "README.md"), "my readme")
	mustWriteLua(t, filepath.Join(dst, "img", "mine.png"), "my image")

	L := newLuaState(t)
	err := L.DoString(`
		local template = require("lib.template")
		local added, kept = template.merge_missing(` + luaString(src) + `, ` + luaString(dst) + `)
		return table.concat({
			table.concat(added, ","),
			table.concat(kept, ","),
			kwik.fs.read(` + luaString(filepath.Join(dst, "README.md")) + `),
			kwik.fs.read(` + luaString(filepath.Join(dst, "Solar2D", "main.lua")) + `),
			kwik.fs.read(` + luaString(filepath.Join(dst, "img", "mine.png")) + `),
			tostring(kwik.fs.is_file(` + luaString(filepath.Join(dst, "img", "logo.png")) + `)),
			tostring(kwik.fs.exists(` + luaString(filepath.Join(dst, ".git")) + `)),
		}, "|")
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}

	// fs.list is sorted, so: src has .git, README.md, Solar2D, img; dst keeps
	// README.md and img (untouched) and gains Solar2D only. The template's
	// img/logo.png is NOT copied into the user's img/, and .git never lands.
	want := "Solar2D|README.md,img|my readme|template main|my image|false|false"
	if got := lua.LVAsString(L.Get(-1)); got != want {
		t.Errorf("got  %q\nwant %q", got, want)
	}
}

func TestTemplateMergeIntoEmptyDirAddsEverything(t *testing.T) {
	src := t.TempDir()
	dst := t.TempDir()
	mustWriteLua(t, filepath.Join(src, "a.txt"), "a")
	mustWriteLua(t, filepath.Join(src, "nested", "b.txt"), "b")

	L := newLuaState(t)
	err := L.DoString(`
		local template = require("lib.template")
		local added, kept = template.merge_missing(` + luaString(src) + `, ` + luaString(dst) + `)
		return #added .. "|" .. #kept .. "|" .. kwik.fs.read(` + luaString(filepath.Join(dst, "nested", "b.txt")) + `)
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got != "2|0|b" {
		t.Errorf("got %q, want %q", got, "2|0|b")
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
	if err := kwik.PreloadLua(L, dir); err != nil {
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
		if err := kwik.PreloadLua(L, dir); err == nil {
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
