package host

import (
	"strings"
	"testing"

	lua "github.com/yuin/gopher-lua"
)

// frameLines is the only pure part of the host renderer, and the part a spec
// cannot reach: it turns a frame table into the lines bubbletea paints.
func TestFrameLinesRendersTheContract(t *testing.T) {
	L := lua.NewState()
	defer L.Close()

	chunk, err := L.LoadString(`
		return {
			title = "Step 2 of 3 · Environment",
			subtitle = "everything needed is present",
			body = {
				{ text = "ok   git", style = "ok" },
				{ text = "fail curl — install curl", style = "error" },
				"plain line",
			},
			footer = "enter next · q quit",
		}`)
	if err != nil {
		t.Fatalf("load: %v", err)
	}
	L.Push(chunk)
	if err := L.PCall(0, 1, nil); err != nil {
		t.Fatalf("call: %v", err)
	}
	frame, ok := L.Get(-1).(*lua.LTable)
	if !ok {
		t.Fatal("expected a frame table")
	}

	lines := frameLines(frame)
	joined := strings.Join(lines, "\n")
	for _, want := range []string{
		"Step 2 of 3 · Environment",
		"  everything needed is present",
		"  ✓ ok   git",
		"  ✗ fail curl — install curl",
		"  plain line",
		"  enter next · q quit",
	} {
		if !strings.Contains(joined, want) {
			t.Errorf("frame is missing %q\n---\n%s", want, joined)
		}
	}
}

func TestFrameLinesSurvivesAnEmptyFrame(t *testing.T) {
	L := lua.NewState()
	defer L.Close()
	frame := L.NewTable()
	if lines := frameLines(frame); len(lines) != 0 {
		t.Errorf("an empty frame renders %d lines, want 0", len(lines))
	}
}
