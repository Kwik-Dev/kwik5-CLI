package gotest

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"

	lua "github.com/yuin/gopher-lua"
)

// This file is the REX.3c/REX.3a contract at the library and command level
// (SPEC.md §30): what the probes report, which installs may be executed, and the
// exact block the root case prints instead.

// ---------------------------------------------------------------------------
// fixtures
// ---------------------------------------------------------------------------

// toolchainStub is one tool as the injected probes see it.
type toolchainStub struct {
	version  string
	theora   bool
	packages map[string]bool // module -> importable
	exit     int
}

// probeFixture runs lib.toolchain.probe against a fixture and returns the
// decoded entries keyed by id. The probes are injected, so the result is decided
// by the fixture and not by the machine running the tests.
func probeFixture(t *testing.T, platform string, tools map[string]toolchainStub) map[string]map[string]any {
	t.Helper()

	entries := make([]string, 0, len(tools))
	for name, stub := range tools {
		packages := make([]string, 0, len(stub.packages))
		for module, importable := range stub.packages {
			if importable {
				packages = append(packages, fmt.Sprintf("[%q] = true", module))
			}
		}
		// %v on a Go bool prints true/false, which is Lua's spelling too
		entries = append(entries, fmt.Sprintf(`["%s"] = {version = %q, theora = %v, exit = %d, packages = {%s}}`,
			name, stub.version, stub.theora, stub.exit, strings.Join(packages, ", ")))
	}

	L := newLuaState(t)
	src := fmt.Sprintf(`
		local env = { platform = %q, tools = { %s } }
		env.run = function(cmd)
			local prog = tostring(cmd):match("^(%%S+)")
			local stub = env.tools[(prog:match("([^/]+)$"))]
			if not stub then return 127, "", "not found" end
			if stub.exit ~= 0 then return stub.exit, "", "boom" end
			if cmd:match(" %%-%%-version$") then
				local base = prog:match("([^/]+)$")
				if base == "python3" then return 0, "Python " .. stub.version .. "\n", "" end
				return 0, base .. " version " .. stub.version .. "\n", ""
			end
			if cmd:match(" %%-encoders$") then
				if stub.theora then return 0, " V....D libtheora\n", "" end
				return 0, " V....D libx264\n", ""
			end
			local module = cmd:match('%%-c "import ([%%w_]+)"')
			if module then
				if stub.packages[module] then return 0, "", "" end
				return 1, "", "ModuleNotFoundError"
			end
			return 0, "", ""
		end
		env.which = function(name)
			if env.tools[name] then return "/stub/bin/" .. name end
			return nil
		end
		return kwik.json_encode(require("lib.toolchain").probe({
			platform = env.platform, run = env.run, which = env.which,
			venv = "/nonexistent/kwik-venv",
		}))`, platform, strings.Join(entries, ", "))

	if err := L.DoString(src); err != nil {
		t.Fatalf("lua error: %v", err)
	}
	var decoded []map[string]any
	if err := json.Unmarshal([]byte(lua.LVAsString(L.Get(-1))), &decoded); err != nil {
		t.Fatalf("decode probe: %v", err)
	}
	out := map[string]map[string]any{}
	for _, entry := range decoded {
		id, _ := entry["id"].(string)
		out[id] = entry
	}
	return out
}

