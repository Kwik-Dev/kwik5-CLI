package host

import (
	"encoding/json"
	"fmt"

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
