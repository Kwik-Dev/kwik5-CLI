package gotest

import (
	"fmt"
	"path/filepath"
	"testing"

	lua "github.com/yuin/gopher-lua"
)

// releaseDiagnosis patches lib.shell.run so the GitHub API answer is canned,
// then asks lib.release what went wrong. The result is a `|`-joined string so a
// single Lua return carries all three values.
func releaseDiagnosis(t *testing.T, script string, apiCode int, apiBody string) []string {
	t.Helper()
	root := t.TempDir()
	mustWriteLua(t, filepath.Join(root, "update_kwik.sh"), script)

	L := newLuaState(t)

	chunk := fmt.Sprintf(`
		local shell = require("lib.shell")
		shell.run = function(cmd, opts)
			return %d, %q, ""
		end
		local release = require("lib.release")
		return release.diagnose_install_failure(%q)
	`, apiCode, apiBody, root)

	if err := L.DoString(chunk); err != nil {
		t.Fatalf("lua error: %v", err)
	}

	var out []string
	for i := 1; i <= 3; i++ {
		v := L.Get(i)
		if v == lua.LNil {
			out = append(out, "")
			continue
		}
		out = append(out, lua.LVAsString(v))
	}
	return out
}

const assetBody = `{"tag_name":"20260518-1743","assets":[{"name":"kwik5-plugin.tgz"}]}`
const noAssetBody = `{"tag_name":"20260518-1743","assets":[]}`

// TestReleaseDiagnosisUnreachableAPI: a curl failure is a network failure, so
// it earns exit code 4 (ISSUES #3).
func TestReleaseDiagnosisUnreachableAPI(t *testing.T) {
	got := releaseDiagnosis(t, "curl kwik5-plugin.tgz\n", 1, "")
	if got[0] == "" {
		t.Fatal("expected a reason for an unreachable API")
	}
	if got[2] != "4" {
		t.Errorf("code = %q, want 4 (reason %q)", got[2], got[0])
	}
}

// TestReleaseDiagnosisNoAsset: a release without the plugin tarball is its own
// failure, exit code 5, not a generic install failure (ISSUES #3).
func TestReleaseDiagnosisNoAsset(t *testing.T) {
	got := releaseDiagnosis(t, "curl kwik5-plugin.tgz\n", 0, noAssetBody)
	if got[2] != "5" {
		t.Errorf("code = %q, want 5 (reason %q)", got[2], got[0])
	}
	if got[0] == "" {
		t.Error("expected the release tag in the reason")
	}
}

// TestReleaseDiagnosisAssetNameMismatch: the template asking for an old asset
// name stays a generic install failure (8), because the release is fine.
func TestReleaseDiagnosisAssetNameMismatch(t *testing.T) {
	got := releaseDiagnosis(t, "curl plugin-kwik.tgz\n", 0, assetBody)
	if got[2] != "8" {
		t.Errorf("code = %q, want 8 (reason %q)", got[2], got[0])
	}
	if got[0] == "" {
		t.Error("expected the asset-name mismatch reason")
	}
}

// TestReleaseDiagnosisHealthy: nothing to add when the release publishes the
// asset the script wants.
func TestReleaseDiagnosisHealthy(t *testing.T) {
	got := releaseDiagnosis(t, "curl kwik5-plugin.tgz\n", 0, assetBody)
	if got[0] != "" || got[1] != "" || got[2] != "" {
		t.Errorf("expected no diagnosis, got %#v", got)
	}
}
