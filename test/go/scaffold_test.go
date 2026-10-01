package gotest

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	lua "github.com/yuin/gopher-lua"
)

// scaffoldProject builds the minimum a project needs for `kwik book` / `kwik
// page` to run: a manifest, a Solar2D/main.lua with env.book/env.page, and the
// plugin's default layer template.
func scaffoldProject(t *testing.T) string {
	t.Helper()
	root := t.TempDir()

	mustWriteLua(t, filepath.Join(root, ".kwik", "project.json"), `{"manifestVersion":1,"project":"Scratch"}`)
	mustWriteLua(t, filepath.Join(root, "Solar2D", "main.lua"), `local env = require("env")
--env.book = "CommentedBook"
-- env.page = "CommentedPage"
env.book   = ""
env.page = ""
`)
	mustWriteLua(t,
		filepath.Join(root, "Solar2D", "lua_modules", "kwiksher", "resources", "template", "components", "pageX", "layer", "bg.lua"),
		`local M = {}
M.properties = { name = "bg" }
return M
`)
	mustWriteLua(t, filepath.Join(root, "Scripts", "background.lua"), `local M = {}
return M
`)

	return root
}

// TestArgsRepeatedFlags pins the accumulation added for `--pages a --pages b`
// and `--class x,y`: repeated flags become a list, a single one stays a string.
func TestArgsRepeatedFlags(t *testing.T) {
	L := newLuaState(t, "page", "add", "--pages", "a,b", "--pages", "c", "--class", "x,y")

	err := L.DoString(`
		local args = require("lib.args")
		local ctx = args.parse(kwik.args())
		local single = args.parse({ "page", "add", "--pages", "a,b" })
		return table.concat({
			table.concat(args.list(ctx, "pages"), ","),
			table.concat(args.list(ctx, "class"), ","),
			type(ctx.flags["pages"]),
			type(single.flags["pages"]),
			table.concat(args.list(single, "pages"), ","),
			tostring(#args.list(single, "missing")),
		}, "|")
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	want := "a,b,c|x,y|table|string|a,b|0"
	if got := lua.LVAsString(L.Get(-1)); got != want {
		t.Errorf("got %q, want %q", got, want)
	}
}

// TestScaffoldParseIndex accepts both the shell script's single quotes and the
// editor's double quotes, and refuses anything else.
func TestScaffoldParseIndex(t *testing.T) {
	L := newLuaState(t)

	err := L.DoString(`
		local scaffold = require("lib.scaffold")
		local a = scaffold.parse_index("local scenes = {\n'p1', 'p2',\n}\nreturn scenes")
		local b = scaffold.parse_index('local scenes = {\n  "p1",\n  "p2",\n}\nreturn scenes')
		local c = scaffold.parse_index("return {}\n")
		return table.concat({
			table.concat(a, ","),
			table.concat(b, ","),
			tostring(c == nil),
		}, "|")
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	want := "p1,p2|p1,p2|true"
	if got := lua.LVAsString(L.Get(-1)); got != want {
		t.Errorf("got %q, want %q", got, want)
	}
}

// TestScaffoldMergeIndex preserves what is already there, appends only new
// names, and never duplicates one (SPEC.md §19.5).
func TestScaffoldMergeIndex(t *testing.T) {
	L := newLuaState(t)

	err := L.DoString(`
		local scaffold = require("lib.scaffold")
		local existing = "-- $.weight=\n--\nlocal scenes = {\n  \"p1\",\n  \"p2\",\n}\nreturn scenes\n"
		local merged, added = scaffold.merge_index(existing, { "p2", "p3" })
		local created, cadded = scaffold.merge_index(nil, { "p1", "p2" })
		local bad, reason = scaffold.merge_index("return {}\n", { "p1" })
		return table.concat({
			table.concat(added, ","),
			tostring(merged:find("$.weight=", 1, true) ~= nil),
			tostring(merged:find("\"p2\"", 1, true) ~= nil),
			tostring(merged:find("\"p3\"", 1, true) ~= nil),
			tostring(select(2, merged:gsub("\"p2\"", ""))),
			table.concat(cadded, ","),
			tostring(created == scaffold.render_index({ "p1", "p2" })),
			tostring(bad == nil),
			reason,
		}, "|")
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	want := `p3|true|true|true|1|p1,p2|true|true|unrecognised`
	if got := lua.LVAsString(L.Get(-1)); got != want {
		t.Errorf("got  %q\nwant %q", got, want)
	}
}

// TestScaffoldRenderScene pins the scene shapes: one layer, several layers, and
// none.
func TestScaffoldRenderScene(t *testing.T) {
	L := newLuaState(t)

	err := L.DoString(`
		local scaffold = require("lib.scaffold")
		local function layer(name, classes)
			return { name = name, classes = classes or {} }
		end
		local plain = scaffold.render_scene({ layer("bg") })
		local classed = scaffold.render_scene({ layer("rect_0", { "particles", "button" }) })
		local multi = scaffold.render_scene({
			layer("bg"), layer("rect_0", { "blink" }), layer("ellipse_0"),
		}, { "eventPlay" })
		local bare = scaffold.render_scene({})
		local function field(src, key)
			local s = src:find(key .. " = ", 1, true)
			if not s then return "<missing>" end
			local e = src:find("\n", s, true)
			return (src:sub(s + #key + 3, e - 1):gsub(",$", ""))
		end
		return table.concat({
			field(plain, "layers"),
			field(classed, "layers"),
			field(multi, "layers"),
			field(multi, "commands"),
			field(bare, "layers"),
		}, "|")
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	want := `{ { bg={} } }|{ { rect_0 = { class= { "particles", "button" } } } }|{ { bg={} }, { rect_0 = { class= { "blink" } } }, { ellipse_0={} } }|{ "eventPlay" }|{ }`
	if got := lua.LVAsString(L.Get(-1)); got != want {
		t.Errorf("got  %q\nwant %q", got, want)
	}
}

// TestScaffoldBookNew lays down the editor's book skeleton and each page's
// directories, and writes the scene, index and model files (SPEC.md §19.4,
// §21.5).
func TestScaffoldBookNew(t *testing.T) {
	root := scaffoldProject(t)
	L := newLuaState(t)

	err := L.DoString(`
		local scaffold = require("lib.scaffold")
		local root = ` + luaString(root) + `
		local report = scaffold.scaffold(root, "MyBook", { "page1", "page2" }, {})
		-- Every generated Lua file must at least compile (gopher-lua is 5.1).
		local book = root .. "/Solar2D/App/MyBook"
		for _, path in ipairs({
			book .. "/index.lua",
			book .. "/assets/model.lua",
			book .. "/page1.lua",
			book .. "/page2.lua",
			book .. "/components/page1/layers/bg.lua",
		}) do
			local fn, err = loadfile(path)
			if not fn then
				return "compile failed for " .. path .. ": " .. tostring(err)
			end
		end
		return table.concat({
			tostring(report.book_created),
			report.pages[1].action,
			report.pages[2].action,
			report.index.action,
			table.concat(report.index.added, ","),
			report.model.action,
		}, "|")
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	want := "true|created|created|create|page1,page2|create"
	if got := lua.LVAsString(L.Get(-1)); got != want {
		t.Errorf("report = %q, want %q", got, want)
	}

	book := filepath.Join(root, "Solar2D", "App", "MyBook")

	// The editor's book-level skeleton.
	for _, dir := range []string{
		"assets/audios/long", "assets/audios/short", "assets/audios/sync/en",
		"assets/audios/sync/jp", "assets/fonts", "assets/images",
		"assets/particles", "assets/sprites", "assets/thumbnails",
		"assets/videos", "assets/www", "commands", "components", "models",
	} {
		if !isDir(filepath.Join(book, dir)) {
			t.Errorf("book skeleton missing %s", dir)
		}
	}

	// The per-page skeleton for each page.
	for _, page := range []string{"page1", "page2"} {
		for _, dir := range []string{"assets/images", "commands", "models"} {
			if !isDir(filepath.Join(book, dir, page)) {
				t.Errorf("%s missing %s/%s", page, dir, page)
			}
		}
		for _, sub := range []string{
			"audios/long", "audios/short", "audios/sync",
			"groups", "layers", "page", "timers", "variables", "joints",
		} {
			if !isDir(filepath.Join(book, "components", page, sub)) {
				t.Errorf("%s missing components/%s/%s", page, page, sub)
			}
		}
		if !fileExists(filepath.Join(book, page+".lua")) {
			t.Errorf("%s.lua was not written", page)
		}
		if !fileExists(filepath.Join(book, "components", page, "layers", "bg.lua")) {
			t.Errorf("%s did not get the default layer", page)
		}
	}

	if !fileExists(filepath.Join(book, "assets", "model.lua")) {
		t.Error("assets/model.lua was not written")
	}
	index := mustRead(t, filepath.Join(book, "index.lua"))
	if !strings.Contains(index, `"page1",`) || !strings.Contains(index, `"page2",`) {
		t.Errorf("index.lua = %q", index)
	}

	scene := mustRead(t, filepath.Join(book, "page1.lua"))
	if !strings.Contains(scene, "layers = { { bg={} } }") {
		t.Errorf("page1.lua does not name the default layer:\n%s", scene)
	}
}

// TestScaffoldPageAddMergesAndSkips is the re-run contract: index.lua gains only
// the new page, and an existing page is reported and left alone.
func TestScaffoldPageAddMergesAndSkips(t *testing.T) {
	root := scaffoldProject(t)
	L := newLuaState(t)

	err := L.DoString(`
		local scaffold = require("lib.scaffold")
		scaffold.scaffold(` + luaString(root) + `, "B", { "page1" }, {})
		local report = scaffold.scaffold(` + luaString(root) + `, "B", { "page1", "page2" }, {})
		return table.concat({
			report.pages[1].action,
			report.pages[2].action,
			report.book_created and "created" or "existing",
			report.index.action,
			table.concat(report.index.added, ","),
		}, "|")
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	want := "skipped|created|existing|merged|page2"
	if got := lua.LVAsString(L.Get(-1)); got != want {
		t.Errorf("got %q, want %q", got, want)
	}

	index := mustRead(t, filepath.Join(root, "Solar2D", "App", "B", "index.lua"))
	if strings.Count(index, `"page1"`) != 1 {
		t.Errorf("page1 was duplicated in index.lua:\n%s", index)
	}
}

// TestScaffoldForceOverwritesOnlyThePage: --force replaces the page files, but
// index.lua and assets/model.lua are still merge/create only (SPEC.md §19.5).
func TestScaffoldForceOverwritesOnlyThePage(t *testing.T) {
	root := scaffoldProject(t)
	book := filepath.Join(root, "Solar2D", "App", "B")
	L := newLuaState(t)

	err := L.DoString(`
		local scaffold = require("lib.scaffold")
		scaffold.scaffold(` + luaString(root) + `, "B", { "page1" }, {})
	`)
	if err != nil {
		t.Fatalf("seed: %v", err)
	}

	mustWriteLua(t, filepath.Join(book, "page1.lua"), "local sceneName = ...\n-- HAND EDIT\n")
	mustWriteLua(t, filepath.Join(book, "index.lua"), "local scenes = {\n  \"page1\",\n}\nreturn scenes\n")
	mustWriteLua(t, filepath.Join(book, "assets", "model.lua"), "return { hand = true }\n")

	err = L.DoString(`
		local scaffold = require("lib.scaffold")
		local report = scaffold.scaffold(` + luaString(root) + `, "B", { "page1" }, { force = true })
		return report.pages[1].action .. "|" .. report.index.action .. "|" .. report.model.action
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got != "overwritten|unchanged|exists" {
		t.Errorf("got %q, want %q", got, "overwritten|unchanged|exists")
	}

	if scene := mustRead(t, filepath.Join(book, "page1.lua")); strings.Contains(scene, "HAND EDIT") {
		t.Error("--force did not overwrite the scene")
	}
	if model := mustRead(t, filepath.Join(book, "assets", "model.lua")); !strings.Contains(model, "hand = true") {
		t.Error("model.lua was overwritten")
	}
}

// TestScaffoldMultiLayerPage: a page can be created with several layers, each
// with its own classes, in one pass (the animation book needs this).
func TestScaffoldMultiLayerPage(t *testing.T) {
	root := scaffoldProject(t)
	mustWriteLua(t, filepath.Join(root, "layers", "rect_0.lua"), "local M = {}\nreturn M\n")
	mustWriteLua(t, filepath.Join(root, "layers", "rect_0_blink.lua"), "local M = { class = \"blink\" }\nreturn M\n")
	mustWriteLua(t, filepath.Join(root, "layers", "ellipse_0.lua"), "local M = {}\nreturn M\n")

	L := newLuaState(t)
	err := L.DoString(`
		local scaffold = require("lib.scaffold")
		local report = scaffold.scaffold(` + luaString(root) + `, "B", { "p1" }, {
			layers = {
				{ path = "layers/rect_0.lua", classes = { "blink" } },
				{ path = "layers/ellipse_0.lua", classes = {} },
			},
			commands = { "eventPlay" },
		})
		local scene = kwik.fs.read(` + luaString(root) + ` .. "/Solar2D/App/B/p1.lua")
		return table.concat({
			report.pages[1].layers[1].name,
			table.concat(report.pages[1].layers[1].classes, ","),
			report.pages[1].layers[2].name,
			table.concat(report.pages[1].commands, ","),
			tostring(scene:find("rect_0 = { class= { \"blink\" } }", 1, true) ~= nil),
			tostring(scene:find("commands = { \"eventPlay\" }", 1, true) ~= nil),
		}, "|")
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	want := "rect_0|blink|ellipse_0|eventPlay|true|true"
	if got := lua.LVAsString(L.Get(-1)); got != want {
		t.Errorf("got %q, want %q", got, want)
	}

	layers := filepath.Join(root, "Solar2D", "App", "B", "components", "p1", "layers")
	for _, f := range []string{"rect_0.lua", "rect_0_blink.lua", "ellipse_0.lua"} {
		if !fileExists(filepath.Join(layers, f)) {
			t.Errorf("layer file %s was not written", f)
		}
	}
}

// TestScaffoldLayerClass: a class must have a sibling next to --layer, the
// sibling is copied and its hardcoded emitter rewrite applied, and --no-replace
// leaves it alone.
func TestScaffoldLayerClass(t *testing.T) {
	root := scaffoldProject(t)
	mustWriteLua(t, filepath.Join(root, "layers", "rect_0.lua"), "local M = {}\nreturn M\n")
	mustWriteLua(t, filepath.Join(root, "layers", "rect_0_particles.lua"),
		"local M = {}\nlocal emitter = \"emitter_gemini.lua\"\nM.class = \"particles\"\nreturn M\n")

	L := newLuaState(t)

	err := L.DoString(`
		local scaffold = require("lib.scaffold")
		-- a missing sibling refuses before anything is written
		local ok, failure = pcall(scaffold.scaffold, ` + luaString(root) + `, "B", { "p1" },
			{ layer = "layers/rect_0.lua", classes = { "nope" } })
		local missing_code = failure and failure.code or -1
		local missing_lua = kwik.fs.is_file(` + luaString(root) + ` .. "/Solar2D/App/B/p1.lua")

		scaffold.scaffold(` + luaString(root) + `, "B", { "p2" },
			{ layer = "layers/rect_0.lua", classes = { "particles" } })
		local kept = scaffold.scaffold(` + luaString(root) + `, "B", { "p3" },
			{ layer = "layers/rect_0.lua", classes = { "particles" }, no_replace = true })

		return table.concat({ tostring(missing_code), tostring(missing_lua), kept.index.action }, "|")
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got != "3|false|merged" {
		t.Errorf("got %q, want %q", got, "3|false|merged")
	}

	book := filepath.Join(root, "Solar2D", "App", "B")
	if replaced := mustRead(t, filepath.Join(book, "components", "p2", "layers", "rect_0_particles.lua")); !strings.Contains(replaced, "p2.json") {
		t.Errorf("default substitution did not run:\n%s", replaced)
	}
	if raw := mustRead(t, filepath.Join(book, "components", "p3", "layers", "rect_0_particles.lua")); !strings.Contains(raw, "emitter_gemini.lua") {
		t.Errorf("--no-replace did not leave the file alone:\n%s", raw)
	}
	if scene := mustRead(t, filepath.Join(book, "p2.lua")); !strings.Contains(scene, `class= { "particles" }`) {
		t.Errorf("scene does not name the class:\n%s", scene)
	}
}

// TestScaffoldUnrecognisedIndexRefuses writes nothing when index.lua is not a
// scenes list, unless --force-index is given.
func TestScaffoldUnrecognisedIndexRefuses(t *testing.T) {
	root := scaffoldProject(t)
	book := filepath.Join(root, "Solar2D", "App", "B")
	mustWriteLua(t, filepath.Join(book, "index.lua"), "return {}\n")

	L := newLuaState(t)

	err := L.DoString(`
		local scaffold = require("lib.scaffold")
		local ok, failure = pcall(scaffold.scaffold, ` + luaString(root) + `, "B", { "p1" }, {})
		local refused = failure and failure.code or -1
		local wrote = kwik.fs.is_file(` + luaString(root) + ` .. "/Solar2D/App/B/p1.lua")

		local report = scaffold.scaffold(` + luaString(root) + `, "B", { "p1" }, { force_index = true })
		return table.concat({ tostring(refused), tostring(wrote), report.index.action }, "|")
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got != "3|false|regenerated" {
		t.Errorf("got %q, want %q", got, "3|false|regenerated")
	}
}

// TestScaffoldDryRunWritesNothing.
func TestScaffoldDryRunWritesNothing(t *testing.T) {
	root := scaffoldProject(t)
	L := newLuaState(t)

	err := L.DoString(`
		local scaffold = require("lib.scaffold")
		local report = scaffold.scaffold(` + luaString(root) + `, "B", { "p1" }, { dry_run = true })
		return tostring(report.dry_run) .. "|" .. report.pages[1].action .. "|"
			.. tostring(kwik.fs.is_file(` + luaString(root) + ` .. "/Solar2D/App/B/p1.lua"))
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got != "true|created|false" {
		t.Errorf("got %q, want %q", got, "true|created|false")
	}
}

// TestScaffoldSetEnvIsIdempotent: --select must not rewrite main.lua when it
// already points at the book/page.
func TestScaffoldSetEnvIsIdempotent(t *testing.T) {
	root := scaffoldProject(t)
	L := newLuaState(t)

	err := L.DoString(`
		local scaffold = require("lib.scaffold")
		local first = scaffold.set_env(` + luaString(root) + `, "book", "MyBook")
		local second = scaffold.set_env(` + luaString(root) + `, "book", "MyBook")
		local missing, err = scaffold.set_env(` + luaString(root) + `, "nope", "x")
		local data = kwik.fs.read(` + luaString(root) + ` .. "/Solar2D/main.lua")
		return table.concat({
			tostring(first), tostring(second),
			tostring(missing == nil),
			tostring(err ~= nil),
			scaffold.env_value(` + luaString(root) + `, "book"),
			-- the commented assignment must survive untouched
			tostring(data:find("--env.book = \"CommentedBook\"", 1, true) ~= nil),
		}, "|")
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got != "true|false|true|true|MyBook|true" {
		t.Errorf("got %q, want %q", got, "true|false|true|true|MyBook|true")
	}
}

// TestBookPageDispatchExitCodes covers the command layer: not-a-project is 9,
// an existing book without --force is 3, and an unknown subcommand is 1.
func TestBookPageDispatchExitCodes(t *testing.T) {
	empty := t.TempDir()
	root := scaffoldProject(t)

	cases := []struct {
		name string
		argv []string
		want int
	}{
		{name: "book outside a project", argv: []string{"book", "--project", empty}, want: 9},
		{name: "page outside a project", argv: []string{"page", "--project", empty}, want: 9},
		{name: "book with no subcommand lists", argv: []string{"book", "--project", root}, want: 0},
		{name: "unknown book subcommand", argv: []string{"book", "nope", "--project", root}, want: 1},
		{name: "book new twice conflicts", argv: []string{"book", "new", "B", "--project", root}, want: 0},
		{name: "book new again conflicts", argv: []string{"book", "new", "B", "--project", root}, want: 3},
		{name: "page add", argv: []string{"page", "add", "B", "page2", "--project", root}, want: 0},
		{name: "page too many positionals", argv: []string{"page", "B", "page1", "--project", root}, want: 1},
		{name: "class without layer", argv: []string{"page", "add", "B", "page3", "--class", "button", "--project", root}, want: 1},
		{name: "path traversal in a book name", argv: []string{"book", "new", "../evil", "--project", root}, want: 1},
		{name: "path traversal in a page name", argv: []string{"page", "add", "B", "../evil", "--project", root}, want: 1},
	}

	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			L := newLuaState(t, c.argv...)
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

func isDir(path string) bool {
	st, err := os.Stat(path)
	return err == nil && st.IsDir()
}

func mustRead(t *testing.T, path string) string {
	t.Helper()
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("read %s: %v", path, err)
	}
	return string(data)
}

// TestScaffoldReportsExporterImport: `page add --layer` (and `book new --layer`)
// reports an explicit import the way `layer add` does, so a caller can see the
// file will be rewritten by the next export (SPEC.md §19.8.1).
func TestScaffoldReportsExporterImport(t *testing.T) {
	root := scaffoldProject(t)
	mustWriteLua(t, filepath.Join(root, "layers", "rect_0.lua"),
		"-- $weight=1\nlocal M = {}\nreturn M\n")
	mustWriteLua(t, filepath.Join(root, "layers", "handmade.lua"),
		"local M = {}\nreturn M\n")

	L := newLuaState(t)
	err := L.DoString(`
		local scaffold = require("lib.scaffold")
		local imported = scaffold.scaffold(` + luaString(root) + `, "B", { "p1" },
			{ layer = "layers/rect_0.lua" })
		local handmade = scaffold.scaffold(` + luaString(root) + `, "B", { "p2" },
			{ layer = "layers/handmade.lua" })
		local generated = scaffold.scaffold(` + luaString(root) + `, "B", { "p3" }, {})
		return table.concat({
			imported.pages[1].layers[1].source,
			handmade.pages[1].layers[1].source,
			generated.pages[1].layers[1].source,
		}, "|")
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got != "exporter|file|generated" {
		t.Errorf("got %q, want %q", got, "exporter|file|generated")
	}
}
