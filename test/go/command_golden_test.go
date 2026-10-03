package gotest

import (
	"flag"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// The A.2 extraction (docs/EDITOR.md §5, docs/EDITOR-TESTING.md §3.6) moves the
// data-returning core of `kwik command` into lua/lib/command_ops.lua. The
// refactor is only allowed to preserve behaviour, so this file pins the `--json`
// document of every extracted operation on a self-contained scratch project.
//
// The goldens in testdata/editor/ were captured from the pre-extraction code
// (`go test ./test/go -run TestCommandGolden -update-command-goldens`) and are
// compared byte for byte afterwards. Absolute project paths are normalized to
// <ROOT>/<AGAINST> first, so the scratch directory can move without churning the
// goldens.
var updateCommandGoldens = flag.Bool("update-command-goldens", false,
	"rewrite test/go/testdata/editor/command_*.json from the current `--json` output")

// checkCommandGolden replaces each (from, to) path pair in `out` and compares
// the result with the checked-in golden. With -update-command-goldens it writes
// the golden instead (the capture step of the guardrail).
func checkCommandGolden(t *testing.T, name string, code int, out string, paths ...[2]string) {
	t.Helper()
	if code != 0 {
		t.Fatalf("exit code = %d, want 0", code)
	}
	got := out
	for _, p := range paths {
		got = strings.ReplaceAll(got, p[0], p[1])
	}
	if got == "" {
		t.Fatalf("no --json document on stdout")
	}

	file := filepath.Join(commandGoldenDir(), name)
	if *updateCommandGoldens {
		if err := os.MkdirAll(filepath.Dir(file), 0o755); err != nil {
			t.Fatalf("mkdir: %v", err)
		}
		if err := os.WriteFile(file, []byte(got+"\n"), 0o644); err != nil {
			t.Fatalf("write %s: %v", file, err)
		}
		return
	}

	want := strings.TrimRight(mustRead(t, file), "\n")
	if got != want {
		// the byte-difference helper is shared with the layer goldens (same package)
		t.Errorf("%s changed:\n%s", name, layerFirstDifference(want, got))
	}
}

// commandGoldenDir holds the L3/L4 goldens of docs/EDITOR-TESTING.md §3.6/§3.8.
func commandGoldenDir() string {
	return filepath.Join("testdata", "editor")
}

// TestCommandGoldenRoundTrip pins what the extracted operations report, in the
// order a caller runs them against one scratch project: the empty list, the
// rendered add, the list afterwards (module and model now present), a set, a
// diff against a second project that really differs, and a dry-run remove before
// the real one. Nothing here needs a kwik5-sample-books checkout.
func TestCommandGoldenRoundTrip(t *testing.T) {
	root := commandScratchProject(t, "anim", "page1", nil)
	against := commandScratchProject(t, "anim", "page1", []string{"onTap", "legacy"})
	mustWriteLua(t, filepath.Join(against, "Solar2D", "App", "anim", "commands", "page1", "onTap.lua"),
		"local ActionCommand = {}\n-- hand written\nreturn ActionCommand\n")
	mustWriteLua(t, filepath.Join(against, "Solar2D", "App", "anim", "commands", "page1", "legacy.lua"),
		"local ActionCommand = {}\n-- legacy\nreturn ActionCommand\n")
	mustWriteLua(t, filepath.Join(against, "Solar2D", "App", "anim", "models", "page1", "commands", "legacy.json"),
		"{\"name\":\"legacy\",\"actions\":[]}\n")

	code, out := runCLI(t, "command", "list", "--json", "--project", root, "--book", "anim")
	checkCommandGolden(t, "command_list.json", code, out, [2]string{root, "<ROOT>"})

	code, out = runCLI(t, "command", "add", "onTap", "--json", "--project", root, "--book", "anim",
		"--pages", "page1",
		"--actions", `[{"command":"animation.play","params":{"target":"star"}}]`)
	checkCommandGolden(t, "command_add.json", code, out, [2]string{root, "<ROOT>"})

	code, out = runCLI(t, "command", "list", "--json", "--project", root, "--book", "anim")
	checkCommandGolden(t, "command_list_after.json", code, out, [2]string{root, "<ROOT>"})

	code, out = runCLI(t, "command", "set", "onTap", "--json", "--project", root, "--book", "anim",
		"--pages", "page1",
		"--actions", `[{"command":"audio.play","params":{"target":"bgm","volume":5}}]`)
	checkCommandGolden(t, "command_set.json", code, out, [2]string{root, "<ROOT>"})

	code, out = runCLI(t, "command", "diff", "onTap", "--json", "--project", root, "--book", "anim",
		"--pages", "page1", "--against", against)
	checkCommandGolden(t, "command_diff.json", code, out,
		[2]string{root, "<ROOT>"}, [2]string{against, "<AGAINST>"})

	code, out = runCLI(t, "command", "diff", "legacy", "--json", "--project", root, "--book", "anim",
		"--pages", "page1", "--against", against)
	checkCommandGolden(t, "command_diff_only_against.json", code, out,
		[2]string{root, "<ROOT>"}, [2]string{against, "<AGAINST>"})

	code, out = runCLI(t, "command", "remove", "onTap", "--dry-run", "--json",
		"--project", root, "--book", "anim", "--pages", "page1")
	checkCommandGolden(t, "command_remove_dry.json", code, out, [2]string{root, "<ROOT>"})

	code, out = runCLI(t, "command", "remove", "onTap", "--json",
		"--project", root, "--book", "anim", "--pages", "page1")
	checkCommandGolden(t, "command_remove.json", code, out, [2]string{root, "<ROOT>"})
}

// TestCommandGoldenFailureExitCodes pins the exit codes of the failing paths,
// which the `--json` goldens cannot: a conflict (3), a miss (3), a usage error
// (1) and a project that is not one `kwik` owns (9).
func TestCommandGoldenFailureExitCodes(t *testing.T) {
	root := commandScratchProject(t, "anim", "page1", nil)
	// one command exists, so the conflict path is reachable
	if code, _ := runCLI(t, "command", "add", "onTap", "--empty", "--json",
		"--project", root, "--book", "anim", "--pages", "page1"); code != 0 {
		t.Fatalf("seed add exit code = %d, want 0", code)
	}

	cases := []struct {
		name string
		argv []string
		want int
	}{
		{
			name: "add conflicts with the existing command",
			argv: []string{"command", "add", "onTap", "--empty", "--project", root,
				"--book", "anim", "--pages", "page1"},
			want: 3,
		},
		{
			name: "set misses the command",
			argv: []string{"command", "set", "nope", "--empty", "--project", root,
				"--book", "anim", "--pages", "page1"},
			want: 3,
		},
		{
			name: "remove misses the command",
			argv: []string{"command", "remove", "nope", "--project", root,
				"--book", "anim", "--pages", "page1"},
			want: 3,
		},
		{
			name: "add needs a name",
			argv: []string{"command", "add", "--project", root, "--book", "anim", "--pages", "page1"},
			want: 1,
		},
		{
			name: "diff needs --against",
			argv: []string{"command", "diff", "onTap", "--project", root, "--book", "anim"},
			want: 1,
		},
		{
			name: "the action sources are mutually exclusive",
			argv: []string{"command", "add", "other", "--actions", "[]", "--empty",
				"--project", root, "--book", "anim", "--pages", "page1"},
			want: 1,
		},
		{
			name: "unknown subcommand",
			argv: []string{"command", "nope", "--project", root},
			want: 1,
		},
		{
			name: "outside a project",
			argv: []string{"command", "list", "--project", t.TempDir()},
			want: 9,
		},
	}

	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			code, _ := runCLI(t, c.argv...)
			if code != c.want {
				t.Errorf("exit code = %d, want %d", code, c.want)
			}
		})
	}
}

