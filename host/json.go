package host

import (
	"bytes"
	"encoding/json"
	"fmt"
	"strings"

	lua "github.com/yuin/gopher-lua"
)

// jsonEncodeFn implements kwik.json_encode(value) -> string | nil, err.
func jsonEncodeFn(L *lua.LState) int {
	data, err := json.Marshal(fromLua(L.Get(1)))
	if err != nil {
		return fail(L, "%v", err)
	}
	return ok(L, lua.LString(string(data)))
}

// jsonCanonicalFn implements kwik.json_canonical(text) -> string | nil, err.
//
// The canonical form a signature is computed over: RFC 8785 in the subset this
// repo needs — object keys sorted, no insignificant whitespace, no HTML
// escaping. Numbers keep the text they arrived with (decoded as json.Number), so
// "1" is never re-rendered as "1.0": the seal signs these bytes, and every byte
// has to be reproducible on another machine, in another language, years later.
//
// Deliberately not full JCS: exponent/shortest-round-trip number formatting and
// key sorting by UTF-16 code units are only guaranteed for what our documents
// contain (integers and ASCII keys). Anything else is refused by the caller, not
// silently mangled here (`docs/provenance-plan.md` §3).
func jsonCanonicalFn(L *lua.LState) int {
	dec := json.NewDecoder(strings.NewReader(L.CheckString(1)))
	dec.UseNumber()

	var v any
	if err := dec.Decode(&v); err != nil {
		return fail(L, "%v", err)
	}
	if dec.More() {
		return fail(L, "trailing data after the JSON value")
	}

	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(v); err != nil {
		return fail(L, "%v", err)
	}
	return ok(L, lua.LString(strings.TrimRight(buf.String(), "\n")))
}

// jsonCanonicalOmitFn implements
// kwik.json_canonical_omit(text, {names...}) -> string | nil, err.
//
// The canonical form of a document *minus* some top-level keys, computed on the JSON text rather
// than on a round-tripped Lua table.
//
// Why it exists: Lua cannot tell `[]` from `{}` — an empty array decodes to an empty table and
// re-encodes as an object — so a document signed elsewhere (the cloud signs `"render": []` on a book
// with no attested renders) failed verification with "the signature does not match this document".
// The bug was invisible until a real cloud document arrived, because every document the CLI builds
// itself has non-empty arrays everywhere. Working from the text keeps `[]` as `[]`.
func jsonCanonicalOmitFn(L *lua.LState) int {
	dec := json.NewDecoder(strings.NewReader(L.CheckString(1)))
	dec.UseNumber()

	var raw any
	if err := dec.Decode(&raw); err != nil {
		return fail(L, "%v", err)
	}
	if dec.More() {
		return fail(L, "trailing data after the JSON value")
	}
	object, isObject := raw.(map[string]any)
	if !isObject {
		return fail(L, "not a JSON object")
	}
	// Optional third argument: descend into that key first. A response envelope
	// `{document, doc_sha256, …}` must sign and verify exactly as the `document` subtree was
	// signed, so the caller names it rather than the CLI re-encoding a table.
	target := object
	if under := L.Get(3); under != lua.LNil {
		nested, isObject := object[lua.LVAsString(under)].(map[string]any)
		if !isObject {
			return fail(L, "no object at %q", lua.LVAsString(under))
		}
		target = nested
	}

	if names := L.Get(2); names != lua.LNil {
		tbl := L.CheckTable(2)
		for i := 1; i <= tbl.Len(); i++ {
			delete(target, lua.LVAsString(tbl.RawGetInt(i)))
		}
	}

	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(target); err != nil {
		return fail(L, "%v", err)
	}
	return ok(L, lua.LString(strings.TrimRight(buf.String(), "\n")))
}

// jsonDecodeFn implements kwik.json_decode(string) -> value | nil, err.
func jsonDecodeFn(L *lua.LState) int {
	var v any
	if err := json.Unmarshal([]byte(L.CheckString(1)), &v); err != nil {
		return fail(L, "%v", err)
	}
	return ok(L, toLua(L, v))
}

// fromLua converts a Lua value into something encoding/json understands.
// A table is encoded as an array when its keys are exactly 1..n, otherwise as
// an object; an empty table becomes {} (the common case for manifests).
func fromLua(v lua.LValue) any {
	switch t := v.(type) {
	case *lua.LNilType:
		return nil
	case lua.LBool:
		return bool(t)
	case lua.LNumber:
		return float64(t)
	case lua.LString:
		return string(t)
	case *lua.LTable:
		maxN, count := 0, 0
		isArray := true
		t.ForEach(func(k, _ lua.LValue) {
			count++
			n, isNum := k.(lua.LNumber)
			if !isNum {
				isArray = false
				return
			}
			i := int(n)
			if float64(i) != float64(n) || i < 1 {
				isArray = false
				return
			}
			if i > maxN {
				maxN = i
			}
		})
		if count == 0 {
			return map[string]any{}
		}
		if isArray && maxN == count {
			arr := make([]any, 0, maxN)
			for i := 1; i <= maxN; i++ {
				arr = append(arr, fromLua(t.RawGetInt(i)))
			}
			return arr
		}
		obj := make(map[string]any, count)
		t.ForEach(func(k, val lua.LValue) {
			obj[lua.LVAsString(k)] = fromLua(val)
		})
		return obj
	default:
		return fmt.Sprintf("%v", v)
	}
}

// toLua converts a decoded JSON value into a Lua value.
func toLua(L *lua.LState, v any) lua.LValue {
	switch t := v.(type) {
	case nil:
		return lua.LNil
	case bool:
		return lua.LBool(t)
	case float64:
		return lua.LNumber(t)
	case int:
		return lua.LNumber(t)
	case int64:
		return lua.LNumber(t)
	case string:
		return lua.LString(t)
	case []any:
		tbl := L.NewTable()
		for i, item := range t {
			tbl.RawSetInt(i+1, toLua(L, item))
		}
		return tbl
	case map[string]any:
		tbl := L.NewTable()
		for k, item := range t {
			tbl.RawSetString(k, toLua(L, item))
		}
		return tbl
	default:
		return lua.LString(fmt.Sprintf("%v", t))
	}
}
