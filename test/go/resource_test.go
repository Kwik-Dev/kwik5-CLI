package gotest

import (
	"strings"
	"testing"

	lua "github.com/yuin/gopher-lua"
)

// TestResourceRead: kwik.resource.read returns an embedded share/ resource and
// reports a diagnosed miss (nil, err) for an unknown name, an escaping name and
// an empty name.
//
// The file probed is the embedded PSD writer, which lives in the script set
// (`share/scripts/`, D19) rather than at the bundle root: `kwik psd new` and
// `kwik script run` both reach it through the manifest, so its presence and
// non-emptiness under that name are the contract (SPEC.md §4.1, §27.4).
func TestResourceRead(t *testing.T) {
	L := newLuaState(t)

	err := L.DoString(`
		local content, cerr = kwik.resource.read("scripts/create_layered_psd.py")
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

// TestResourceReadContent pins what makes this the *right* writer, so a future
// change that swaps the file's contents is caught.
//
// `create_layered_psd.py` shipped twice: a 188-line copy at the bundle root and
// the template's 752-line program. They are different programs — only the long
// one does fit_to, extend (edge|mirror) and the caption scrim — and extracting
// the short one produced a PSD with no overscan in every book
// (docs/script-coverage.md §6.1, D19). Pinning `fit_to` and `extend` fails the
// swap; the old marker (`def create_psd_from_yaml`) existed only in the short
// copy, so it was pinning the defect.
func TestResourceReadContent(t *testing.T) {
	L := newLuaState(t)
	if err := L.DoString(`
		local content = kwik.resource.read("scripts/create_layered_psd.py")
		local has_fit = content:find("fit_to", 1, true) ~= nil
		local has_extend = content:find('extend not in ("edge", "mirror")', 1, true) ~= nil
		local has_chroma = content:find("def chroma_key", 1, true) ~= nil
		return tostring(has_fit and has_extend and has_chroma)
	`); err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got != "true" {
		t.Errorf("the embedded PSD writer lacks fit_to/extend/chroma_key — the 188-line copy is back (got %q)", got)
	}
}
