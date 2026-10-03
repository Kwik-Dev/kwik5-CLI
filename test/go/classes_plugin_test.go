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

// TestGeneratedClassRegressions pins the classes whose templates needed a fix:
// `canvas`'s brushColor triple-brace typo, `scroll`'s `{{width}}/4` with an unset
// width, `joint`'s missing separators plus its empty-name guard, and
// `video_png`'s wrong runtime component (ISSUES #30–#32, #27).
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
		local video_png = src("video_png")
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
			tostring(video_png:find('require("components.kwik.layer_video_png")', 1, true) ~= nil),
			tostring(video_png:find('require("components.kwik.layer_video")', 1, true) == nil),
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

// TestVideoPngLayerModIsPinned covers ISSUES #29: `newModule` derives
// `M.layerMod` by stripping one trailing `_word`, so a class whose own name has
// an underscore (`rect_0_video_png`) resolves to the wrong layer module. The
// renderer pins the real one when the caller knows it — and only then, so a
// class without an underscore still matches the exporter's own files.
func TestVideoPngLayerModIsPinned(t *testing.T) {
	L := newLuaState(t)
	L.SetGlobal("ROOT", lua.LString(classProject(t, pluginRoot(t))))

	err := L.DoString(`
		local classes = require("lib.classes")
		local function render(class, layer, opts)
			local s, reason = classes.render(ROOT, class, layer, opts)
			if s == nil then error(reason, 0) end
			return s
		end
		local pin = "App.asset.components.video_png.layers.rect_0"

		local pinned = render("video_png", "rect_0", { layer_mod = pin })
		local plain = render("video_png", "rect_0")
		local video = render("video", "rect_0", { layer_mod = "App.asset.components.video.layers.rect_0" })

		return table.concat({
			tostring(pinned:find('M.layerMod = "' .. pin .. '"', 1, true) ~= nil),
			tostring(plain:find('M.layerMod = "', 1, true) == nil),
			tostring(video:find('M.layerMod = "', 1, true) == nil),
			tostring(loadstring(pinned) ~= nil),
		}, "\n")
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	for i, got := range strings.Split(lua.LVAsString(L.Get(-1)), "\n") {
		if got != "true" {
			t.Errorf("layerMod check %d = %q, want true", i+1, got)
		}
	}
}

// TestLayerAddPinsTheRealLayerModule drives the real `layer add` call site: the
// generated `rect_0_video_png.lua` must pin `M.layerMod` to the layer module and
// require the `layer_video_png` runtime (ISSUES #27, #29).
func TestLayerAddPinsTheRealLayerModule(t *testing.T) {
	project := classProject(t, pluginRoot(t))
	mustWriteLua(t, filepath.Join(project, "Solar2D", "App", "asset", "index.lua"),
		"local scenes = {\n  \"video_png\",\n}\nreturn scenes\n")
	mustWriteLua(t, filepath.Join(project, "Solar2D", "App", "asset", "video_png.lua"),
		"local sceneName = ...\n"+
			"local scene = { components = { layers = { { bg = {} } } }, commands = { } }\n"+
			"return scene\n")

	code, out := runCLI(t, "layer", "add", "rect_0",
		"--book", "asset", "--pages", "video_png", "--class", "video_png",
		"--shape", "new_rectangle", "--project", project)
	if code != 0 {
		t.Fatalf("exit code = %d, want 0 (%s)", code, out)
	}

	class := mustRead(t, filepath.Join(project, "Solar2D", "App", "asset",
		"components", "video_png", "layers", "rect_0_video_png.lua"))
	if !strings.Contains(class, `M.layerMod = "App.asset.components.video_png.layers.rect_0"`) {
		t.Errorf("generated class does not pin layerMod:\n%s", class)
	}
	if !strings.Contains(class, `require("components.kwik.layer_video_png")`) {
		t.Errorf("generated class requires the wrong component:\n%s", class)
	}
	if strings.Contains(class, `require("components.kwik.layer_video")`) {
		t.Errorf("generated class still requires layer_video:\n%s", class)
	}
}
