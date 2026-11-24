package gotest

import (
	"encoding/json"
	"strings"
	"testing"
)

// TestTestRunnerLeavesNoGlobalBroken pins the invariant behind the 36 recipe-spec
// failures found on 2026-11-24: a spec captures a command's output by swapping the
// global `print` (and io.write/io.read) and putting it back. gopher-lua
// mis-assigns a multi-target assignment that mixes a global with a table field, so
// `print, io.write = a, b` left `print` holding the `io` table — and every recipe
// spec that calls print("") afterwards failed with "attempt to call a non-function
// object", for no reason of its own.
//
// Two things must hold, and this test fails if either regresses:
//
//   - the helpers restore one statement per target, so `kwik test` reports no
//     leaked globals;
//   - the runner repairs and names a leak anyway, so one bad spec cannot poison
//     the suites that run after it.
func TestTestRunnerLeavesNoGlobalBroken(t *testing.T) {
	code, out := runCLI(t, "test",
		"../../test/internal/tui", "../../test/internal/skill", "../../test/internal/install",
		"--lunatest", "../../test/lunatest.lua", "--json")

	// leaked_globals is an empty Lua table when nothing leaked, which the encoder
	// writes as {} rather than [], so the raw text is what gets checked.
	var got struct {
		Passed int             `json:"passed"`
		Failed int             `json:"failed"`
		Errors int             `json:"errors"`
		Leaked json.RawMessage `json:"leaked_globals"`
		Specs  []string        `json:"specs"`
	}
	if err := json.Unmarshal([]byte(lastJSONLine(out)), &got); err != nil {
		t.Fatalf("kwik test --json is not JSON: %v (%q)", err, out)
	}
	if code != 0 {
		t.Fatalf("exit = %d, want 0 (failed=%d errors=%d leaked=%v)",
			code, got.Failed, got.Errors, got.Leaked)
	}
	if got.Passed == 0 {
		t.Fatalf("no spec ran (%q)", out)
	}
	if leaked := strings.TrimSpace(string(got.Leaked)); leaked != "" && leaked != "{}" && leaked != "[]" {
		t.Errorf("specs left a global broken: %s\n"+
			"the capture helper must restore print/io.write/io.read one statement each "+
			"(gopher-lua mis-assigns a mixed global+field multi-assignment)", leaked)
	}
}

// lastJSONLine returns the last non-empty line, which is where `--json` puts the
// document (the suites' own output precedes it).
func lastJSONLine(out string) string {
	last := ""
	start := 0
	for i := 0; i <= len(out); i++ {
		if i == len(out) || out[i] == '\n' {
			if line := out[start:i]; len(line) > 0 && line[len(line)-1] == '\r' {
				last = line[:len(line)-1]
			} else if len(line) > 0 {
				last = line
			}
			start = i + 1
		}
	}
	return last
}
