package gotest

import (
	"path/filepath"
	"strings"
	"testing"
)

// TestNewGitKeepRenamesTheTemplateRemote covers ISSUES #9: `--git keep` keeps
// the template's history, whose only remote is the template. Renaming `origin`
// to `template` keeps it reachable without letting a `git push` target it.
func TestNewGitKeepRenamesTheTemplateRemote(t *testing.T) {
	stub := newInstallStub(t, []stubRelease{{tag: "20260518-1743", asset: true}},
		pluginTGZ(t), sourceTGZ(t))
	serveReleaseFromStub(t, stub)

	template := localTemplateRepo(t)
	root := filepath.Join(t.TempDir(), "Kept")

	run := runInstall(t, filepath.Join(t.TempDir(), "Skins"), nil,
		"new", "Kept", "--dir", root, "--template", template,
		"--no-modules", "--no-exporter", "--git", "keep")
	if run.code != 0 {
		t.Fatalf("exit code = %d, want 0 (stderr %q)", run.code, run.err)
	}

	remotes := runGit(t, root, "remote")
	if !strings.Contains(remotes, "template") {
		t.Errorf("git remote = %q, want a 'template' remote", remotes)
	}
	if strings.Contains(remotes, "origin") {
		t.Errorf("git remote = %q, want no 'origin' pointing at the template", remotes)
	}

	// The history is kept: the template's own single commit, not a fresh one.
	if got := strings.TrimSpace(runGit(t, root, "rev-list", "--count", "HEAD")); got != "1" {
		t.Errorf("git rev-list --count HEAD = %q, want the template's one commit kept", got)
	}
	url := strings.TrimSpace(runGit(t, root, "remote", "get-url", "template"))
	if url != template {
		t.Errorf("template remote url = %q, want the template path %q", url, template)
	}
}

// TestNewGitignoresTheExporterBundle covers ISSUES #16: the ~25 MiB .ccx must not
// be committed, and a later (or refreshed) bundle must not dirty the tree.
func TestNewGitignoresTheExporterBundle(t *testing.T) {
	stub := newInstallStub(t, []stubRelease{{tag: "20260518-1743", asset: true}},
		pluginTGZ(t), sourceTGZ(t))
	serveReleaseFromStub(t, stub)

	template := localTemplateRepo(t)
	root := filepath.Join(t.TempDir(), "NoExporter")

	run := runInstall(t, filepath.Join(t.TempDir(), "Skins"), nil,
		"new", "NoExporter", "--dir", root, "--template", template,
		"--no-modules", "--no-exporter")
	if run.code != 0 {
		t.Fatalf("exit code = %d, want 0 (stderr %q)", run.code, run.err)
	}

	ignore := mustRead(t, filepath.Join(root, ".gitignore"))
	for _, line := range []string{"UXP/*.ccx", ".kwik/logs/"} {
		if !strings.Contains(ignore, line) {
			t.Errorf(".gitignore = %q, want %q", ignore, line)
		}
	}

	// A bundle that appears after creation (a hand install or `update
	// --exporter`) is ignored, so `git status` stays clean.
	ccx := filepath.Join(root, "UXP", "com.kwiksher.kwik5.exporter_PS.ccx")
	mustWriteLua(t, ccx, "not really a bundle")
	if got := runGit(t, root, "check-ignore", "UXP/com.kwiksher.kwik5.exporter_PS.ccx"); got == "" {
		t.Error("the .ccx bundle is not ignored")
	}
	if got := strings.TrimSpace(runGit(t, root, "status", "--porcelain")); got != "" {
		t.Errorf("git status is dirty after the bundle appeared: %q", got)
	}
}

// TestNewForceSurvivesAStaleInstallerScript pins ISSUES #22: the default install
// path is native and never executes update_kwik.sh, so merging into a project
// whose script is stale (the old asset name) no longer breaks module install.
// The stale script is kept, since a merge is additive.
func TestNewForceSurvivesAStaleInstallerScript(t *testing.T) {
	stub := newInstallStub(t, []stubRelease{{tag: "20260518-1743", asset: true}},
		pluginTGZ(t), sourceTGZ(t))
	serveReleaseFromStub(t, stub)

	template := localTemplateRepo(t)
	target := t.TempDir()

	// A project from before the asset-name fix: the script would fail if run.
	mustWriteLua(t, filepath.Join(target, "README.md"), "mine\n")
	stale := "#!/bin/sh\necho 'stale installer' >&2\nexit 1\n"
	mustWriteLua(t, filepath.Join(target, "update_kwik.sh"), stale)
	mustWriteLua(t, filepath.Join(target, "update_kwik.bat"), stale)

	run := runInstall(t, filepath.Join(t.TempDir(), "Skins"), nil,
		"new", "Merged", "--dir", target, "--force", "--template", template,
		"--no-exporter")
	if run.code != 0 {
		t.Fatalf("exit code = %d, want 0 (stderr %q)", run.code, run.err)
	}

	if got := mustRead(t, filepath.Join(target, "Solar2D/lua_modules/kwiksher/kwik.lua")); !strings.Contains(got, `"new"`) {
		t.Errorf("the plugin was not installed natively: %q", got)
	}
	if got := mustRead(t, filepath.Join(target, "update_kwik.sh")); got != stale {
		t.Errorf("the merge overwrote the user's stale script: %q", got)
	}
	if got := mustRead(t, filepath.Join(target, "README.md")); got != "mine\n" {
		t.Errorf("the merge overwrote the user's README: %q", got)
	}
}
