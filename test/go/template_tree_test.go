package gotest

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	lua "github.com/yuin/gopher-lua"
)

// TestTemplateTreeResolver covers lib.template_tree — the one place that knows where the plugin's
// template tree is (kwik5-CLI#34).
//
// A device build hides `resources/template/` as `resources/.template/`, because Solar2D's packager
// compiles every file whose name ends in `.lua` and `excludeFiles` never reaches the compiler
// (kwik5-plugin#40). The project does that with `Scripts/device_build.sh prepare` and puts it back
// with `restore`; a CLI that only knows the visible name stops working between those two commands,
// which is exactly when someone runs an authoring command.
//
// So both names resolve, visible first. If neither exists the visible path is still what comes back,
// so a caller's "missing" message names the place the plugin normally ships it.
func TestTemplateTreeResolver(t *testing.T) {
	cases := []struct {
		name string
		// dir: files live under `resources/template`; hidden: under `resources/.template`
		dir     []string
		hidden  []string
		rel     string
		want    string // "visible:<rel>" | "hidden:<rel>"
		wantDir bool
	}{
		{
			name: "the normal case: the tree is visible",
			dir:  []string{"components/pageX/shape/new_rectangle.lua"},
			rel:  "components/pageX/shape/new_rectangle.lua",
			want: "visible:components/pageX/shape/new_rectangle.lua",
		},
		{
			name:   "a device build left the tree hidden",
			hidden: []string{"components/pageX/layer/bg.lua"},
			rel:    "components/pageX/layer/bg.lua",
			want:   "hidden:components/pageX/layer/bg.lua",
		},
		{
			name:   "directories resolve too, which is how layer add finds its templates",
			hidden: []string{"components/pageX/shape/new_rectangle.lua"},
			rel:    "components/pageX/shape",
			want:   "hidden:components/pageX/shape",
		},
		{
			name:   "visible wins when both somehow exist, so a restore takes effect at once",
			dir:    []string{"commands/model.lua"},
			hidden: []string{"commands/model.lua"},
			rel:    "commands/model.lua",
			want:   "visible:commands/model.lua",
		},
		{
			name: "neither: the message names the visible path",
			rel:  "commands/model.lua",
			want: "visible:commands/model.lua",
		},
	}

	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			root := t.TempDir()
			base := filepath.Join(root, "Solar2D", "lua_modules", "kwiksher", "resources")
			visible := filepath.Join(base, "template")
			hidden := filepath.Join(base, ".template")

			write := func(dir string, files []string) {
				for _, file := range files {
					path := filepath.Join(dir, file)
					if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
						t.Fatalf("mkdir: %v", err)
					}
					if err := os.WriteFile(path, []byte("return {}\n"), 0o644); err != nil {
						t.Fatalf("write: %v", err)
					}
				}
			}
			write(visible, c.dir)
			write(hidden, c.hidden)

			L := newLuaState(t)
			L.SetGlobal("ROOT", lua.LString(root))
			L.SetGlobal("REL", lua.LString(c.rel))
			if err := L.DoString(`
				local tree = require("lib.template_tree")
				return tree.resolve(ROOT, REL)
			`); err != nil {
				t.Fatalf("lua error: %v", err)
			}

			want := filepath.Join(visible, strings.TrimPrefix(c.want, "visible:"))
			if strings.HasPrefix(c.want, "hidden:") {
				want = filepath.Join(hidden, strings.TrimPrefix(c.want, "hidden:"))
			}
			if got := lua.LVAsString(L.Get(-1)); got != want {
				t.Errorf("got %q, want %q", got, want)
			}
		})
	}
}
