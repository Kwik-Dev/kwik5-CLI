package gotest

import (
	"path/filepath"
	"strings"
	"testing"

	lua "github.com/yuin/gopher-lua"
)

// swatchProject writes a minimal plugin: a `swatch` class whose defaults carry
// the two shapes the real `sprite`/`sync` defaults do — a `frames` list
// (ISSUES #25) and 3- and 4-element positional colours (ISSUES #26) — so
// lib.classes can be driven without the full plugin checkout.
func swatchProject(t *testing.T) string {
	t.Helper()
	root := t.TempDir()

	mustWriteLua(t,
		filepath.Join(root, "Solar2D", "lua_modules", "kwiksher", "resources", "template", "components", "pageX", "replacement", "defaults", "swatch.lua"),
		`local M = {
  name = "swatch0",
  class = "swatch",
  properties = {
    target = NIL,
    bg4 = {1, 1, 1, 0.4},
    rgb3 = {0, 0, 1},
    named = {r = 1, g = 2, b = 3},
  },
  frames = {1, 2},
}
return M
`)

	// the same fragments the plugin's layer_sprite.lua / layer_sync.lua use: a
	// bare `{{frames}}` variable and the named `{{r}}/{{g}}/{{b}}/{{a}}` body
	mustWriteLua(t,
		filepath.Join(root, "Solar2D", "lua_modules", "kwiksher", "resources", "template", "components", "pageX", "replacement", "layer_swatch.lua"),
		`local parent,root, M = newModule(...)

local M = {
  name = "{{name}}",
  class = "{{class}}",
  properties = {
    {{#properties}}
    target = "{{target}}",
    {{#bg4}}
    bg4 = { {{r}}, {{g}}, {{b}}, {{a}} },
    {{/bg4}}
    {{#rgb3}}
    rgb3 = { {{r}}, {{g}}, {{b}}, {{a}} },
    {{/rgb3}}
    {{#named}}
    named = { {{r}}, {{g}}, {{b}} },
    {{/named}}
    {{/properties}}
  },
  frames = { {{frames}} },
}
--
return require("components.kwik.layer_swatch").set(M)
`)

	return root
}

// TestMustacheTableVariablesAreJoinedLists pins the variable branch of
// lib.mustache: a table renders as its array part, comma-joined, so a sprite's
// `frames = {1, 2}` becomes `frames = { 1, 2 }` instead of a `table: 0x…`
// address (ISSUES #25). Section behaviour, scalars and `false` are unchanged.
func TestMustacheTableVariablesAreJoinedLists(t *testing.T) {
	L := newLuaState(t)

	err := L.DoString(`
		local mustache = require("lib.mustache")
		local function r(template, context)
			return mustache.render(template, context)
		end
		return table.concat({
			r("frames = { {{frames}} }", { frames = { 1, 2 } }),
			r("{{x}}", { x = { "a", "b", "c" } }),
			-- a table with no array part must not leak its address
			r("[{{x}}]", { x = { r = 1 } }),
			r("[{{x}}]", { x = {} }),
			-- scalars keep their existing rendering; false is a Lua value
			r("{{x}}|{{y}}|{{z}}", { x = "s", y = 3, z = false }),
			-- sections over a table are untouched
			r("{{#c}}{{r}}{{g}}{{b}}{{/c}}", { c = { r = 1, g = 2, b = 3 } }),
			r("[{{#xs}}{{n}};{{/xs}}]", { xs = { { n = 1 }, { n = 2 } } }),
			-- an empty table is still a falsy section
			r("{{^e}}none{{/e}}", { e = {} }),
		}, "\n")
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}

	want := strings.Join([]string{
		"frames = { 1, 2 }",
		"a, b, c",
		"[]",
		"[]",
		"s|3|false",
		"123",
		"[1;2;]",
		"none",
	}, "\n")
	if got := lua.LVAsString(L.Get(-1)); got != want {
		t.Errorf("got  %q\nwant %q", got, want)
	}
}

// TestMustacheEmptyStringIsFalsy pins the CLI's one deliberate extension to the
// Mustache section spec: `""` is falsy. The plugin's `joint` defaults leave
// `bodyA`/`body` as `""`, so `{{#bodyA}}local {{bodyA}} = …{{/bodyA}}` has to
// skip the guard or the rendered line is `local  = UI.sceneGroup[""]`. A
// non-empty scalar still renders (with the enclosing context), and `0` and
// `"0"` stay truthy.
func TestMustacheEmptyStringIsFalsy(t *testing.T) {
	L := newLuaState(t)

	err := L.DoString(`
		local mustache = require("lib.mustache")
		local function r(template, context)
			return mustache.render(template, context)
		end
		return table.concat({
			r("[{{#bodyA}}bodyA{{/bodyA}}]", { bodyA = "" }),
			r("[{{#bodyA}}{{bodyA}}{{/bodyA}}]", { bodyA = "rect_0" }),
			r("[{{^bodyA}}none{{/bodyA}}]", { bodyA = "" }),
			r("[{{#n}}{{n}}/4{{/n}}]", { n = nil }),
			r("[{{#n}}{{n}}/4{{/n}}]", { n = 100 }),
			r("[{{#n}}{{n}}/4{{/n}}]", { n = 0 }),
		}, "\n")
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}

	want := strings.Join([]string{
		"[]",       // an empty string skips the section
		"[rect_0]", // a real name still renders with the enclosing context
		"[none]",   // and it is falsy for the inverted section too
		"[]",       // a missing value is unchanged
		"[100/4]",  // a number is unchanged
		"[0/4]",    // zero stays truthy
	}, "\n")
	if got := lua.LVAsString(L.Get(-1)); got != want {
		t.Errorf("got  %q\nwant %q", got, want)
	}
}

// TestClassRenderNormalizesPositionalColours drives lib.classes end to end: a
// 3-element colour becomes `{ r, g, b }` (ISSUES #26), a 4-element one is
// unchanged, and the rendered class still parses. The 3-element form renders a
// trailing comma because the template always writes `{{a}}`.
func TestClassRenderNormalizesPositionalColours(t *testing.T) {
	L := newLuaState(t)
	root := swatchProject(t)
	L.SetGlobal("ROOT", lua.LString(root))

	err := L.DoString(`
		local classes = require("lib.classes")
		local src = classes.render(ROOT, "swatch", "rect_0")
		if src == nil then return "render returned nil" end

		local props = classes.defaults(ROOT, "swatch").properties

		return table.concat({
			tostring(loadstring(src) ~= nil),
			tostring(src:find("frames = { 1, 2 }", 1, true) ~= nil),
			tostring(src:find("rgb3 = { 0, 0, 1,  },", 1, true) ~= nil),
			tostring(src:find("bg4 = { 1, 1, 1, 0.4 }", 1, true) ~= nil),
			tostring(src:find("named = { 1, 2, 3 }", 1, true) ~= nil),
			tostring(props.rgb3.r == 0 and props.rgb3.g == 0 and props.rgb3.b == 1 and props.rgb3.a == nil),
			tostring(props.bg4.r == 1 and props.bg4.a == 0.4),
			tostring(props.named.r == 1 and props.named.b == 3),
		}, "\n")
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}

	want := strings.Join([]string{
		"true", // the rendered class compiles
		"true", // the table variable rendered its elements
		"true", // the 3-element colour became the named form
		"true", // the 4-element colour is unchanged
		"true", // an already-named colour is left alone
		"true", "true", "true",
	}, "\n")
	if got := lua.LVAsString(L.Get(-1)); got != want {
		t.Errorf("got  %q\nwant %q", got, want)
	}
}
