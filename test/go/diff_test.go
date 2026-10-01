package gotest

import (
	"testing"

	lua "github.com/yuin/gopher-lua"
)

// TestDiffUnified pins `lib.diff.unified` (ROADMAP 4.2): the shared line diff
// `layer diff` and `command diff` both print.
func TestDiffUnified(t *testing.T) {
	L := newLuaState(t)

	err := L.DoString(`
		local diff = require("lib.diff")
		local text, added, removed = diff.unified("a\nb\nc\n", "a\nx\nc\n", "here.lua", "there.lua", 3)
		return table.concat({
			text:find("--- here.lua", 1, true) and "1" or "0",
			text:find("+++ there.lua", 1, true) and "1" or "0",
			text:find("\n-b", 1, true) and "1" or "0",
			text:find("\n+x", 1, true) and "1" or "0",
			tostring(added),
			tostring(removed),
		}, "|")
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}

	want := "1|1|1|1|1|1"
	if got := lua.LVAsString(L.Get(-1)); got != want {
		t.Errorf("got  %q\nwant %q", got, want)
	}
}

// TestDiffUnifiedCollapsesLongRuns pins the ellipsis line a long unchanged run
// becomes, so a diff of two similar files stays readable.
func TestDiffUnifiedCollapsesLongRuns(t *testing.T) {
	L := newLuaState(t)

	err := L.DoString(`
		local diff = require("lib.diff")
		local a = {}
		local b = {}
		for i = 1, 40 do
			a[#a + 1] = "line " .. i
			b[#b + 1] = "line " .. i
		end
		b[20] = "changed"
		local text = diff.unified(table.concat(a, "\n"), table.concat(b, "\n"), "a", "b", 3)
		return tostring(text:find("unchanged line(s)", 1, true) ~= nil)
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}

	if got := lua.LVAsString(L.Get(-1)); got != "true" {
		t.Errorf("got %q, want true", got)
	}
}
