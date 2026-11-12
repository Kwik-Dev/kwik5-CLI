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

// terminalSize must not be a hardcoded 80x24: under `go test` there is no terminal,
// so the fallback is what gets exercised, and the point is that it is a *fallback*.
func TestTerminalSizeFallsBackWithoutATTY(t *testing.T) {
	L := lua.NewState()
	defer L.Close()
	Register(L, Options{})

	if err := L.DoString(`
		local size = kwik.tui.size()
		assert(type(size) == "table", "size is " .. type(size))
		assert(size.w > 0 and size.h > 0, "size must be positive")
		assert(size.w == 80 or size.w > 80, "a fallback of 80 or a real width")
	`); err != nil {
		t.Fatalf("lua: %v", err)
	}
}
