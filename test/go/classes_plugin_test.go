package gotest

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	lua "github.com/yuin/gopher-lua"
)

// pluginRoot locates a kwik5-plugin checkout — the source of the class
// templates `layer add --class` renders. Like the lunatest specs that need
// ~/GitHub/kwik5-sample-books, the test skips (rather than fails) when the
// checkout is not on the machine; KWIK_PLUGIN_ROOT overrides the default.
func pluginRoot(t *testing.T) string {
	t.Helper()
	root := os.Getenv("KWIK_PLUGIN_ROOT")
	if root == "" {
		home, _ := os.UserHomeDir()
		root = filepath.Join(home, "GitHub", "kwik5-plugin")
	}
	templateDir := filepath.Join(root, "resources", "template", "components", "pageX")
	if info, err := os.Stat(templateDir); err != nil || !info.IsDir() {
		t.Skipf("kwik5-plugin not found at %s (set KWIK_PLUGIN_ROOT)", root)
	}
	return root
}

// classProject builds a throwaway project whose `kwiksher` module is the
// plugin checkout, so `lib.classes` reads the real templates and defaults.
func classProject(t *testing.T, plugin string) string {
	t.Helper()
	root := t.TempDir()
	mustWriteLua(t, filepath.Join(root, ".kwik", "project.json"),
		`{"manifestVersion":1,"project":"asset"}`)
	mustWriteLua(t, filepath.Join(root, "Solar2D", "build.settings"),
		"orientation = {\n  default = \"landscapeRight\",\n}\n")

	link := filepath.Join(root, "Solar2D", "lua_modules", "kwiksher")
	if err := os.MkdirAll(filepath.Dir(link), 0o755); err != nil {
		t.Fatalf("mkdir: %v", err)
	}
	if err := os.Symlink(plugin, link); err != nil {
		t.Fatalf("symlink: %v", err)
	}
	return root
}

// TestGeneratedClassesCompile renders every class the plugin ships and insists
// each rendered file is valid Lua. The templates are Mustache with unquoted
// values, so a `NIL` default or an unset optional name is exactly where a
// rendered class can turn into `width = /4` or `local  = UI.sceneGroup[""]`
// and fail to compile.
//
// A handful of `defaults/` files name no class template (`physics`,
// `properties`, `textinput`); `lib.classes.locate` says so, and the test keeps
// them out of the compile set the same way `layer add --class` refuses them.
func TestGeneratedClassesCompile(t *testing.T) {
	L := newLuaState(t)
	L.SetGlobal("ROOT", lua.LString(classProject(t, pluginRoot(t))))

	err := L.DoString(`
		local classes = require("lib.classes")
		local rendered, failed, missing = 0, {}, {}
		for _, class in ipairs(classes.known(ROOT)) do
			local src, reason = classes.render(ROOT, class, "probe_" .. class)
			if src == nil then
				if tostring(reason):find("^no class template") then
					missing[#missing + 1] = class
				else
					failed[#failed + 1] = class .. ": " .. tostring(reason)
				end
			else
				rendered = rendered + 1
				if loadstring(src) == nil then
					failed[#failed + 1] = class .. ": does not compile"
				end
			end
		end
		return table.concat({
			tostring(rendered),
			table.concat(failed, "\n"),
			table.concat(missing, ", "),
		}, "\n")
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	lines := strings.Split(lua.LVAsString(L.Get(-1)), "\n")
	if lines[0] == "0" {
		t.Fatal("no classes were rendered")
	}
	if len(lines) > 1 && lines[1] != "" {
		t.Errorf("classes that do not compile:\n%s", strings.Join(lines[1:], "\n"))
	}
	t.Logf("rendered and compiled %s classes; no template for: %s", lines[0], lines[2])
}

// TestGeneratedClassRegressions pins the three classes whose templates needed a
// fix: `canvas`'s brushColor triple-brace typo, `scroll`'s `{{width}}/4` with an
// unset width, and `joint`'s missing separators plus its empty-name guard.
func TestGeneratedClassRegressions(t *testing.T) {
	L := newLuaState(t)
	L.SetGlobal("ROOT", lua.LString(classProject(t, pluginRoot(t))))

	err := L.DoString(`
		local classes = require("lib.classes")
		local function src(class)
			local s, reason = classes.render(ROOT, class, "probe_" .. class)
			if s == nil then error(reason, 0) end
			return s
		end
		local canvas, scroll, joint = src("canvas"), src("scroll"), src("joint")
		return table.concat({
			tostring(canvas:find("brushColor = { 0, 0, 1, 1 }", 1, true) ~= nil),
			tostring(canvas:find("{{{", 1, true) == nil),
			tostring(scroll:find("width = /4", 1, true) == nil),
			tostring(scroll:find("height   = /4", 1, true) == nil),
			tostring(scroll:find("width =", 1, true) == nil),
			tostring(scroll:find("height   =", 1, true) == nil),
			tostring(joint:find("local  =", 1, true) == nil),
			tostring(joint:find('UI.sceneGroup[""]', 1, true) == nil),
			tostring(joint:find("maxTorque = 0.028,", 1, true) ~= nil),
			tostring(joint:find("springDampingRatio = 1,", 1, true) ~= nil),
			tostring(joint:find("maxLength = 200,", 1, true) ~= nil),
		}, "\n")
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	for i, got := range strings.Split(lua.LVAsString(L.Get(-1)), "\n") {
		if got != "true" {
			t.Errorf("regression check %d = %q, want true", i+1, got)
		}
	}
}
