package host

import (
	"reflect"
	"testing"

	lua "github.com/yuin/gopher-lua"
)

func TestFromLuaScalars(t *testing.T) {
	L := lua.NewState()
	t.Cleanup(L.Close)

	cases := []struct {
		name string
		in   lua.LValue
		want any
	}{
		{"nil", lua.LNil, nil},
		{"true", lua.LTrue, true},
		{"false", lua.LFalse, false},
		{"number", lua.LNumber(2), float64(2)},
		{"string", lua.LString("x"), "x"},
	}
	for _, c := range cases {
		if got := fromLua(c.in); !reflect.DeepEqual(got, c.want) {
			t.Errorf("%s: fromLua = %#v, want %#v", c.name, got, c.want)
		}
	}
}

func TestFromLuaArrayVsObject(t *testing.T) {
	L := lua.NewState()
	t.Cleanup(L.Close)

	array := L.NewTable()
	array.RawSetInt(1, lua.LString("a"))
	array.RawSetInt(2, lua.LString("b"))
	if got := fromLua(array); !reflect.DeepEqual(got, []any{"a", "b"}) {
		t.Errorf("array = %#v, want [a b]", got)
	}

	obj := L.NewTable()
	obj.RawSetString("tag", lua.LString("v1"))
	if got := fromLua(obj); !reflect.DeepEqual(got, map[string]any{"tag": "v1"}) {
		t.Errorf("object = %#v, want map[tag:v1]", got)
	}

	// A sparse table is an object, not an array: manifests are safer as objects.
	sparse := L.NewTable()
	sparse.RawSetInt(1, lua.LString("a"))
	sparse.RawSetInt(3, lua.LString("c"))
	got, isMap := fromLua(sparse).(map[string]any)
	if !isMap {
		t.Fatalf("sparse table encoded as %#v, want an object", fromLua(sparse))
	}
	if len(got) != 2 {
		t.Errorf("sparse object has %d keys, want 2", len(got))
	}

	// An empty table is an empty object.
	if got := fromLua(L.NewTable()); !reflect.DeepEqual(got, map[string]any{}) {
		t.Errorf("empty table = %#v, want map[]", got)
	}
}

// TestToLuaRoundTrip covers the types a manifest uses. Note that a
// nil-valued key cannot appear here: Lua tables cannot hold nil, so such a key
// is gone before Go ever sees it (see TestNilValuedKeysAreDropped).
func TestToLuaRoundTrip(t *testing.T) {
	L := lua.NewState()
	t.Cleanup(L.Close)

	original := map[string]any{
		"project": "T",
		"version": float64(1),
		"ok":      true,
		"files":   []any{"a", "b"},
		"nested":  map[string]any{"tag": "v1"},
	}

	back := fromLua(toLua(L, original))
	if !reflect.DeepEqual(back, original) {
		t.Errorf("round trip = %#v, want %#v", back, original)
	}
}

// TestJSONFunctions exercises the Lua-facing contract, including the
// multi-return error convention.
func TestJSONFunctions(t *testing.T) {
	L := newTestState(t)

	if err := L.DoString(`
		local value = { project = "T", files = { "a", "b" } }
		local encoded = kwik.json_encode(value)
		local decoded = kwik.json_decode(encoded)
		return string.format("%s|%s|%s", encoded, decoded.project, table.concat(decoded.files, ","))
	`); err != nil {
		t.Fatalf("lua error: %v", err)
	}

	want := `{"files":["a","b"],"project":"T"}|T|a,b`
	if got := lua.LVAsString(L.Get(-1)); got != want {
		t.Errorf("got %q, want %q", got, want)
	}

	// Invalid JSON must return (nil, message), not raise.
	if err := L.DoString(`
		local value, err = kwik.json_decode("{not json")
		if value ~= nil then return "expected nil" end
		if type(err) ~= "string" then return "expected an error string" end
		return "ok"
	`); err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got != "ok" {
		t.Errorf("json_decode error handling: %s", got)
	}
}

// TestNilValuedKeysAreDropped documents Lua's rule that a table cannot hold
// nil, so a nil-valued manifest field never reaches the encoder at all.
func TestNilValuedKeysAreDropped(t *testing.T) {
	L := newTestState(t)

	if err := L.DoString(`
		return kwik.json_encode({ a = 1, b = nil, c = "x" })
	`); err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got != `{"a":1,"c":"x"}` {
		t.Errorf("got %s, want {\"a\":1,\"c\":\"x\"}", got)
	}
}
