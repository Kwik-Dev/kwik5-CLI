package gotest

import (
	"encoding/json"
	"path/filepath"
	"testing"
)

// TestDoctorJSON: `doctor --json` emits one machine-readable document, with a
// check per item, and still exits 2 when something failed (ISSUES #8).
func TestDoctorJSON(t *testing.T) {
	root := scaffoldProject(t)

	code, out := runCLI(t, "doctor", root, "--offline", "--json")

	var got struct {
		OK       bool `json:"ok"`
		Failures int  `json:"failures"`
		Checks   []struct {
			Name    string          `json:"name"`
			Status  string          `json:"status"`
			Message string          `json:"message"`
			Notes   json.RawMessage `json:"notes"`
			Offline bool            `json:"offline"`
		} `json:"checks"`
	}
	if err := json.Unmarshal([]byte(out), &got); err != nil {
		t.Fatalf("doctor --json is not JSON: %v (%q)", err, out)
	}
	if len(got.Checks) == 0 {
		t.Fatal("expected at least one check")
	}
	if got.Failures == 0 {
		t.Fatal("expected a failed check: the scaffold project has no modules")
	}
	if got.OK {
		t.Error("ok = true with a failure")
	}
	if code != 2 {
		t.Errorf("exit code = %d, want 2", code)
	}

	byName := map[string]string{}
	for _, c := range got.Checks {
		byName[c.Name] = c.Status
	}
	for _, name := range []string{"git", "curl", "simulator", "main.lua", "modules", "skins", "channels"} {
		if _, ok := byName[name]; !ok {
			t.Errorf("missing check %q (got %v)", name, byName)
		}
	}
	if byName["modules"] != "fail" {
		t.Errorf("modules status = %q, want fail", byName["modules"])
	}
}

// TestUpdateJSONDryRun: `update --json --dry-run` reports the plan as JSON and
// writes nothing (ISSUES #8).
func TestUpdateJSONDryRun(t *testing.T) {
	root := scaffoldProject(t)
	manifestBefore := mustRead(t, filepath.Join(root, ".kwik", "project.json"))

	code, out := runCLI(t, "update", root, "--dry-run", "--json")
	if code != 0 {
		t.Fatalf("exit code = %d, want 0", code)
	}

	var got struct {
		Project string `json:"project"`
		DryRun  bool   `json:"dryRun"`
		Before  string `json:"before"`
		After   string `json:"after"`
		Updated bool   `json:"updated"`
	}
	if err := json.Unmarshal([]byte(out), &got); err != nil {
		t.Fatalf("update --json is not JSON: %v (%q)", err, out)
	}
	if !got.DryRun {
		t.Error("dryRun = false, want true")
	}
	if got.Updated {
		t.Error("updated = true on a dry run")
	}
	if after := mustRead(t, filepath.Join(root, ".kwik", "project.json")); after != manifestBefore {
		t.Error("dry run modified the manifest")
	}
}

// TestVersionReportsTheLuaRuntime: `kwik version` reports both versions the
// binary embeds — the CLI's own and the Lua runtime's `_VERSION` (ISSUES #10).
func TestVersionReportsTheLuaRuntime(t *testing.T) {
	code, out := runCLI(t, "version", "--json")
	if code != 0 {
		t.Fatalf("exit code = %d, want 0", code)
	}

	var got struct {
		CLI string `json:"cli"`
		Lua string `json:"lua"`
	}
	if err := json.Unmarshal([]byte(out), &got); err != nil {
		t.Fatalf("version --json is not JSON: %v (%q)", err, out)
	}
	if got.CLI == "" {
		t.Error("cli version is empty")
	}
	if got.Lua != "Lua 5.1" {
		t.Errorf("lua = %q, want the embedded runtime's _VERSION (Lua 5.1)", got.Lua)
	}
}
