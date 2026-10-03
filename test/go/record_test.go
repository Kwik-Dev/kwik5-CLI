package gotest

import (
	"testing"

	lua "github.com/yuin/gopher-lua"
)

// runTestCommand drives the real `kwik test` dispatch and returns its exit code.
func runTestCommand(t *testing.T, argv ...string) int {
	t.Helper()
	L := newLuaState(t, argv...)
	err := L.DoString(`
		local cli = require("cli")
		return cli.main(kwik.args())
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	return int(lua.LVAsNumber(L.Get(-1)))
}

// TestTestRecordExportsItsFlagsToTheEnvironment is the ROADMAP 3.3 wiring
// contract (SPEC.md §25.11): `--record`/`--record-fps`/`--record-hold` must set
// KWIK_E2E_RECORD / _FPS / _HOLD before the specs load, since
// `test/e2e/e2e_support.lua` reads them and never sees `ctx`. The spec under
// test/go/testdata asserts the values, so a wrong value fails the run.
func TestTestRecordExportsItsFlagsToTheEnvironment(t *testing.T) {
	code := runTestCommand(t, "test", "testdata/record_env_spec.lua",
		"--record", "--record-fps", "10", "--record-hold", "3",
		"--lunatest", "../../test/lunatest.lua")
	if code != 0 {
		t.Fatalf("kwik test --record exit = %d, want 0 (the spec asserts the env vars)", code)
	}
}

// TestTestRecordDefaultsAreFifteenAndTwo pins the defaults SPEC §25.11 names
// (fps 15, hold 2 s): without them the spec would see the values it asserts.
func TestTestRecordDefaultsAreFifteenAndTwo(t *testing.T) {
	code := runTestCommand(t, "test", "testdata/record_env_defaults_spec.lua",
		"--record",
		"--lunatest", "../../test/lunatest.lua")
	if code != 0 {
		t.Fatalf("kwik test --record exit = %d, want 0 (the spec asserts the defaults)", code)
	}
}

// TestTestRecordRejectsABadFlagValue — a non-numeric value is a usage error
// (exit 1) before any spec runs.
func TestTestRecordRejectsABadFlagValue(t *testing.T) {
	code := runTestCommand(t, "test", "testdata/record_env_spec.lua",
		"--record", "--record-fps", "abc",
		"--lunatest", "../../test/lunatest.lua")
	if code != 1 {
		t.Fatalf("bad --record-fps exit = %d, want 1", code)
	}
}