// commandScratchProject writes the minimum `kwik command` needs: a manifest, the
// project env, a book with one page whose scene names `commands`, and the plugin
// catalog + action template `command add`/`set` render from. No reference
// checkout is involved.
func commandScratchProject(t *testing.T, book, page string, commands []string) string {
	t.Helper()
	root := t.TempDir()

	quoted := make([]string, 0, len(commands))
	for _, c := range commands {
		quoted = append(quoted, "      \""+c+"\",")
	}

	scene := "local sceneName = ...\n--\n" +
		"local scene = require('controller.scene').new(sceneName, {\n" +
		"    components = {\n" +
		"      layers = { },\n" +
		"      audios = { }, groups = { }, timers = { }, variables = { }, page = { }\n" +
		"    },\n" +
		"    commands = {\n" +
		strings.Join(quoted, "\n") +
		"\n    },\n" +
		"    onInit = function(scene) print(\"onInit\") end\n" +
		"})\n--\nreturn scene\n"

	mustWriteLua(t, filepath.Join(root, ".kwik", "project.json"),
		`{"manifestVersion":1,"project":"command"}`+"\n")
	mustWriteLua(t, filepath.Join(root, "Solar2D", "main.lua"),
		"local env = require(\"env\")\nenv.book = \""+book+"\"\nenv.page = \""+page+"\"\n")
	mustWriteLua(t, filepath.Join(root, "Solar2D", "build.settings"),
		"orientation = {\n  default = \"landscapeRight\",\n}\n")
	mustWriteLua(t, filepath.Join(root, "Solar2D", "App", book, "index.lua"),
		"local scenes = {\n  \""+page+"\",\n}\nreturn scenes\n")
	mustWriteLua(t, filepath.Join(root, "Solar2D", "App", book, page+".lua"), scene)

	commandActionPlugin(t, root)
	return root
}

// commandActionPlugin writes a miniature plugin: the verb catalog
// `lib.action.catalog` validates against and the `actionX.lua` template it
// renders a command module from (the same fixture test/go/action_test.go uses).
func commandActionPlugin(t *testing.T, root string) {
	t.Helper()
	dir := filepath.Join(root, "Solar2D", "lua_modules", "kwiksher", "resources", "template", "commands")

	mustWriteLua(t, filepath.Join(dir, "model.lua"),
		"M = {}\nM.commands = {\n  animation = {\n    play = {_target = \"\"},\n  },\n  audio = {\n    play = {_target = \"\", volume = \"\"},\n  },\n}\nreturn M\n")
	mustWriteLua(t, filepath.Join(dir, "pageX", "actionX.lua"),
		"local ActionCommand = {}\nfunction ActionCommand:new()\n  local command = {}\n"+
			"  function command:execute(params)\n"+
			"{{#actions}}{{#animation}}{{#play}}    AC.Animation:play(UI.animations[\"{{target}}\"])\n{{/play}}{{/animation}}"+
			"{{#audio}}{{#play}}    AC.Audio:play(\"{{target}}\", {{volume}})\n{{/play}}{{/audio}}{{/actions}}"+
			"  end\n  return command\nend\nActionCommand.model = [[\n{{encoded}}\n]]\nreturn ActionCommand\n")
}
