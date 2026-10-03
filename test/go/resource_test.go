package gotest

import (
	"strings"
	"testing"

	lua "github.com/yuin/gopher-lua"
)

// TestResourceRead: kwik.resource.read returns the embedded share/ resource and
// reports a diagnosed miss (nil, err) for an unknown name, an escaping name and
// an empty name. The bundled create_layered_psd.py is what `kwik psd new`
// extracts, so its presence and non-emptiness are the contract (SPEC.md §4.1).
func TestResourceRead(t *testing.T) {
	L := newLuaState(t)

	err := L.DoString(`
		local content, cerr = kwik.resource.read("create_layered_psd.py")
		local missing, merr = kwik.resource.read("no-such-resource.txt")
		local escape, eerr = kwik.resource.read("../embed.go")
		local empty, zerr = kwik.resource.read("")
		return table.concat({
			type(content), content and #content or 0, tostring(cerr),
			tostring(missing), tostring(merr ~= nil and merr ~= ""),
			tostring(escape), tostring(eerr ~= nil and eerr ~= ""),
			tostring(empty), tostring(zerr ~= nil and zerr ~= ""),
		}, "|")
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}

	got := lua.LVAsString(L.Get(-1))
	parts := strings.Split(got, "|")
	if len(parts) != 9 {
		t.Fatalf("unexpected probe result %q", got)
	}

	if parts[0] != "string" {
		t.Errorf("resource.read type = %q, want string", parts[0])
	}
	if parts[1] == "0" || parts[1] == "false" {
		t.Errorf("the bundled script is empty (size %q)", parts[1])
	}
	if parts[2] != "nil" {
		t.Errorf("resource.read of the bundled script raised: %q", parts[2])
	}

	for i, name := range []string{"missing", "escaping", "empty"} {
		base := 3 + i*2
		if parts[base] != "nil" {
			t.Errorf("%s name: first value = %q, want nil", name, parts[base])
		}
		if parts[base+1] != "true" {
			t.Errorf("%s name: expected a non-empty error string, got %q", name, parts[base+1])
		}
	}
}

// TestResourceReadContent pins a recognizable line of the bundled script, so a
// future change that swaps the file's contents is caught.
func TestResourceReadContent(t *testing.T) {
	L := newLuaState(t)
	if err := L.DoString(`
		local content = kwik.resource.read("create_layered_psd.py")
		return tostring(content:find("def create_psd_from_yaml", 1, true) ~= nil)
	`); err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got != "true" {
		t.Errorf("the bundled script does not define create_psd_from_yaml (got %q)", got)
	}
}
