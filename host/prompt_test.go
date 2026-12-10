package host

// host/prompt_test.go — the regression this primitive exists for.
//
// `kwik cloud login` could never read a typed key: the old Lua prompt ran
// `stty -echo; read` through kwik.exec, whose child gets /dev/null for stdin. These
// tests pin the two halves that fix it — a non-terminal stdin must say which flag
// works rather than return "", and the primitive must be registered so Lua can see it.

import (
	"os"
	"strings"
	"testing"

	lua "github.com/yuin/gopher-lua"
)

// TestPromptSecretNamesTheFlagOnNonTerminalStdin is the bug report in one assertion:
// a pipe must not produce an empty key and a vague "could not read the key".
func TestPromptSecretNamesTheFlagOnNonTerminalStdin(t *testing.T) {
	stdin, err := os.CreateTemp(t.TempDir(), "stdin")
	if err != nil {
		t.Fatal(err)
	}
	defer stdin.Close()

	old := os.Stdin
	os.Stdin = stdin
	t.Cleanup(func() { os.Stdin = old })

	L := newTestState(t)
	L.Push(L.NewFunction(promptSecretFn))
	L.Push(lua.LString("Polar licence key (input hidden): "))
	if err := L.PCall(1, 2, nil); err != nil {
		t.Fatalf("prompt_secret raised: %v", err)
	}

	if got := L.Get(1); got != lua.LNil {
		t.Fatalf("key = %v, want nil on a non-terminal stdin", got)
	}
	msg := L.Get(2).String()
	for _, want := range []string{"not a terminal", "--key-stdin"} {
		if !strings.Contains(msg, want) {
			t.Errorf("error message %q does not mention %q", msg, want)
		}
	}
}

// TestPromptSecretIsRegistered keeps the Lua side from silently losing the primitive:
// lib.cloud's caller calls kwik.prompt_secret unconditionally.
func TestPromptSecretIsRegistered(t *testing.T) {
	L := newTestState(t) // registers the real `kwik` table

	kwik := L.GetGlobal("kwik")
	tbl, isTbl := kwik.(*lua.LTable)
	if !isTbl {
		t.Fatalf("kwik global is %T, want table", kwik)
	}
	if fn, isFn := tbl.RawGetString("prompt_secret").(*lua.LFunction); !isFn {
		t.Fatalf("kwik.prompt_secret is %v, want a function", fn)
	}
}
