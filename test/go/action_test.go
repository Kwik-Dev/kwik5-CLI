package gotest

import (
	"path/filepath"
	"testing"

	lua "github.com/yuin/gopher-lua"
)

// actionProject writes a minimal plugin: just the verb catalog and the action
// template, so lib.action can be driven without the full plugin checkout.
func actionProject(t *testing.T) string {
	t.Helper()
	root := t.TempDir()

	mustWriteLua(t,
		filepath.Join(root, "Solar2D", "lua_modules", "kwiksher", "resources", "template", "commands", "model.lua"),
		`M = {}
M.commands = {
  animation = {
    play = {_target = ""},
    pause = {_target = ""},
    playRandom = {filter = "", playOnce = true},
    playSequential = {filter = "", playOnce = true},
  },
  audio = {
    play = {_target = "", volume = ""},
  },
  page = {
    gotoPage = {pageName = ""},
  },
  web = {
    goto = {url = ""},
  },
}
return M
`)

	// a miniature actionX template: the renderer only has to substitute the
	// encoded model and walk the action sections
	mustWriteLua(t,
		filepath.Join(root, "Solar2D", "lua_modules", "kwiksher", "resources", "template", "commands", "pageX", "actionX.lua"),
		`local ActionCommand = {}
function ActionCommand:new()
  local command = {}
  function command:execute(params)
{{#actions}}{{#animation}}{{#play}}
    AC.Animation:play(UI.animations["{{target}}"])
{{/play}}{{#playRandom}}
    AC.Animation:playRandom("{{filter}}", {{playOnce}})
{{/playRandom}}{{/animation}}{{/actions}}
  end
  return command
end
ActionCommand.model = [[
{{encoded}}
]]
return ActionCommand
`)

	return root
}

// TestActionCatalogValidateRender covers the command-action library: the verb
// catalog is read from the plugin, an action list is validated against it, and
// the module is rendered with its model JSON.
func TestActionCatalogValidateRender(t *testing.T) {
	L := newLuaState(t)
	root := actionProject(t)
	L.SetGlobal("ROOT", lua.LString(root))

	err := L.DoString(`
		local action = require("lib.action")

		local catalog = action.catalog(ROOT)
		local ok = action.validate(catalog, {
			{command = "animation.play", params = {target = "star"}},
			{command = "audio.play", params = {target = "bgm", volume = 5}},
		})
		local badClass, reasonClass = action.validate(catalog, {{command = "nope.play"}})
		local badVerb, reasonVerb = action.validate(catalog, {{command = "animation.nope"}})
		local okRandom = action.validate(catalog, {
			{command = "animation.playRandom", params = {filter = "", playOnce = true}},
		})
		local badAll, reasonAll = action.validate(catalog, {{command = "animation.playAll"}})

		local src = action.render(ROOT, "shine", {
			{command = "animation.play", params = {target = "star"}},
		})
		local model = action.model_from_module(src)

		return table.concat({
			tostring(ok),
			tostring(badClass == nil),
			tostring(reasonClass:find("unknown command class", 1, true) ~= nil),
			tostring(badVerb == nil),
			tostring(reasonVerb:find("unknown animation command", 1, true) ~= nil),
			tostring(okRandom),
			tostring(badAll == nil),
			tostring(reasonAll:find("unknown animation command", 1, true) ~= nil),
			tostring(src:find("AC.Animation:play", 1, true) ~= nil),
			tostring(src:find('UI.animations["star"]', 1, true) ~= nil),
			tostring(loadstring(src) ~= nil),
			tostring(model ~= nil and model:find('"name":"shine"', 1, true) ~= nil),
		}, "|")
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}

	want := "true|true|true|true|true|true|true|true|true|true|true|true"
	if got := lua.LVAsString(L.Get(-1)); got != want {
		t.Errorf("got %q, want %q", got, want)
	}
}

// TestActionCatalogKeepsTheReservedGotoVerb covers the two catalog edges the
// loader has to survive (SPEC.md §24.2): gopher-lua reserves `goto`, which
// `web.goto` uses as a verb key, and `page.gotoPage`'s parameter is `pageName`,
// not the editor's unrelated `page`.
func TestActionCatalogKeepsTheReservedGotoVerb(t *testing.T) {
	L := newLuaState(t)
	root := actionProject(t)
	L.SetGlobal("ROOT", lua.LString(root))

	err := L.DoString(`
		local action = require("lib.action")

		local catalog = action.catalog(ROOT)
		local web = catalog.web
		local page = catalog.page
		local ok = action.validate(catalog, {
			{command = "web.goto", params = {url = "https://kwik.example"}},
			{command = "page.gotoPage", params = {pageName = "page2"}},
		})

		return table.concat({
			tostring(web ~= nil and web["goto"] ~= nil),
			tostring(web ~= nil and web["_goto"] == nil),
			tostring(web ~= nil and web["goto"] ~= nil and web["goto"].url == ""),
			tostring(page ~= nil and page.gotoPage ~= nil and page.gotoPage.pageName == ""),
			tostring(page ~= nil and page.gotoPage ~= nil and page.gotoPage.page ~= nil),
			tostring(ok),
		}, "|")
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}

	want := "true|true|true|true|false|true"
	if got := lua.LVAsString(L.Get(-1)); got != want {
		t.Errorf("got %q, want %q", got, want)
	}
}

// TestSceneCommands covers the scene's `commands = { … }` list: inserting into
// the CLI's inline shape and the editor's shape, idempotence, and removal.
func TestSceneCommands(t *testing.T) {
	L := newLuaState(t)

	err := L.DoString(`
		local scene = require("lib.scene")

		local inline = "local sceneName = ...\nlocal scene = { components = { layers = { } }, commands = { } }\n"
		local a, added = scene.insert_command(inline, "play")
		local b, added2 = scene.insert_command(a, "stop")
		local c, added3 = scene.insert_command(b, "play") -- already there
		local names = table.concat(scene.parse_commands(c), ",")
		local removed = table.concat(scene.parse_commands(scene.remove_command(c, "play")), ",")

		local editor = "local model = {\n  components = { layers = { } },\n  commands = {   \"actEn\",   \"actJp\",   \"actWitch\",  },\n}\n"
		local editorRemoved = table.concat(scene.parse_commands(scene.remove_command(editor, "actJp")), ",")
		local editorAdded = table.concat(scene.parse_commands((scene.insert_command(editor, "actPt"))), ",")
		local missing = scene.remove_command(editor, "nope")

		return table.concat({
			tostring(added), tostring(added2), tostring(added3),
			names, removed, editorRemoved, editorAdded, tostring(missing == nil),
		}, "|")
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}

	want := "true|true|false|play,stop|stop|actEn,actWitch|actEn,actJp,actWitch,actPt|true"
	if got := lua.LVAsString(L.Get(-1)); got != want {
		t.Errorf("got %q, want %q", got, want)
	}
}
