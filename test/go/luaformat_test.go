package gotest

import (
	"strings"
	"testing"

	lua "github.com/yuin/gopher-lua"
)

// The editor formats every Lua file it renders (kwik/editor/util.lua, saveLua):
// CRLF normalized, every blank line collapsed away, then re-indented two spaces
// per level by Metalua's formatter. lib.luaformat is the CLI's half of that
// contract; this pins the observable shape, including the one thing the
// line-based indenter must never rewrite: the inside of a long string.
func TestLuaFormatMirrorsSaveLua(t *testing.T) {
	L := newLuaState(t)

	err := L.DoString(`
		local f = require("lib.luaformat")

		local out = {}

		out.collapsed = f.collapse_blank_lines("a\n\n\nb\r\nc\n")

		out.indented = f.indent("local t = {\na = 1,\nb = {\nc = 2,\n},\n}\n")

		-- ActionCommand.model = [[ … ]] is data: indentation inside it is content
		out.long = f.indent('ActionCommand.model = [[\n{"a":  1,\n\n  "b": 2}\n]]\nreturn ActionCommand\n')

		-- blank lines go even inside the long string, exactly like saveLua
		out.long_blank = f.format('ActionCommand.model = [[\n{"a":  1,\n\n  "b": 2}\n]]\n')

		out.formatted = f.format("local t = {\n\n\n  a = 1,\n}\n")

		-- braces/keywords inside strings and comments must not move the depth
		out.comments = f.indent("-- end } ]]\nlocal x = 1 -- } end\n")

		out.nested = f.indent("function M:run()\nif self.x then\nreturn 1\nelseif self.y then\nreturn 2\nelse\nreturn 3\nend\nend\n")

		-- idempotent: the editor re-saves files it already formatted
		out.again = f.format(out.formatted)

		-- a keyword used as a field name or table key is not a block token
		out.field = f.indent("local x = t.end\nlocal y = { do = 1, then = 2 }\nreturn x, y\n")

		-- a whitespace-only line is not a blank line for the "\n\n+" -> "\n"
		-- collapse, and Metalua leaves it verbatim: an editor-saved file still
		-- carries four-space lines
		out.blankish = f.format("local a = 1\n    \nlocal b = 2\n")

		out.valid = tostring(loadstring(out.nested) ~= nil)

		return out
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}

	tbl, ok := L.Get(-1).(*lua.LTable)
	if !ok {
		t.Fatalf("expected a table, got %s", L.Get(-1).Type())
	}
	get := func(key string) string {
		return lua.LVAsString(tbl.RawGetString(key))
	}

	cases := []struct{ key, want string }{
		{"collapsed", "a\nb\nc\n"},
		{"indented", "local t = {\n  a = 1,\n  b = {\n    c = 2,\n  },\n}\n"},
		{"long", "ActionCommand.model = [[\n{\"a\":  1,\n\n  \"b\": 2}\n]]\nreturn ActionCommand\n"},
		{"long_blank", "ActionCommand.model = [[\n{\"a\":  1,\n  \"b\": 2}\n]]\n"},
		{"formatted", "local t = {\n  a = 1,\n}\n"},
		{"comments", "-- end } ]]\nlocal x = 1 -- } end\n"},
		{"nested", "function M:run()\n  if self.x then\n    return 1\n  elseif self.y then\n    return 2\n  else\n    return 3\n  end\nend\n"},
		{"field", "local x = t.end\nlocal y = { do = 1, then = 2 }\nreturn x, y\n"},
		{"blankish", "local a = 1\n    \nlocal b = 2\n"},
		{"valid", "true"},
	}
	for _, c := range cases {
		if got := get(c.key); got != c.want {
			t.Errorf("%s =\n%q\nwant\n%q", c.key, got, c.want)
		}
	}
	if got, want := get("again"), get("formatted"); got != want {
		t.Errorf("format is not idempotent:\n%q\nvs\n%q", got, want)
	}
}

// A formatted render must still be valid Lua: the indenter works line by line,
// so a regression here would show up as generated modules that will not load.
func TestLuaFormatKeepsRenderedActionLoadable(t *testing.T) {
	L := newLuaState(t)
	root := actionProject(t)
	L.SetGlobal("ROOT", lua.LString(root))

	err := L.DoString(`
		local action = require("lib.action")

		local src = action.render(ROOT, "shine", {
			{command = "animation.play", params = {target = "star"}},
		})

		return table.concat({
			tostring(src ~= nil),
			tostring(src:find("\n\n", 1, true) == nil),
			tostring(src:find("\n    AC.Animation:play", 1, true) ~= nil),
			tostring(loadstring(src) ~= nil),
			tostring(action.model_from_module(src):find('"name":"shine"', 1, true) ~= nil),
		}, "|")
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	want := "true|true|true|true|true"
	if got := lua.LVAsString(L.Get(-1)); got != want {
		t.Errorf("got %q, want %q", got, want)
	}

	if strings.Contains(lua.LVAsString(L.Get(-1)), "false") {
		t.Fatal("formatted render lost a property")
	}
}
