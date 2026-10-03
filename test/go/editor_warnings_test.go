package gotest

import (
	"testing"
)

// TestEditorWarningsIsAnArray: an empty `warnings` is `[]`, not `{}`.
//
// Lua cannot tell an empty array from an empty object, so the host encoder would
// emit {} for a command with no warnings. The session normalises it to [], which
// is what docs/EDITOR.md §7 shows and what a typed client expects. Reviewer P2
// on A.5.
func TestEditorWarningsIsAnArray(t *testing.T) {
	root := interactProject(t)

	code, responses := runEditorSession(t, root, `{"id":1,"cmd":"state"}`, editorSessionOptions{})
	if code != 0 {
		t.Fatalf("exit code = %d, want 0", code)
	}
	if len(responses) != 1 {
		t.Fatalf("got %d responses, want 1", len(responses))
	}
	if _, ok := responses[0].Warnings.([]any); !ok {
		t.Fatalf("empty warnings decoded as %T (%v), want an array", responses[0].Warnings, responses[0].Warnings)
	}
}