// stubBinDir puts `scripts` on PATH (plus a `sh` passthrough, so the shell the
// CLI uses still works) and returns the directory.
func stubBinDir(t *testing.T, scripts map[string]string) string {
	t.Helper()
	if scripts == nil {
		scripts = map[string]string{}
	}
	dir := t.TempDir()
	scripts["sh"] = "#!/bin/sh\nexec /bin/sh \"$@\"\n"
	for name, body := range scripts {
		if err := os.WriteFile(filepath.Join(dir, name), []byte(body), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	t.Setenv("PATH", dir)
	return dir
}

// recordScript is a stub binary that records its argv into `path` and exits `code`.
func recordScript(path string, code int) string {
	return fmt.Sprintf("#!/bin/sh\nfor a in \"$@\"; do printf '%%s\\n' \"$a\"; done > '%s'\nexit %d\n", path, code)
}

// runCLIAll is runCLI, but every printed line is kept (runCLI keeps only the
// last one) and the CLI's own progress output is left alone. `setup` prints a
// multi-line block, so the shape matters.
func runCLIAll(t *testing.T, args ...string) (int, string) {
	t.Helper()
	L := newLuaState(t, args...)
	err := L.DoString(`
		local cli = require("cli")
		local out = {}
		OUT = out
		print = function(...)
			local parts = {}
			for i = 1, select("#", ...) do parts[#parts + 1] = tostring(select(i, ...)) end
			out[#out + 1] = table.concat(parts, "\t")
		end
		return cli.main(kwik.args())
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	code := int(lua.LVAsNumber(L.Get(-1)))

	lines := ""
	if v := L.GetGlobal("OUT"); v != lua.LNil {
		if tbl, ok := v.(*lua.LTable); ok {
			var parts []string
			tbl.ForEach(func(_, value lua.LValue) {
				parts = append(parts, lua.LVAsString(value))
			})
			lines = strings.Join(parts, "\n")
		}
	}
	return code, lines
}

// ---------------------------------------------------------------------------
// the catalog
// ---------------------------------------------------------------------------

// TestToolchainCatalog pins the four tools, their order and the venv path
// (SPEC.md §30.2). Doctor prints them in this order and setup asks about them in
// this order; a reordering silently reorders the questions a user sees.
func TestToolchainCatalog(t *testing.T) {
	L := newLuaState(t)
	if err := L.DoString(`
		local tc = require("lib.toolchain")
		local ids = {}
		for _, entry in ipairs(tc.TOOLS) do ids[#ids + 1] = entry.id end
		return kwik.json_encode({ ids = ids, venv = tc.VENV })
	`); err != nil {
		t.Fatalf("lua error: %v", err)
	}
	var got struct {
		IDs  []string `json:"ids"`
		Venv string   `json:"venv"`
	}
	if err := json.Unmarshal([]byte(lua.LVAsString(L.Get(-1))), &got); err != nil {
		t.Fatalf("decode catalog: %v", err)
	}
	want := []string{"ffmpeg", "ffprobe", "python3", "iconutil"}
	if strings.Join(got.IDs, ",") != strings.Join(want, ",") {
		t.Errorf("tools = %v, want %v", got.IDs, want)
	}
	if got.Venv != ".kwik/venv" {
		t.Errorf("venv = %q, want the documented ~/.kwik/venv", got.Venv)
	}
}

// ---------------------------------------------------------------------------
// the probes
// ---------------------------------------------------------------------------

// TestToolchainProbesFFmpegTheora is RVC.3b: `ffmpeg -encoders` decides `ogv`, so
// an ffmpeg without libtheora is not ✓ — it is "wrong", with the reason.
func TestToolchainProbesFFmpegTheora(t *testing.T) {
	with := probeFixture(t, "darwin", map[string]toolchainStub{
		"ffmpeg": {version: "7.0.2", theora: true},
	})
	if with["ffmpeg"]["status"] != "ok" {
		t.Errorf("ffmpeg with theora: status = %v, want ok", with["ffmpeg"]["status"])
	}
	if with["ffmpeg"]["theora"] != true {
		t.Errorf("ffmpeg with theora: theora = %v, want true", with["ffmpeg"]["theora"])
	}

	without := probeFixture(t, "darwin", map[string]toolchainStub{
		"ffmpeg": {version: "7.0.2", theora: false},
	})
	if without["ffmpeg"]["status"] != "wrong" {
		t.Errorf("ffmpeg without theora: status = %v, want wrong (not ok)", without["ffmpeg"]["status"])
	}
	if without["ffmpeg"]["reason"] != "no-theora" {
		t.Errorf("reason = %v, want no-theora", without["ffmpeg"]["reason"])
	}

	absent := probeFixture(t, "darwin", nil)
	for _, id := range []string{"ffmpeg", "ffprobe", "python3"} {
		if absent[id]["status"] != "missing" {
			t.Errorf("%s: status = %v, want missing", id, absent[id]["status"])
		}
	}
}

// TestToolchainProbesPythonPackages — a python3 that cannot import the packages
// is reported as wrong, naming the ones that are missing, never as ✓.
func TestToolchainProbesPythonPackages(t *testing.T) {
	full := probeFixture(t, "darwin", map[string]toolchainStub{
		"python3": {version: "3.12.4", packages: map[string]bool{
			"psd_tools": true, "PIL": true, "yaml": true, "numpy": true,
		}},
	})
	if full["python3"]["status"] != "ok" {
		t.Fatalf("python3 with packages: status = %v, want ok", full["python3"]["status"])
	}
	if full["python3"]["source"] != "path" {
		t.Errorf("source = %v, want path (the fixture has no venv)", full["python3"]["source"])
	}
	if full["python3"]["version"] != "3.12.4" {
		t.Errorf("version = %v, want 3.12.4", full["python3"]["version"])
	}

	partial := probeFixture(t, "darwin", map[string]toolchainStub{
		"python3": {version: "3.12.4", packages: map[string]bool{"PIL": true, "numpy": true}},
	})
	if partial["python3"]["status"] != "wrong" {
		t.Errorf("status = %v, want wrong", partial["python3"]["status"])
	}
	missing, _ := partial["python3"]["missing_packages"].([]any)
	if len(missing) != 2 || missing[0] != "psd-tools" || missing[1] != "pyyaml" {
		t.Errorf("missing_packages = %v, want [psd-tools pyyaml]", missing)
	}
}

// TestToolchainIconutilIsDarwinOnly pins REX.3c's "on macOS only": elsewhere
// there is no iconutil question to ask.
func TestToolchainIconutilIsDarwinOnly(t *testing.T) {
	if got := probeFixture(t, "darwin", nil); got["iconutil"] == nil {
		t.Error("darwin: iconutil missing from the probe")
	}
	for _, platform := range []string{"linux", "windows"} {
		if got := probeFixture(t, platform, nil); got["iconutil"] != nil {
			t.Errorf("%s: iconutil should not be probed", platform)
		}
	}
}

// ---------------------------------------------------------------------------
// the install plans: executable only where no privileges are needed
// ---------------------------------------------------------------------------

type installPlan struct {
	Kind    string `json:"kind"`
	Reason  string `json:"reason"`
	Command string `json:"command"`
	// an empty Lua table encodes as {} rather than [], so the shape is checked
	Steps any `json:"steps"`
}

// stepsOf returns the plan's steps; an object (an empty table) means none.
func (p installPlan) stepsOf() []string {
	if list, ok := p.Steps.([]any); ok {
		out := make([]string, 0, len(list))
		for _, item := range list {
			out = append(out, fmt.Sprint(item))
		}
		return out
	}
	return nil
}

func planFor(t *testing.T, id, platform string, available ...string) installPlan {
	t.Helper()
	names := make([]string, 0, len(available))
	for _, name := range available {
		names = append(names, fmt.Sprintf("[%q] = true", name))
	}
	L := newLuaState(t)
	src := fmt.Sprintf(`
		local available = { %s }
		local plan = require("lib.toolchain").install(%q, %q, {
			python = "python3",
			venv = "/tmp/venv",
			which = function(name) if available[name] then return "/stub/bin/" .. name end return nil end,
		})
		return kwik.json_encode(plan)`, strings.Join(names, ", "), id, platform)
	if err := L.DoString(src); err != nil {
		t.Fatalf("lua error: %v", err)
	}
	var plan installPlan
	if err := json.Unmarshal([]byte(lua.LVAsString(L.Get(-1))), &plan); err != nil {
		t.Fatalf("decode plan: %v", err)
	}
	return plan
}

// TestToolchainInstallPlans is REX.3a: an install is executable only where it
// needs no privileges. Homebrew and winget are exec; apt, dnf and pacman are
// print-only and carry the documented command.
func TestToolchainInstallPlans(t *testing.T) {
	cases := []struct {
		name     string
		platform string
		which    []string
		wantKind string
		wantCmd  string
	}{
		{"macOS with Homebrew", "darwin", []string{"brew"}, "exec", "brew install ffmpeg-full"},
		{"macOS without Homebrew", "darwin", nil, "print", "brew install ffmpeg-full"},
		{"Windows with winget", "windows", []string{"winget"}, "exec", "winget install Gyan.FFmpeg"},
		{"Windows without winget", "windows", nil, "print", "winget install Gyan.FFmpeg"},
		{"Debian", "linux", []string{"apt-get"}, "print", "sudo apt install ffmpeg"},
		{"Fedora", "linux", []string{"dnf"}, "print", "sudo dnf install ffmpeg"},
		{"Arch", "linux", []string{"pacman"}, "print", "sudo pacman -S ffmpeg"},
	}

	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			plan := planFor(t, "ffmpeg", c.platform, c.which...)
			if plan.Kind != c.wantKind {
				t.Errorf("kind = %q, want %q", plan.Kind, c.wantKind)
			}
			if plan.Command != c.wantCmd {
				t.Errorf("command = %q, want %q", plan.Command, c.wantCmd)
			}
			steps := plan.stepsOf()
			if c.wantKind == "print" && len(steps) != 0 {
				t.Errorf("print-only plan has steps: %v", steps)
			}
			if c.wantKind == "exec" && len(steps) == 0 {
				t.Error("exec plan has no steps")
			}
		})
	}
}

// TestToolchainRootBlockIsTheDocumentedBlock pins the exact text the root case
// prints and stops at (REX.3c): the block that is printed is the block we test.
func TestToolchainRootBlockIsTheDocumentedBlock(t *testing.T) {
	L := newLuaState(t)
	if err := L.DoString(`
		local tc = require("lib.toolchain")
		local entry = {
			id = "ffmpeg", label = "ffmpeg", status = "missing", reason = "missing",
			need = "` + "`kwik record` and `ogv` output need it" + `", platform = "linux",
		}
		local plan = tc.install("ffmpeg", "linux", {
			which = function(name) if name == "apt-get" then return "/usr/bin/apt-get" end return nil end,
		})
		return tc.block(entry, plan)
	`); err != nil {
		t.Fatalf("lua error: %v", err)
	}
	want := strings.Join([]string{
		"ffmpeg is not installed, and installing it here needs root.",
		"Run this, then `kwik doctor` will see it:",
		"",
		"    sudo apt install ffmpeg",
	}, "\n")
	if got := lua.LVAsString(L.Get(-1)); got != want {
		t.Errorf("block =\n%s\n\nwant\n%s", got, want)
	}
}

// TestToolchainMenuNeverOffersARootInstall — a print-only tool's menu has two
// entries, and neither of them runs anything (REX.3a: no menu entry escalates).
func TestToolchainMenuNeverOffersARootInstall(t *testing.T) {
	L := newLuaState(t)
	if err := L.DoString(`
		local tc = require("lib.toolchain")
		local entry = {
			id = "ffmpeg", label = "ffmpeg", status = "missing", reason = "missing",
			need = "` + "`kwik record` and `ogv` output need it" + `", platform = "linux",
			skip = "skip — record and ogv stay unavailable; everything else works",
		}
		local plan = tc.install("ffmpeg", "linux", {
			which = function(name) if name == "apt-get" then return "/usr/bin/apt-get" end return nil end,
		})
		local text, default = tc.menu(entry, plan)
		return kwik.json_encode({ text = text, default = default })
	`); err != nil {
		t.Fatalf("lua error: %v", err)
	}
	var got struct {
		Text    string `json:"text"`
		Default int    `json:"default"`
	}
	if err := json.Unmarshal([]byte(lua.LVAsString(L.Get(-1))), &got); err != nil {
		t.Fatalf("decode menu: %v", err)
	}
	if strings.Contains(got.Text, "install it now") {
		t.Errorf("the root case offers to install:\n%s", got.Text)
	}
	if got.Default != 2 {
		t.Errorf("default = %d, want 2 (skip) when nothing can be installed", got.Default)
	}
	if !strings.Contains(got.Text, "print the command, I'll run it") {
		t.Errorf("menu has no print entry:\n%s", got.Text)
	}
	if !strings.Contains(got.Text, "skip — record and ogv stay unavailable; everything else works") {
		t.Errorf("menu has no skip promise:\n%s", got.Text)
	}
}

// TestToolchainVenvCommand pins the Python install: the venv, never the system
// interpreter, as one pasteable line.
func TestToolchainVenvCommand(t *testing.T) {
	plan := planFor(t, "python3", "darwin", "brew")
	want := "python3 -m venv ~/.kwik/venv && ~/.kwik/venv/bin/pip install psd-tools pillow pyyaml numpy"
	if plan.Command != want {
		t.Errorf("command = %q, want %q", plan.Command, want)
	}
	if plan.Kind != "exec" {
		t.Errorf("kind = %q, want exec (a venv needs no privileges)", plan.Kind)
	}
	steps := plan.stepsOf()
	if len(steps) != 3 {
		t.Fatalf("steps = %v, want venv + pip upgrade + pip install", steps)
	}
	for _, step := range steps {
		if strings.Contains(step, "sudo") {
			t.Errorf("venv step needs privileges: %q", step)
		}
		if strings.Contains(step, "--user") {
			t.Errorf("venv step falls back to the system interpreter: %q", step)
		}
	}
}

// ---------------------------------------------------------------------------
// the command
// ---------------------------------------------------------------------------

// TestSetupPrintInstallPrintsTheBlock: `--print-install` writes the block and
// runs nothing (REX.3c: the printed block is the tested one), and ffprobe's
// block is not printed twice because ffmpeg provides it.
func TestSetupPrintInstallPrintsTheBlock(t *testing.T) {
	stubBinDir(t, map[string]string{"apt-get": "#!/bin/sh\nexit 0\n"})
	t.Setenv("KWIK_TEST_TOOLCHAIN_PLATFORM", "linux")

	code, out := runCLIAll(t, "setup", "--print-install")
	if code != 0 {
		t.Fatalf("exit = %d, want 0", code)
	}
	if !strings.Contains(out, "    sudo apt install ffmpeg") {
		t.Errorf("the apt block is missing:\n%s", out)
	}
	if !strings.Contains(out, "ffmpeg is not installed, and installing it here needs root.") {
		t.Errorf("the root wording is missing:\n%s", out)
	}
	if n := strings.Count(out, "sudo apt install ffmpeg"); n != 1 {
		t.Errorf("the ffmpeg block printed %d times, want 1 (ffprobe comes with it)", n)
	}
}

// TestSetupOnLinuxWithInstallNeverRunsRoot — `--tools=install` where every
// install needs root prints the block, runs nothing, and exits 1 (the same
// contract `setup --docker` has, REX.3a).
func TestSetupOnLinuxWithInstallNeverRunsRoot(t *testing.T) {
	marker := filepath.Join(t.TempDir(), "ran.txt")
	stubBinDir(t, map[string]string{
		"apt-get": fmt.Sprintf("#!/bin/sh\necho ran > '%s'\nexit 0\n", marker),
	})
	t.Setenv("KWIK_TEST_TOOLCHAIN_PLATFORM", "linux")

	code, out := runCLIAll(t, "setup", "--tools=install")
	if code != 1 {
		t.Fatalf("exit = %d, want 1 (nothing can be installed without root)", code)
	}
	if !strings.Contains(out, "sudo apt install ffmpeg") {
		t.Errorf("the block was not printed:\n%s", out)
	}
	if _, err := os.Stat(marker); err == nil {
		t.Error("setup ran a root-needing command")
	}
}

// TestSetupInstallRunsWhatNeedsNoPrivileges: with Homebrew present and the other
// tools already installed, `--tools=install` runs brew and exits 0.
func TestSetupInstallRunsWhatNeedsNoPrivileges(t *testing.T) {
	argvFile := filepath.Join(t.TempDir(), "argv.txt")
	stubBinDir(t, map[string]string{
		"brew": recordScript(argvFile, 0),
		// a python3 whose four packages are importable, so it is not asked about
		"python3":  "#!/bin/sh\ncase \"$1\" in --version) echo 'Python 3.12.4' ;; esac\nexit 0\n",
		"iconutil": "#!/bin/sh\nexit 0\n",
	})
	t.Setenv("KWIK_TEST_TOOLCHAIN_PLATFORM", "darwin")

	code, out := runCLIAll(t, "setup", "--tools=install")
	if code != 0 {
		t.Fatalf("exit = %d, want 0 (%s)", code, out)
	}
	data, err := os.ReadFile(argvFile)
	if err != nil {
		t.Fatalf("brew was not run: %v", err)
	}
	if got, want := strings.Fields(string(data)), []string{"install", "ffmpeg-full"}; strings.Join(got, " ") != strings.Join(want, " ") {
		t.Errorf("brew argv = %v, want %v", got, want)
	}
}

// TestSetupInstallFailureIsExit8: a failed install step is exit 8, and it says
// which step failed and why.
func TestSetupInstallFailureIsExit8(t *testing.T) {
	stubBinDir(t, map[string]string{
		"brew": "#!/bin/sh\necho 'Error: no such formula' >&2\nexit 1\n",
	})
	t.Setenv("KWIK_TEST_TOOLCHAIN_PLATFORM", "darwin")

	code, out := runCLIAll(t, "setup", "--tools=install", "--json")
	if code != 8 {
		t.Fatalf("exit = %d, want 8", code)
	}
	var got struct {
		Tools []struct {
			ID      string `json:"id"`
			Action  string `json:"action"`
			Command string `json:"command"`
		} `json:"tools"`
		Failed int `json:"failed"`
	}
	if err := json.Unmarshal([]byte(out), &got); err != nil {
		t.Fatalf("setup --json is not JSON: %v (%q)", err, out)
	}
	if got.Failed != 1 {
		t.Errorf("failed = %d, want 1", got.Failed)
	}
	if len(got.Tools) != 1 || got.Tools[0].Action != "failed" {
		t.Errorf("tools = %+v, want one failed tool", got.Tools)
	}
	if got.Tools[0].Command != "brew install ffmpeg-full" {
		t.Errorf("command = %q, want the step that failed", got.Tools[0].Command)
	}
}

// TestSetupSkipKeepsEverythingElseWorking: `--tools=skip` installs nothing and
// says what degrades — a missing tool is skippable (REX.3c's asymmetry).
func TestSetupSkipKeepsEverythingElseWorking(t *testing.T) {
	marker := filepath.Join(t.TempDir(), "ran.txt")
	stubBinDir(t, map[string]string{"brew": recordScript(marker, 0)})
	t.Setenv("KWIK_TEST_TOOLCHAIN_PLATFORM", "darwin")

	code, out := runCLIAll(t, "setup", "--tools=skip", "--json")
	if code != 0 {
		t.Fatalf("exit = %d, want 0", code)
	}
	var got struct {
		Tools []struct {
			ID     string `json:"id"`
			Action string `json:"action"`
		} `json:"tools"`
		Skipped int `json:"skipped"`
	}
	if err := json.Unmarshal([]byte(out), &got); err != nil {
		t.Fatalf("setup --json is not JSON: %v (%q)", err, out)
	}
	for _, tool := range got.Tools {
		if tool.Action != "skipped" {
			t.Errorf("%s action = %q, want skipped", tool.ID, tool.Action)
		}
	}
	if got.Skipped == 0 {
		t.Error("skipped count is 0")
	}
	if _, err := os.Stat(marker); err == nil {
		t.Error("--tools=skip ran an installer")
	}
}

// TestSetupNoDownloadsMeansSkip: KWIK_NO_DOWNLOADS=1 installs nothing, even when
// the flag asked for an install.
func TestSetupNoDownloadsMeansSkip(t *testing.T) {
	marker := filepath.Join(t.TempDir(), "ran.txt")
	stubBinDir(t, map[string]string{"brew": recordScript(marker, 0)})
	t.Setenv("KWIK_TEST_TOOLCHAIN_PLATFORM", "darwin")
	t.Setenv("KWIK_NO_DOWNLOADS", "1")

	if code, _ := runCLIAll(t, "setup", "--tools=install"); code != 0 {
		t.Fatalf("exit = %d, want 0 (skip)", code)
	}
	if _, err := os.Stat(marker); err == nil {
		t.Error("KWIK_NO_DOWNLOADS=1 ran an installer")
	}
}

// TestSetupRejectsContradictoryFlags — a bad --tools is a usage error (1), and
// `--print-install` may not be combined with an install request.
func TestSetupRejectsContradictoryFlags(t *testing.T) {
	stubBinDir(t, nil)
	if code, _ := runCLIAll(t, "setup", "--tools=bogus"); code != 1 {
		t.Errorf("exit = %d, want 1", code)
	}
	if code, _ := runCLIAll(t, "setup", "--print-install", "--tools=install"); code != 1 {
		t.Errorf("conflicting flags: exit = %d, want 1", code)
	}
}

// TestSetupJSONCarriesTheDecisions: `--json` is the machine-readable contract,
// and stdout stays a single document.
func TestSetupJSONCarriesTheDecisions(t *testing.T) {
	stubBinDir(t, nil)
	t.Setenv("KWIK_TEST_TOOLCHAIN_PLATFORM", "linux")

	code, out := runCLIAll(t, "setup", "--tools=print", "--json")
	if code != 0 {
		t.Fatalf("exit = %d, want 0", code)
	}
	var got struct {
		Mode  string `json:"mode"`
		Venv  string `json:"venv"`
		Tools []struct {
			ID     string `json:"id"`
			Status string `json:"status"`
			Action string `json:"action"`
			Block  string `json:"block"`
		} `json:"tools"`
		Printed int `json:"printed"`
	}
	if err := json.Unmarshal([]byte(out), &got); err != nil {
		t.Fatalf("setup --json is not JSON: %v (%q)", err, out)
	}
	if got.Mode != "print" {
		t.Errorf("mode = %q, want print", got.Mode)
	}
	if !strings.HasSuffix(got.Venv, "/.kwik/venv") {
		t.Errorf("venv = %q, want it to end in /.kwik/venv", got.Venv)
	}
	byID := map[string]string{}
	for _, tool := range got.Tools {
		byID[tool.ID] = tool.Action
		if tool.Action == "printed" && !strings.Contains(tool.Block, "Run this, then `kwik doctor` will see it:") {
			t.Errorf("%s: printed block is not the documented one: %q", tool.ID, tool.Block)
		}
	}
	if byID["ffmpeg"] != "printed" {
		t.Errorf("ffmpeg action = %q, want printed", byID["ffmpeg"])
	}
	if got.Printed == 0 {
		t.Error("printed count is 0")
	}
}

// TestDoctorReportsTheToolchain is D14/RVC.3b at the doctor level: the toolchain
// travels in `doctor --json`, and a theora-less ffmpeg is a warn that says why,
// never a ✓.
func TestDoctorReportsTheToolchain(t *testing.T) {
	dir := t.TempDir()
	script := `#!/bin/sh
case "$1" in
  --version) echo "ffmpeg version 7.0.2" ;;
  -encoders) echo " V....D libx264  H.264" ;;
esac
exit 0
`
	if err := os.WriteFile(filepath.Join(dir, "ffmpeg"), []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	// the stub shadows any real ffmpeg; everything else keeps the host's PATH
	t.Setenv("PATH", dir+string(os.PathListSeparator)+os.Getenv("PATH"))

	code, out := runCLI(t, "doctor", t.TempDir(), "--offline", "--json")
	if code != 0 && code != 2 {
		t.Fatalf("exit = %d, want 0 or 2", code)
	}

	var got struct {
		Checks []struct {
			Name    string `json:"name"`
			Status  string `json:"status"`
			Message string `json:"message"`
		} `json:"checks"`
		Tools []struct {
			ID     string `json:"id"`
			Status string `json:"status"`
			Reason string `json:"reason"`
		} `json:"tools"`
	}
	if err := json.Unmarshal([]byte(out), &got); err != nil {
		t.Fatalf("doctor --json is not JSON: %v (%q)", err, out)
	}

	byID := map[string]struct{ status, reason string }{}
	for _, tool := range got.Tools {
		byID[tool.ID] = struct{ status, reason string }{tool.Status, tool.Reason}
	}
	for _, id := range []string{"ffmpeg", "ffprobe", "python3"} {
		if _, ok := byID[id]; !ok {
			t.Errorf("doctor --json has no %q tool entry", id)
		}
	}
	if runtime.GOOS == "darwin" {
		if _, ok := byID["iconutil"]; !ok {
			t.Error("doctor --json has no iconutil entry on darwin")
		}
	}
	if byID["ffmpeg"].status != "wrong" || byID["ffmpeg"].reason != "no-theora" {
		t.Errorf("ffmpeg = %+v, want wrong/no-theora", byID["ffmpeg"])
	}

	// the human-facing check row agrees, and names the missing encoder
	var row string
	for _, check := range got.Checks {
		if check.Name == "ffmpeg" {
			row = check.Status + ": " + check.Message
		}
	}
	if row == "" {
		t.Fatalf("doctor reported no ffmpeg check (%q)", out)
	}
	if !strings.HasPrefix(row, "warn:") || !strings.Contains(row, "no theora encoder") {
		t.Errorf("ffmpeg check = %q, want a warn naming the missing encoder", row)
	}
}
