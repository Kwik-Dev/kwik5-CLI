package gotest

import (
	"archive/tar"
	"bytes"
	"compress/gzip"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	lua "github.com/yuin/gopher-lua"
)

// ---------------------------------------------------------------------------
// the stub release API and the tarballs it serves
// ---------------------------------------------------------------------------

// stubRelease is one entry the stub's `/releases` answers with. `asset` decides
// whether it publishes kwik5-plugin.tgz at all, which is what the B2 guard walks
// past when picking the release to install.
type stubRelease struct {
	tag   string
	asset bool
}

// installStub serves the release API, the plugin tarball and the release source
// tarball, so the native install path runs without the network. Every request
// path is recorded, so a spec can assert which release was chosen, that a skip
// downloaded nothing, and that --no-modules never fetched the source tarball.
type installStub struct {
	*httptest.Server

	mu       sync.Mutex
	paths    []string
	releases []stubRelease
	plugin   []byte // the kwik5-plugin.tgz bytes served
	source   []byte // the release tarball bytes served
	// templateSource is what the *template* channel's source tarball holds, when a
	// spec needs the two channels to differ (they do in reality: the modules live in
	// the template, and a plugin release has no Solar2D/lua_modules at all).
	templateSource []byte
	digest         string // what the plugin asset claims to hash to ("sha256:…")
}

// newInstallStub serves `releases` and the two tarballs, advertising the real
// digest of the plugin bytes unless a spec overwrites stub.digest.
func newInstallStub(t *testing.T, releases []stubRelease, plugin, source []byte) *installStub {
	t.Helper()
	stub := &installStub{
		releases: releases,
		plugin:   plugin,
		source:   source,
		digest:   "sha256:" + sha256Hex(plugin),
	}
	stub.Server = httptest.NewServer(http.HandlerFunc(stub.serve))
	t.Cleanup(stub.Close)
	return stub
}

// serveFromStub points the release lookup at the stub. `KWIK_TEST_RELEASE_API`
// replaces api.github.com, so the CLI still asks for the real paths
// (/repos/Kwik-Dev/kwik5-project-template/releases) — only the origin changes.
// Test-only: nothing in the CLI's help or README mentions it.
func serveReleaseFromStub(t *testing.T, stub *installStub) {
	t.Helper()
	t.Setenv("KWIK_TEST_RELEASE_API", stub.URL)
}

// repoOf returns "owner/name" from a release API path, so one stub can answer for
// both the plugin channel and the template channel and still serve different
// source tarballs for them.
func repoOf(path string) string {
	parts := strings.Split(strings.TrimPrefix(path, "/repos/"), "/")
	if len(parts) >= 2 {
		return parts[0] + "/" + parts[1]
	}
	return ""
}

// releaseJSON is one release object, with URLs pointing back at the stub.
func (s *installStub) releaseJSON(repo string, rel stubRelease) map[string]any {
	out := map[string]any{
		"tag_name":    rel.tag,
		"tarball_url": s.URL + "/source-" + strings.ReplaceAll(repo, "/", "-") + ".tgz",
		"draft":       false,
		"prerelease":  false,
		"assets":      []map[string]any{},
	}
	if rel.asset {
		out["assets"] = []map[string]any{{
			"name":                 "kwik5-plugin.tgz",
			"browser_download_url": s.URL + "/kwik5-plugin.tgz",
			"digest":               s.digest,
			"size":                 len(s.plugin),
		}}
	}
	return out
}

func (s *installStub) serve(w http.ResponseWriter, r *http.Request) {
	s.mu.Lock()
	s.paths = append(s.paths, r.URL.Path)
	s.mu.Unlock()

	switch r.URL.Path {
	case "/kwik5-plugin.tgz":
		_, _ = w.Write(s.plugin)
		return
	case "/source.tgz":
		_, _ = w.Write(s.source)
		return
	}
	if strings.HasPrefix(r.URL.Path, "/source-") {
		if strings.Contains(r.URL.Path, "kwik5-project-template") && s.templateSource != nil {
			_, _ = w.Write(s.templateSource)
			return
		}
		_, _ = w.Write(s.source)
		return
	}

	if strings.HasSuffix(r.URL.Path, "/releases/latest") {
		// `release.latest()` reads the same API — `doctor` and `kwik new
		// --no-modules` go through it — so it serves the stub's newest release.
		if len(s.releases) == 0 {
			http.NotFound(w, r)
			return
		}
		writeStubJSON(w, s.releaseJSON(repoOf(r.URL.Path), s.releases[0]))
		return
	}
	if strings.HasSuffix(r.URL.Path, "/releases") {
		list := []map[string]any{}
		for _, rel := range s.releases {
			list = append(list, s.releaseJSON(repoOf(r.URL.Path), rel))
		}
		writeStubJSON(w, list)
		return
	}
	if i := strings.Index(r.URL.Path, "/releases/tags/"); i >= 0 {
		tag := r.URL.Path[i+len("/releases/tags/"):]
		for _, rel := range s.releases {
			if rel.tag == tag {
				writeStubJSON(w, s.releaseJSON(repoOf(r.URL.Path), rel))
				return
			}
		}
		http.NotFound(w, r)
		return
	}
	http.NotFound(w, r)
}

func writeStubJSON(w http.ResponseWriter, v any) {
	data, err := json.Marshal(v)
	if err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	w.Header().Set("Content-Type", "application/json")
	_, _ = w.Write(data)
}

// requests returns every path the stub was asked for, in order.
func (s *installStub) requests() []string {
	s.mu.Lock()
	defer s.mu.Unlock()
	return append([]string(nil), s.paths...)
}

// requestsFor counts the requests for one exact path, so "already installed"
// (no second download) and --no-modules (no source tarball) can be asserted.
func (s *installStub) requestsFor(path string) int {
	n := 0
	for _, got := range s.requests() {
		if got == path {
			n++
		}
	}
	return n
}

// askedFor reports whether any request path contains piece.
func (s *installStub) askedFor(piece string) bool {
	for _, got := range s.requests() {
		if strings.Contains(got, piece) {
			return true
		}
	}
	return false
}

// ---------------------------------------------------------------------------
// the fixture project, the tarballs and the runner
// ---------------------------------------------------------------------------

// tgz builds a tar+gzip archive in memory. Entries are written in the order
// given, so the bytes — and the digest the stub advertises for them — do not
// depend on map iteration. A name ending in "/" is a directory entry.
func tgz(t *testing.T, entries [][2]string) []byte {
	t.Helper()
	var buf bytes.Buffer
	zw := gzip.NewWriter(&buf)
	tw := tar.NewWriter(zw)
	for _, entry := range entries {
		content := []byte(entry[1])
		hdr := &tar.Header{Name: entry[0], Mode: 0o644, Size: int64(len(content)), ModTime: time.Unix(0, 0)}
		if strings.HasSuffix(entry[0], "/") {
			hdr.Typeflag, hdr.Mode, hdr.Size = tar.TypeDir, 0o755, 0
		} else {
			hdr.Typeflag = tar.TypeReg
		}
		if err := tw.WriteHeader(hdr); err != nil {
			t.Fatalf("tar header %s: %v", entry[0], err)
		}
		if hdr.Typeflag == tar.TypeReg {
			if _, err := tw.Write(content); err != nil {
				t.Fatalf("tar body %s: %v", entry[0], err)
			}
		}
	}
	if err := tw.Close(); err != nil {
		t.Fatalf("tar close: %v", err)
	}
	if err := zw.Close(); err != nil {
		t.Fatalf("gzip close: %v", err)
	}
	return buf.Bytes()
}

func sha256Hex(data []byte) string {
	sum := sha256.Sum256(data)
	return hex.EncodeToString(sum[:])
}

// pluginTGZ is the plugin asset: a tarball with no wrapper directory, exactly
// like the release's (`kwik.lua`, `metadata.lua`, `kwik/`).
func pluginTGZ(t *testing.T) []byte {
	t.Helper()
	return tgz(t, [][2]string{
		{"kwik.lua", "return { version = \"new\" }\n"},
		{"metadata.lua", "return {}\n"},
		{"kwik/init.lua", "return {}\n"},
	})
}

// pluginTGZWithVersion builds a tarball that declares what it is, the way the
// plugin's own release workflow stamps one (§16.2 step 3).
func pluginTGZWithVersion(t *testing.T, version, requiresCLI string) []byte {
	t.Helper()
	entries := [][2]string{
		{"kwik.lua", "return { version = \"new\" }\n"},
		{"metadata.lua", "return {}\n"},
		{"version.txt", "version=" + version + "\nrequires.cli=" + requiresCLI + "\n"},
	}
	return tgz(t, entries)
}

// TestInstallRefusesAnAssetThatLiesAboutItsVersion: the tarball's own
// `version.txt` must agree with the tag it was published under, because that file
// is what every later reader trusts — the manifest pin, `doctor`'s pin-versus-tree
// check, and the update feed. A mismatch is a replaced or mis-uploaded asset, so
// it is refused **before** the swap (exit 5) and the project keeps its modules.
func TestInstallRefusesAnAssetThatLiesAboutItsVersion(t *testing.T) {
	plugin := pluginTGZWithVersion(t, "19990101-0000", ">=0.0.1")
	stub := newInstallStub(t, []stubRelease{{tag: "20260518-1743", asset: true}}, plugin, sourceTGZ(t))
	serveReleaseFromStub(t, stub)

	root := installProject(t, nil)
	run := runInstall(t, filepath.Join(t.TempDir(), "Skins"), nil,
		"install", root, "--yes", "--no-modules", "--no-skins")
	if run.code != 5 {
		t.Fatalf("exit code = %d, want 5 (stderr %q)", run.code, run.err)
	}
	if !strings.Contains(run.err, "19990101-0000") {
		t.Errorf("the refusal does not name the declared version: %q", run.err)
	}
}

// TestInstallRefusesAPluginThatNeedsANewerCLI: `requires.cli` is a floor, and a
// CLI below it must say so with exit 3 and both versions rather than installing a
// plugin it cannot drive.
func TestInstallRefusesAPluginThatNeedsANewerCLI(t *testing.T) {
	plugin := pluginTGZWithVersion(t, "20260518-1743", ">=99.0.0")
	stub := newInstallStub(t, []stubRelease{{tag: "20260518-1743", asset: true}}, plugin, sourceTGZ(t))
	serveReleaseFromStub(t, stub)

	root := installProject(t, nil)
	run := runInstallAt(t, "0.1.0", filepath.Join(t.TempDir(), "Skins"), nil,
		"install", root, "--yes", "--no-modules", "--no-skins")
	if run.code != 3 {
		t.Fatalf("exit code = %d, want 3 (stderr %q)", run.code, run.err)
	}
	if !strings.Contains(run.err, "99.0.0") {
		t.Errorf("the refusal does not name the floor: %q", run.err)
	}
}

// sourceTGZ is the release source tarball: one wrapper directory, the
// third-party modules beside kwiksher, a kwiksher of its own (which must never
// overwrite the plugin tarball's), and the four Simulator skins.
func sourceTGZ(t *testing.T) []byte {
	t.Helper()
	const w = "kwiksher-kwik5-project-template-0123456789abcdef/"
	return tgz(t, [][2]string{
		{w, ""},
		{w + "Solar2D/lua_modules/btree/init.lua", "return {}\n"},
		{w + "Solar2D/lua_modules/socket.lua", "return {}\n"},
		{w + "Solar2D/lua_modules/kwiksher/from_source.lua", "must not be copied\n"},
		{w + "Scripts/kwikEditorLandscape_mac.lua", "-- landscape\n"},
		{w + "Scripts/kwikEditorLandscape2x_mac.lua", "-- landscape 2x\n"},
		{w + "Scripts/kwikEditorPortrait_mac.lua", "-- portrait\n"},
		{w + "Scripts/kwikEditorPortrait2x_mac.lua", "-- portrait 2x\n"},
	})
}

// noModulesSourceTGZ is the plugin repository's own source tarball: the plugin,
// and **no `Solar2D/lua_modules` at all**, which is the real state of
// `Kwik-Dev/kwik5-plugin` — the modules live in the template.
func noModulesSourceTGZ(t *testing.T) []byte {
	t.Helper()
	const w = "Kwik-Dev-kwik5-plugin-0123456789abcdef/"
	return tgz(t, [][2]string{
		{w, ""},
		{w + "kwik.lua", "return { version = \"new\" }\n"},
		{w + "metadata.lua", "return {}\n"},
	})
}

// installProject writes a minimal kwik project and returns its root. `plugin`
// seeds the plugin tree (nil leaves it absent), so a spec can check that a
// failed install left the old tree alone.
func installProject(t *testing.T, plugin map[string]string) string {
	t.Helper()
	root := t.TempDir()
	mustWriteLua(t, filepath.Join(root, ".kwik/project.json"),
		`{"manifestVersion":1,"project":"install"}`)
	mustWriteLua(t, filepath.Join(root, "Solar2D/main.lua"), "return {}\n")
	for name, content := range plugin {
		mustWriteLua(t, filepath.Join(root, "Solar2D/lua_modules/kwiksher", name), content)
	}
	return root
}

// installReport is the `--json` document `kwik install` prints.
type installReport struct {
	Project     string `json:"project"`
	Installer   string `json:"installer"`
	Source      string `json:"source"`
	Tag         string `json:"tag"`
	Digest      string `json:"digest"`
	Plugin      string `json:"plugin"`
	Modules     bool   `json:"modules"`
	Skins       bool   `json:"skins"`
	SkinsDir    string `json:"skinsDir"`
	Command     string `json:"command"`
	DryRun      bool   `json:"dryRun"`
	UpToDate    bool   `json:"upToDate"`
	Reason      string `json:"reason"`
	Changed     bool   `json:"changed"`
	Cancelled   bool   `json:"cancelled"`
	Files       int    `json:"files"`
	ModuleCount int    `json:"moduleCount"`
	SkinCount   int    `json:"skinCount"`
}

// installRun is one command in a fresh Lua state: the exit code, the `--json`
// document, everything written to stderr (the approval prompt), and how many
// times the command read stdin.
type installRun struct {
	code  int
	out   string
	err   string
	reads int
}

func (r installRun) report(t *testing.T) installReport {
	t.Helper()
	var report installReport
	if err := json.Unmarshal([]byte(r.out), &report); err != nil {
		t.Fatalf("install output is not the report JSON: %v (%q, stderr %q)", err, r.out, r.err)
	}
	return report
}

// runInstall drives the real dispatch with the seams the font specs use:
// `lib.install.skins_dir` points at the fixture's own skins directory (never the
// user's ~/Library/…/Skins), `print` collects the JSON document, `io.stderr`
// collects the prompt, and `io.read` answers with `answer` — nil means EOF,
// which is what a non-interactive stdin does (SPEC.md §27.2 step 0). Despite the
// name it drives any command; the wiring specs below use it for `kwik update`
// and `kwik new` too, because both install through `lib.install`.
func runInstall(t *testing.T, skins string, answer *string, args ...string) installRun {
	t.Helper()
	return runInstallAt(t, "test", skins, answer, args...)
}

// runInstallAt is runInstall with a chosen CLI version, so `requires.cli` can be
// compared against something it can read.
func runInstallAt(t *testing.T, version, skins string, answer *string, args ...string) installRun {
	t.Helper()
	L := newLuaStateWithVersion(t, version, args...)

	reply := "nil"
	if answer != nil {
		reply = fmt.Sprintf("%q", *answer)
	}

	chunk := fmt.Sprintf(`
		SKINS = %q
		REPLY = %s
		local install = require("lib.install")
		install.skins_dir = function() return SKINS end

		local out, errout, reads = {}, {}, 0
		print = function(line) out[#out + 1] = tostring(line) end
		io.stderr = { write = function(_, s) errout[#errout + 1] = tostring(s) end }
		io.read = function(_)
			reads = reads + 1
			return REPLY
		end

		local log = require("lib.log")
		log.set_quiet(true)
		local code = require("cli").main(kwik.args())
		OUT, ERR, READS = table.concat(out, "\n"), table.concat(errout, ""), reads
		return code
	`, skins, reply)

	if err := L.DoString(chunk); err != nil {
		t.Fatalf("lua error: %v", err)
	}
	code := int(lua.LVAsNumber(L.Get(-1)))

	str := func(name string) string {
		if v := L.GetGlobal(name); v != lua.LNil {
			return lua.LVAsString(v)
		}
		return ""
	}
	return installRun{
		code:  code,
		out:   str("OUT"),
		err:   str("ERR"),
		reads: int(lua.LVAsNumber(L.GetGlobal("READS"))),
	}
}

// manifestOf reads a project's manifest back, so a spec can assert what the
// install recorded.
func manifestOf(t *testing.T, root string) map[string]any {
	t.Helper()
	data, err := os.ReadFile(filepath.Join(root, ".kwik/project.json"))
	if err != nil {
		t.Fatalf("read manifest: %v", err)
	}
	var manifest map[string]any
	if err := json.Unmarshal(data, &manifest); err != nil {
		t.Fatalf("manifest is not JSON: %v", err)
	}
	return manifest
}

func pluginField(manifest map[string]any, key string) string {
	plugin, _ := manifest["plugin"].(map[string]any)
	value, _ := plugin[key].(string)
	return value
}

// ---------------------------------------------------------------------------
// the release is the newest one that publishes the asset (the B2 guard)
// ---------------------------------------------------------------------------

// TestInstallPicksTheNewestReleaseWithTheAsset: the newest release has no
// kwik5-plugin.tgz, so `kwik install` must walk past it to the next one that
// does (SPEC.md §27.2 step 1, the B2 guard) — which is why it reads /releases
// and never /releases/latest.
func TestInstallPicksTheNewestReleaseWithTheAsset(t *testing.T) {
	plugin := pluginTGZ(t)
	stub := newInstallStub(t, []stubRelease{
		{tag: "20260701-0001", asset: false},
		{tag: "20260518-1743", asset: true},
		{tag: "20260410-1200", asset: true},
	}, plugin, sourceTGZ(t))
	serveReleaseFromStub(t, stub)

	root := installProject(t, nil)
	skins := filepath.Join(t.TempDir(), "Skins")

	run := runInstall(t, skins, nil, "install", root, "--yes", "--json")
	if run.code != 0 {
		t.Fatalf("exit code = %d, want 0 (stderr %q)", run.code, run.err)
	}

	report := run.report(t)
	if report.Tag != "20260518-1743" {
		t.Errorf("tag = %q, want the newest release with the asset", report.Tag)
	}
	if report.Digest != sha256Hex(plugin) {
		t.Errorf("digest = %q, want the asset's digest", report.Digest)
	}
	if !report.Changed || report.DryRun {
		t.Errorf("report = %+v, want a real install", report)
	}
	if !report.Modules || !report.Skins {
		t.Errorf("report = %+v, want both halves by default", report)
	}

	if stub.askedFor("/releases/latest") {
		t.Error("the release lookup used /releases/latest, which can point at a release without the tarball")
	}
	if !stub.askedFor("/releases") {
		t.Error("the release lookup did not walk /releases")
	}

	// the plugin tree, the modules and the skins all landed
	if got := mustRead(t, filepath.Join(root, "Solar2D/lua_modules/kwiksher/kwik.lua")); !strings.Contains(got, `"new"`) {
		t.Errorf("plugin kwik.lua = %q, want the installed tarball's", got)
	}
	if !fileExists(filepath.Join(root, "Solar2D/lua_modules/btree/init.lua")) {
		t.Error("lua_modules/btree was not copied from the release source tarball")
	}
	if !fileExists(filepath.Join(root, "Solar2D/lua_modules/socket.lua")) {
		t.Error("a loose lua_modules file was not copied")
	}
	for _, name := range []string{
		"kwikEditorLandscape.lua", "kwikEditorLandscape2x.lua",
		"kwikEditorPortrait.lua", "kwikEditorPortrait2x.lua",
	} {
		if !fileExists(filepath.Join(skins, name)) {
			t.Errorf("skin %s is missing from %s", name, skins)
		}
	}
	if fileExists(filepath.Join(skins, "kwikEditorLandscape_mac.lua")) {
		t.Error("the source name leaked into the Skins directory; the `_mac` suffix is dropped")
	}
}

// TestInstallRecordsTheDigestInTheManifest: the tag and the asset digest go into
// the manifest, which is what makes "content changed for the same tag" (ISSUES
// #23) visible later.
func TestInstallRecordsTheDigestInTheManifest(t *testing.T) {
	plugin := pluginTGZ(t)
	stub := newInstallStub(t, []stubRelease{{tag: "20260518-1743", asset: true}}, plugin, sourceTGZ(t))
	serveReleaseFromStub(t, stub)

	root := installProject(t, nil)
	run := runInstall(t, filepath.Join(t.TempDir(), "Skins"), nil,
		"install", root, "--yes", "--json", "--no-modules", "--no-skins")
	if run.code != 0 {
		t.Fatalf("exit code = %d, want 0 (stderr %q)", run.code, run.err)
	}

	manifest := manifestOf(t, root)
	if got := pluginField(manifest, "tag"); got != "20260518-1743" {
		t.Errorf("plugin.tag = %q, want the installed tag", got)
	}
	if got := pluginField(manifest, "digest"); got != sha256Hex(plugin) {
		t.Errorf("plugin.digest = %q, want the asset digest", got)
	}
	if got := pluginField(manifest, "installedAt"); got == "" {
		t.Error("plugin.installedAt was not recorded")
	}
}

// TestInstallVerifiesTheDigestAndKeepsTheOldTree: a mismatch is exit 4 and the
// project is left exactly as it was — the old plugin tree, no staging, no
// manifest change (SPEC.md D-L, §27.2 step 2).
func TestInstallVerifiesTheDigestAndKeepsTheOldTree(t *testing.T) {
	stub := newInstallStub(t, []stubRelease{{tag: "20260518-1743", asset: true}},
		pluginTGZ(t), sourceTGZ(t))
	stub.digest = "sha256:" + strings.Repeat("0", 64)
	serveReleaseFromStub(t, stub)

	root := installProject(t, map[string]string{"kwik.lua": "return { version = \"old\" }\n"})
	skins := filepath.Join(t.TempDir(), "Skins")

	run := runInstall(t, skins, nil, "install", root, "--yes")
	if run.code != 4 {
		t.Fatalf("exit code = %d, want 4 (stderr %q)", run.code, run.err)
	}
	if got := mustRead(t, filepath.Join(root, "Solar2D/lua_modules/kwiksher/kwik.lua")); !strings.Contains(got, "old") {
		t.Errorf("the old plugin tree was replaced by a failed install: %q", got)
	}
	if fileExists(filepath.Join(root, ".kwik/tmp")) {
		t.Error("the staging directory was left behind")
	}
	if got := pluginField(manifestOf(t, root), "digest"); got != "" {
		t.Errorf("plugin.digest = %q, want nothing recorded", got)
	}
	if isDir(skins) {
		t.Error("the skins directory was created by a failed install")
	}
}

// TestInstallReplacesThePluginTree: the swap is a replacement, not a merge — a
// file that only the old tree had must be gone (all-or-nothing, SPEC.md §27.2
// step 3).
func TestInstallReplacesThePluginTree(t *testing.T) {
	stub := newInstallStub(t, []stubRelease{{tag: "20260518-1743", asset: true}},
		pluginTGZ(t), sourceTGZ(t))
	serveReleaseFromStub(t, stub)

	root := installProject(t, map[string]string{
		"kwik.lua":       "return { version = \"old\" }\n",
		"kwik/stale.lua": "return {}\n",
		"leftover.lua":   "return {}\n",
	})

	run := runInstall(t, filepath.Join(t.TempDir(), "Skins"), nil,
		"install", root, "--yes", "--no-skins")
	if run.code != 0 {
		t.Fatalf("exit code = %d, want 0 (stderr %q)", run.code, run.err)
	}

	if got := mustRead(t, filepath.Join(root, "Solar2D/lua_modules/kwiksher/kwik.lua")); !strings.Contains(got, `"new"`) {
		t.Errorf("plugin kwik.lua = %q, want the new one", got)
	}
	for _, name := range []string{"kwik/stale.lua", "leftover.lua"} {
		if fileExists(filepath.Join(root, "Solar2D/lua_modules/kwiksher", name)) {
			t.Errorf("%s survived the swap; the plugin tree must be replaced", name)
		}
	}
	// the source tarball's own kwiksher must never overwrite the installed one
	if fileExists(filepath.Join(root, "Solar2D/lua_modules/kwiksher/from_source.lua")) {
		t.Error("the source tarball's kwiksher was copied over the plugin tarball's")
	}
	if fileExists(filepath.Join(root, ".kwik/tmp")) {
		t.Error("the staging directory was left behind")
	}
}

// TestInstallNoModulesAndNoSkins: each half can be skipped, and a skipped half
// does no work — no source tarball download, no Skins directory.
func TestInstallNoModulesAndNoSkins(t *testing.T) {
	stub := newInstallStub(t, []stubRelease{{tag: "20260518-1743", asset: true}},
		pluginTGZ(t), sourceTGZ(t))
	serveReleaseFromStub(t, stub)

	root := installProject(t, nil)
	skins := filepath.Join(t.TempDir(), "Skins")

	run := runInstall(t, skins, nil, "install", root, "--yes", "--json", "--no-modules", "--no-skins")
	if run.code != 0 {
		t.Fatalf("exit code = %d, want 0 (stderr %q)", run.code, run.err)
	}

	report := run.report(t)
	if report.Modules || report.Skins {
		t.Errorf("report = %+v, want both halves skipped", report)
	}
	if report.SkinsDir != "" {
		t.Errorf("skinsDir = %q, want it omitted when the skins are skipped", report.SkinsDir)
	}
	if fileExists(filepath.Join(root, "Solar2D/lua_modules/btree")) {
		t.Error("--no-modules still copied lua_modules")
	}
	if isDir(skins) {
		t.Error("--no-skins still created the Skins directory")
	}
	if got := stub.requestsFor("/source.tgz"); got != 0 {
		t.Errorf("the source tarball was downloaded %d time(s) with --no-modules --no-skins", got)
	}
	if !fileExists(filepath.Join(root, "Solar2D/lua_modules/kwiksher/kwik.lua")) {
		t.Error("the plugin tree was not installed")
	}
}

// TestInstallFromALocalPluginTarball: `--plugin` installs a local .tgz and never
// asks the API anything (SPEC.md §27.2 steps 1-2 skipped).
func TestInstallFromALocalPluginTarball(t *testing.T) {
	stub := newInstallStub(t, []stubRelease{{tag: "20260518-1743", asset: true}},
		pluginTGZ(t), sourceTGZ(t))
	serveReleaseFromStub(t, stub)

	local := filepath.Join(t.TempDir(), "kwik5-plugin.tgz")
	plugin := pluginTGZ(t)
	if err := os.WriteFile(local, plugin, 0o644); err != nil {
		t.Fatalf("write local tarball: %v", err)
	}

	root := installProject(t, nil)
	run := runInstall(t, filepath.Join(t.TempDir(), "Skins"), nil,
		"install", root, "--yes", "--json", "--plugin", local)
	if run.code != 0 {
		t.Fatalf("exit code = %d, want 0 (stderr %q)", run.code, run.err)
	}

	report := run.report(t)
	if report.Source != "plugin" || report.Tag != "" {
		t.Errorf("report = %+v, want a local plugin with no tag", report)
	}
	if report.Digest != sha256Hex(plugin) {
		t.Errorf("digest = %q, want the local tarball's own sha256", report.Digest)
	}
	if len(stub.requests()) != 0 {
		t.Errorf("--plugin touched the release API: %v", stub.requests())
	}
	if report.Modules || report.Skins {
		t.Error("--plugin has no release tarball, so modules and skins must be skipped")
	}
	if !fileExists(filepath.Join(root, "Solar2D/lua_modules/kwiksher/kwik.lua")) {
		t.Error("the local plugin was not installed")
	}
}

// TestInstallWithoutAProjectIsExitNine: the manifest decides, like every other
// project command.
func TestInstallWithoutAProjectIsExitNine(t *testing.T) {
	run := runInstall(t, filepath.Join(t.TempDir(), "Skins"), nil,
		"install", t.TempDir(), "--yes", "--json")
	if run.code != 9 {
		t.Fatalf("exit code = %d, want 9 (stderr %q)", run.code, run.err)
	}
}

// TestInstallIsUpToDateThenForced: a second run for the same tag and digest does
// nothing (and downloads nothing); `--force` reinstalls. A digest that differs
// under the same tag is a re-uploaded asset and must be reinstalled (ISSUES #23).
func TestInstallIsUpToDateThenForced(t *testing.T) {
	plugin := pluginTGZ(t)
	stub := newInstallStub(t, []stubRelease{{tag: "20260518-1743", asset: true}}, plugin, sourceTGZ(t))
	serveReleaseFromStub(t, stub)

	root := installProject(t, nil)
	skins := filepath.Join(t.TempDir(), "Skins")
	args := []string{"install", root, "--yes", "--json", "--no-modules"}

	if run := runInstall(t, skins, nil, args...); run.code != 0 {
		t.Fatalf("first install exit code = %d, want 0 (stderr %q)", run.code, run.err)
	}
	if got := stub.requestsFor("/kwik5-plugin.tgz"); got != 1 {
		t.Fatalf("the first install made %d plugin downloads, want 1", got)
	}

	run := runInstall(t, skins, nil, args...)
	if run.code != 0 {
		t.Fatalf("second install exit code = %d, want 0 (stderr %q)", run.code, run.err)
	}
	report := run.report(t)
	if !report.UpToDate || report.Changed {
		t.Errorf("report = %+v, want an up-to-date no-op", report)
	}
	if got := stub.requestsFor("/kwik5-plugin.tgz"); got != 1 {
		t.Errorf("the up-to-date run downloaded the plugin %d time(s) in total, want 1", got)
	}

	// the same tag with a different digest is new content, so it reinstalls
	manifest := manifestOf(t, root)
	pluginFieldSet(t, root, manifest, "digest", strings.Repeat("a", 64))
	run = runInstall(t, skins, nil, args...)
	if run.code != 0 {
		t.Fatalf("changed-digest install exit code = %d, want 0 (stderr %q)", run.code, run.err)
	}
	report = run.report(t)
	if !report.Changed {
		t.Errorf("report = %+v, want a reinstall of the changed asset", report)
	}
	if !strings.Contains(report.Reason, "20260518-1743") {
		t.Errorf("reason = %q, want it to name the tag", report.Reason)
	}
	if got := pluginField(manifestOf(t, root), "digest"); got != sha256Hex(plugin) {
		t.Errorf("plugin.digest = %q, want the new digest", got)
	}

	run = runInstall(t, skins, nil, "install", root, "--yes", "--json", "--no-modules", "--force")
	if run.code != 0 {
		t.Fatalf("forced install exit code = %d, want 0 (stderr %q)", run.code, run.err)
	}
	if report := run.report(t); !report.Changed || report.UpToDate {
		t.Errorf("report = %+v, want --force to reinstall", report)
	}
	if got := stub.requestsFor("/kwik5-plugin.tgz"); got != 3 {
		t.Errorf("plugin downloads = %d, want 3 (first, changed digest, forced)", got)
	}
}

// pluginFieldSet rewrites one string in the manifest's plugin object.
func pluginFieldSet(t *testing.T, root string, manifest map[string]any, key, value string) {
	t.Helper()
	plugin, _ := manifest["plugin"].(map[string]any)
	if plugin == nil {
		plugin = map[string]any{}
		manifest["plugin"] = plugin
	}
	plugin[key] = value
	data, err := json.Marshal(manifest)
	if err != nil {
		t.Fatalf("encode manifest: %v", err)
	}
	if err := os.WriteFile(filepath.Join(root, ".kwik/project.json"), data, 0o644); err != nil {
		t.Fatalf("write manifest: %v", err)
	}
}

// TestInstallNoUsableAssetIsExitFive: no release publishes a usable
// kwik5-plugin.tgz, which is the B2 case and its own exit code (SPEC.md §13).
func TestInstallNoUsableAssetIsExitFive(t *testing.T) {
	stub := newInstallStub(t, []stubRelease{
		{tag: "20260701-0001", asset: false},
		{tag: "20260410-1200", asset: false},
	}, pluginTGZ(t), sourceTGZ(t))
	serveReleaseFromStub(t, stub)

	root := installProject(t, nil)
	run := runInstall(t, filepath.Join(t.TempDir(), "Skins"), nil, "install", root, "--yes")
	if run.code != 5 {
		t.Fatalf("exit code = %d, want 5 (stderr %q)", run.code, run.err)
	}
	if isDir(filepath.Join(root, "Solar2D/lua_modules/kwiksher")) {
		t.Error("a release with no usable asset installed something")
	}
}

// TestInstallUnreachableAPIIsExitFour: a release API that cannot answer is a
// network failure (SPEC.md §13), not a missing asset.
func TestInstallUnreachableAPIIsExitFour(t *testing.T) {
	// port 1 is never listening, so the request fails before any network I/O
	t.Setenv("KWIK_TEST_RELEASE_API", "http://127.0.0.1:1")

	root := installProject(t, nil)
	run := runInstall(t, filepath.Join(t.TempDir(), "Skins"), nil, "install", root, "--yes")
	if run.code != 4 {
		t.Fatalf("exit code = %d, want 4 (stderr %q)", run.code, run.err)
	}
	if !strings.Contains(run.err, "GitHub API") {
		t.Errorf("the failure does not name the API: %q", run.err)
	}
}

// TestInstallTagPinsARelease: `--tag` reads that release's own metadata instead
// of walking the list, and a tag with no usable asset is exit 5.
func TestInstallTagPinsARelease(t *testing.T) {
	plugin := pluginTGZ(t)
	stub := newInstallStub(t, []stubRelease{
		{tag: "20260701-0001", asset: true},
		{tag: "20260518-1743", asset: true},
	}, plugin, sourceTGZ(t))
	serveReleaseFromStub(t, stub)

	root := installProject(t, nil)
	run := runInstall(t, filepath.Join(t.TempDir(), "Skins"), nil,
		"install", root, "--yes", "--json", "--no-modules", "--no-skins", "--tag", "20260518-1743")
	if run.code != 0 {
		t.Fatalf("exit code = %d, want 0 (stderr %q)", run.code, run.err)
	}
	if report := run.report(t); report.Tag != "20260518-1743" || report.Source != "tag" {
		t.Errorf("report = %+v, want the pinned release", report)
	}
	if !stub.askedFor("/releases/tags/20260518-1743") {
		t.Errorf("--tag did not read the pinned release: %v", stub.requests())
	}

	run = runInstall(t, filepath.Join(t.TempDir(), "Skins"), nil,
		"install", root, "--yes", "--tag", "20250101-0000")
	if run.code != 5 {
		t.Fatalf("unknown tag exit code = %d, want 5 (stderr %q)", run.code, run.err)
	}
}

// TestInstallDryRunWritesNothing: `--dry-run` reports the plan, never prompts
// and never writes (SPEC.md §27.2 step 0).
func TestInstallDryRunWritesNothing(t *testing.T) {
	plugin := pluginTGZ(t)
	stub := newInstallStub(t, []stubRelease{{tag: "20260518-1743", asset: true}}, plugin, sourceTGZ(t))
	serveReleaseFromStub(t, stub)

	root := installProject(t, nil)
	skins := filepath.Join(t.TempDir(), "Skins")

	run := runInstall(t, skins, nil, "install", root, "--dry-run", "--json")
	if run.code != 0 {
		t.Fatalf("exit code = %d, want 0 (stderr %q)", run.code, run.err)
	}
	report := run.report(t)
	if !report.DryRun || report.Changed {
		t.Errorf("report = %+v, want a plan", report)
	}
	if report.Tag != "20260518-1743" || report.Digest != sha256Hex(plugin) {
		t.Errorf("report = %+v, want the resolved release", report)
	}
	if run.reads != 0 {
		t.Errorf("a dry run read stdin %d time(s); it must never prompt", run.reads)
	}
	if isDir(filepath.Join(root, "Solar2D/lua_modules/kwiksher")) || isDir(filepath.Join(root, ".kwik/tmp")) {
		t.Error("--dry-run wrote into the project")
	}
	if isDir(skins) {
		t.Error("--dry-run created the Skins directory")
	}
	if stub.requestsFor("/kwik5-plugin.tgz") != 0 {
		t.Error("--dry-run downloaded the plugin")
	}
}

// TestInstallInstallerFlagWasRemoved: `--installer` is gone (Q5 — the native
// installer is the only path), so any value is a usage error rather than a
// silently ignored flag.
func TestInstallInstallerFlagWasRemoved(t *testing.T) {
	root := installProject(t, nil)

	for _, argv := range [][]string{
		{"install", root, "--installer", "script", "--dry-run"},
		{"install", root, "--installer", "native", "--dry-run"},
	} {
		run := runInstall(t, filepath.Join(t.TempDir(), "Skins"), nil, argv...)
		if run.code != 1 {
			t.Errorf("%v: exit code = %d, want 1 (stderr %q)", argv, run.code, run.err)
		}
		if !strings.Contains(run.err, "--installer was removed") {
			t.Errorf("%v: stderr = %q, want the removal notice", argv, run.err)
		}
	}
}

// TestInstallPromptDeclinesIsASuccess: the default answer is no, and a decline
// writes nothing — but it is not a failure.
func TestInstallPromptDeclinesIsASuccess(t *testing.T) {
	stub := newInstallStub(t, []stubRelease{{tag: "20260518-1743", asset: true}},
		pluginTGZ(t), sourceTGZ(t))
	serveReleaseFromStub(t, stub)

	root := installProject(t, nil)
	skins := filepath.Join(t.TempDir(), "Skins")

	answer := "n\n"
	run := runInstall(t, skins, &answer, "install", root, "--json")
	if run.code != 0 {
		t.Fatalf("exit code = %d, want 0 (stderr %q)", run.code, run.err)
	}
	if report := run.report(t); !report.Cancelled || report.Changed {
		t.Errorf("report = %+v, want a cancellation", report)
	}
	if run.reads != 1 {
		t.Errorf("the prompt read stdin %d time(s), want 1", run.reads)
	}

	// the prompt names the tag, the digest prefix, the plugin target and the skins
	for _, want := range []string{"20260518-1743", filepath.Join(root, "Solar2D/lua_modules/kwiksher"), skins} {
		if !strings.Contains(run.err, want) {
			t.Errorf("the prompt does not mention %q:\n%s", want, run.err)
		}
	}
	if isDir(filepath.Join(root, "Solar2D/lua_modules/kwiksher")) || isDir(skins) {
		t.Error("a declined install wrote something")
	}
}

// TestInstallPromptWithoutAnAnswerAssumesYes: a stdin that cannot answer (not a
// terminal, or an empty pipe) proceeds and says so, which is what keeps a
// scripted install working (SPEC.md §27.2 step 0).
func TestInstallPromptWithoutAnAnswerAssumesYes(t *testing.T) {
	stub := newInstallStub(t, []stubRelease{{tag: "20260518-1743", asset: true}},
		pluginTGZ(t), sourceTGZ(t))
	serveReleaseFromStub(t, stub)

	root := installProject(t, nil)
	run := runInstall(t, filepath.Join(t.TempDir(), "Skins"), nil,
		"install", root, "--json", "--no-modules", "--no-skins")
	if run.code != 0 {
		t.Fatalf("exit code = %d, want 0 (stderr %q)", run.code, run.err)
	}
	if report := run.report(t); report.Cancelled || !report.Changed {
		t.Errorf("report = %+v, want the install to proceed", report)
	}
	if !strings.Contains(run.err, "assuming yes") {
		t.Errorf("the run did not say it assumed yes: %q", run.err)
	}
	if !fileExists(filepath.Join(root, "Solar2D/lua_modules/kwiksher/kwik.lua")) {
		t.Error("the assumed-yes install wrote nothing")
	}
}

// TestInstallYesNeverPrompts: `--yes` is the non-interactive answer (ISSUES #7).
func TestInstallYesNeverPrompts(t *testing.T) {
	stub := newInstallStub(t, []stubRelease{{tag: "20260518-1743", asset: true}},
		pluginTGZ(t), sourceTGZ(t))
	serveReleaseFromStub(t, stub)

	root := installProject(t, nil)
	run := runInstall(t, filepath.Join(t.TempDir(), "Skins"), nil,
		"install", root, "--yes", "--json", "--no-modules", "--no-skins")
	if run.code != 0 {
		t.Fatalf("exit code = %d, want 0 (stderr %q)", run.code, run.err)
	}
	if run.reads != 0 {
		t.Errorf("--yes read stdin %d time(s)", run.reads)
	}
	if run.err != "" {
		t.Errorf("--yes still prompted: %q", run.err)
	}
}

// TestInstallUsageErrors: the flags one installer cannot honour are refused
// rather than ignored (exit 1, SPEC.md §13).
func TestInstallUsageErrors(t *testing.T) {
	root := installProject(t, nil)
	local := filepath.Join(t.TempDir(), "plugin.tgz")
	if err := os.WriteFile(local, []byte("not really a tarball"), 0o644); err != nil {
		t.Fatalf("write local tarball: %v", err)
	}

	cases := []struct {
		name string
		args []string
	}{
		{"unknown installer", []string{"install", root, "--installer", "wat"}},
		{"tag and plugin", []string{"install", root, "--tag", "20260518-1743", "--plugin", local}},
		{"a tag that cannot be a tag", []string{"install", root, "--tag", "../../etc"}},
		{"script with a tag", []string{"install", root, "--installer", "script", "--tag", "20260518-1743"}},
		{"script with no skins", []string{"install", root, "--installer", "script", "--no-skins"}},
		{"script with no modules", []string{"install", root, "--installer", "script", "--no-modules"}},
		{"a missing local tarball", []string{"install", root, "--plugin", filepath.Join(root, "nope.tgz")}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			run := runInstall(t, filepath.Join(t.TempDir(), "Skins"), nil, tc.args...)
			if run.code != 1 {
				t.Fatalf("exit code = %d, want 1 (stderr %q)", run.code, run.err)
			}
			if run.err == "" {
				t.Error("a usage error said nothing on stderr")
			}
		})
	}
}

// ---------------------------------------------------------------------------
// `kwik update`: the module step is the native installer (ROADMAP 7.4)
// ---------------------------------------------------------------------------

// updateReport is the `--json` document `kwik update` prints (SPEC.md §7).
type updateReport struct {
	Project  string `json:"project"`
	DryRun   bool   `json:"dryRun"`
	Before   string `json:"before"`
	After    string `json:"after"`
	Updated  bool   `json:"updated"`
	Exporter bool   `json:"exporter"`
}

func (r installRun) updateReport(t *testing.T) updateReport {
	t.Helper()
	var report updateReport
	if err := json.Unmarshal([]byte(r.out), &report); err != nil {
		t.Fatalf("update output is not the report JSON: %v (%q, stderr %q)", err, r.out, r.err)
	}
	return report
}

// updateProject writes a project whose manifest already records a plugin tag, so
// the before/after report has something to compare, and whose plugin tree is the
// old one, so a replacement is visible.
func updateProject(t *testing.T, tag string) string {
	t.Helper()
	root := installProject(t, map[string]string{"kwik.lua": "return { version = \"old\" }\n"})
	mustWriteLua(t, filepath.Join(root, ".kwik/project.json"), fmt.Sprintf(
		`{"manifestVersion":1,"project":"update","plugin":{"source":"Kwik-Dev/kwik5-project-template","tag":%q}}`,
		tag))
	return root
}

// TestUpdateInstallsNativelyAndRecordsTheDigest: `kwik update`'s module step is
// `lib.install` (SPEC.md §27.2, ROADMAP 7.4), so the manifest gains the release
// tag, the verified digest and the install time while the report keeps its
// before/after contract.
func TestUpdateInstallsNativelyAndRecordsTheDigest(t *testing.T) {
	plugin := pluginTGZ(t)
	stub := newInstallStub(t, []stubRelease{{tag: "20260518-1743", asset: true}}, plugin, sourceTGZ(t))
	serveReleaseFromStub(t, stub)

	root := updateProject(t, "20260410-1200")
	skins := filepath.Join(t.TempDir(), "Skins")

	run := runInstall(t, skins, nil, "update", root, "--yes", "--json")
	if run.code != 0 {
		t.Fatalf("exit code = %d, want 0 (stderr %q)", run.code, run.err)
	}

	report := run.updateReport(t)
	if report.Before != "20260410-1200" || report.After != "20260518-1743" || !report.Updated {
		t.Errorf("report = %+v, want 20260410-1200 -> 20260518-1743", report)
	}
	if report.DryRun || report.Exporter {
		t.Errorf("report = %+v, want a real, exporter-free update", report)
	}
	if run.reads != 0 {
		t.Errorf("--yes read stdin %d time(s)", run.reads)
	}

	manifest := manifestOf(t, root)
	if got := pluginField(manifest, "tag"); got != "20260518-1743" {
		t.Errorf("plugin.tag = %q, want the installed tag", got)
	}
	if got := pluginField(manifest, "digest"); got != sha256Hex(plugin) {
		t.Errorf("plugin.digest = %q, want the asset digest", got)
	}
	if got := pluginField(manifest, "installedAt"); got == "" {
		t.Error("plugin.installedAt was not recorded")
	}
	if got, _ := manifest["updatedAt"].(string); got == "" {
		t.Error("updatedAt was not rewritten")
	}

	// the plugin tree, the release's third-party modules and the skins landed
	if got := mustRead(t, filepath.Join(root, "Solar2D/lua_modules/kwiksher/kwik.lua")); !strings.Contains(got, `"new"`) {
		t.Errorf("plugin kwik.lua = %q, want the installed tarball's", got)
	}
	if !fileExists(filepath.Join(root, "Solar2D/lua_modules/btree/init.lua")) {
		t.Error("lua_modules/btree was not copied from the release source tarball")
	}
	for _, name := range []string{
		"kwikEditorLandscape.lua", "kwikEditorLandscape2x.lua",
		"kwikEditorPortrait.lua", "kwikEditorPortrait2x.lua",
	} {
		if !fileExists(filepath.Join(skins, name)) {
			t.Errorf("skin %s is missing from %s", name, skins)
		}
	}
	if fileExists(filepath.Join(root, ".kwik/tmp")) {
		t.Error("the staging directory was left behind")
	}
}

// TestUpdatePromptDeclinesAndWritesNothing: the installer's approval prompt
// (step 0) is reached through `update` too — it is not the bare `kwik install`
// that asks, it is the install — and a decline changes neither the plugin tree
// nor the manifest.
func TestUpdatePromptDeclinesAndWritesNothing(t *testing.T) {
	stub := newInstallStub(t, []stubRelease{{tag: "20260518-1743", asset: true}},
		pluginTGZ(t), sourceTGZ(t))
	serveReleaseFromStub(t, stub)

	root := updateProject(t, "20260410-1200")
	manifestBefore := mustRead(t, filepath.Join(root, ".kwik/project.json"))
	skins := filepath.Join(t.TempDir(), "Skins")

	answer := "n\n"
	run := runInstall(t, skins, &answer, "update", root, "--json")
	if run.code != 0 {
		t.Fatalf("exit code = %d, want 0 (stderr %q)", run.code, run.err)
	}
	if report := run.updateReport(t); report.Updated || report.After != report.Before {
		t.Errorf("report = %+v, want nothing updated", report)
	}
	if run.reads != 1 {
		t.Errorf("the prompt read stdin %d time(s), want 1", run.reads)
	}
	if !strings.Contains(run.err, "20260518-1743") {
		t.Errorf("the prompt does not name the release: %q", run.err)
	}
	if got := mustRead(t, filepath.Join(root, ".kwik/project.json")); got != manifestBefore {
		t.Error("a declined update rewrote the manifest")
	}
	if got := mustRead(t, filepath.Join(root, "Solar2D/lua_modules/kwiksher/kwik.lua")); !strings.Contains(got, "old") {
		t.Error("a declined update replaced the plugin tree")
	}
	if isDir(skins) {
		t.Error("a declined update created the Skins directory")
	}
}

// TestUpdateNoSkinsLeavesTheSkinsAlone: `--no-skins` skips the machine-global
// half while the plugin tree, the modules and the manifest still refresh — the
// flag the template's script could never honour (ISSUES #15, SPEC.md §7).
func TestUpdateNoSkinsLeavesTheSkinsAlone(t *testing.T) {
	plugin := pluginTGZ(t)
	stub := newInstallStub(t, []stubRelease{{tag: "20260518-1743", asset: true}}, plugin, sourceTGZ(t))
	serveReleaseFromStub(t, stub)

	root := updateProject(t, "20260410-1200")
	skins := filepath.Join(t.TempDir(), "Skins")

	run := runInstall(t, skins, nil, "update", root, "--yes", "--no-skins", "--json")
	if run.code != 0 {
		t.Fatalf("exit code = %d, want 0 (stderr %q)", run.code, run.err)
	}
	if isDir(skins) {
		t.Error("--no-skins created the Skins directory")
	}
	if !fileExists(filepath.Join(root, "Solar2D/lua_modules/btree/init.lua")) {
		t.Error("--no-skins skipped the modules; only the skins are optional")
	}
	if got := pluginField(manifestOf(t, root), "digest"); got != sha256Hex(plugin) {
		t.Errorf("plugin.digest = %q, want the asset digest", got)
	}
}

// TestUpdateIsUpToDateUnlessForced: a second update for the recorded tag and
// digest downloads nothing, and the digest survives the manifest rewrite; a
// changed asset under the same tag (a different digest) or `--force` reinstalls
// (ISSUES #23, SPEC.md §7).
func TestUpdateIsUpToDateUnlessForced(t *testing.T) {
	plugin := pluginTGZ(t)
	stub := newInstallStub(t, []stubRelease{{tag: "20260518-1743", asset: true}}, plugin, sourceTGZ(t))
	serveReleaseFromStub(t, stub)

	root := updateProject(t, "20260410-1200")
	skins := filepath.Join(t.TempDir(), "Skins")
	args := []string{"update", root, "--yes", "--json", "--no-skins"}

	if run := runInstall(t, skins, nil, args...); run.code != 0 {
		t.Fatalf("first update exit code = %d, want 0 (stderr %q)", run.code, run.err)
	}
	if got := stub.requestsFor("/kwik5-plugin.tgz"); got != 1 {
		t.Fatalf("the first update made %d plugin downloads, want 1", got)
	}

	run := runInstall(t, skins, nil, args...)
	if run.code != 0 {
		t.Fatalf("second update exit code = %d, want 0 (stderr %q)", run.code, run.err)
	}
	if report := run.updateReport(t); report.Updated || report.After != report.Before {
		t.Errorf("report = %+v, want an up-to-date update", report)
	}
	if got := stub.requestsFor("/kwik5-plugin.tgz"); got != 1 {
		t.Errorf("an up-to-date update downloaded the plugin %d time(s) in total, want 1", got)
	}
	if got := pluginField(manifestOf(t, root), "digest"); got != sha256Hex(plugin) {
		t.Errorf("plugin.digest = %q, want the recorded digest to survive the rewrite", got)
	}

	run = runInstall(t, skins, nil, "update", root, "--yes", "--json", "--no-skins", "--force")
	if run.code != 0 {
		t.Fatalf("forced update exit code = %d, want 0 (stderr %q)", run.code, run.err)
	}
	if got := stub.requestsFor("/kwik5-plugin.tgz"); got != 2 {
		t.Errorf("plugin downloads = %d, want 2 (the first update and the forced one)", got)
	}
}

// TestUpdateTagPinsTheRelease: `--tag` installs that release, not the newest
// (SPEC.md §7).
func TestUpdateTagPinsTheRelease(t *testing.T) {
	plugin := pluginTGZ(t)
	stub := newInstallStub(t, []stubRelease{
		{tag: "20260701-0001", asset: true},
		{tag: "20260518-1743", asset: true},
	}, plugin, sourceTGZ(t))
	serveReleaseFromStub(t, stub)

	root := updateProject(t, "20260410-1200")
	run := runInstall(t, filepath.Join(t.TempDir(), "Skins"), nil,
		"update", root, "--yes", "--json", "--no-skins", "--tag", "20260518-1743")
	if run.code != 0 {
		t.Fatalf("exit code = %d, want 0 (stderr %q)", run.code, run.err)
	}
	if report := run.updateReport(t); report.After != "20260518-1743" {
		t.Errorf("report = %+v, want the pinned tag", report)
	}
	if got := pluginField(manifestOf(t, root), "tag"); got != "20260518-1743" {
		t.Errorf("plugin.tag = %q, want the pinned tag", got)
	}
	if !stub.askedFor("/releases/tags/20260518-1743") {
		t.Errorf("--tag did not read the pinned release: %v", stub.requests())
	}
}

// TestUpdateDryRunResolvesNothing: `--dry-run` writes nothing *and* resolves
// nothing, so the preview works offline. `kwik install --dry-run` is the preview
// that looks the release up and shows the digest it would install.
func TestUpdateDryRunResolvesNothing(t *testing.T) {
	// port 1 is never listening: an update that resolved the release would fail
	// with exit 4 instead of reporting the plan
	t.Setenv("KWIK_TEST_RELEASE_API", "http://127.0.0.1:1")

	root := updateProject(t, "20260410-1200")
	manifestBefore := mustRead(t, filepath.Join(root, ".kwik/project.json"))

	run := runInstall(t, filepath.Join(t.TempDir(), "Skins"), nil, "update", root, "--dry-run", "--json")
	if run.code != 0 {
		t.Fatalf("exit code = %d, want 0 (stderr %q)", run.code, run.err)
	}
	report := run.updateReport(t)
	if !report.DryRun || report.Updated {
		t.Errorf("report = %+v, want a plan", report)
	}
	if report.After != report.Before {
		t.Errorf("report = %+v, want before/after unchanged on a dry run", report)
	}
	if run.reads != 0 {
		t.Errorf("a dry run read stdin %d time(s); it must never prompt", run.reads)
	}
	if got := mustRead(t, filepath.Join(root, ".kwik/project.json")); got != manifestBefore {
		t.Error("a dry run modified the manifest")
	}
	if got := mustRead(t, filepath.Join(root, "Solar2D/lua_modules/kwiksher/kwik.lua")); !strings.Contains(got, "old") {
		t.Error("a dry run replaced the plugin tree")
	}
}

// TestUpdateInstallerFlagIsRefused: `kwik update --installer …` is a usage error
// now that the flag is gone; nothing is written.
func TestUpdateInstallerFlagIsRefused(t *testing.T) {
	root := updateProject(t, "20260410-1200")
	manifestBefore := mustRead(t, filepath.Join(root, ".kwik/project.json"))

	run := runInstall(t, filepath.Join(t.TempDir(), "Skins"), nil,
		"update", root, "--installer", "script", "--dry-run", "--json")
	if run.code != 1 {
		t.Fatalf("exit code = %d, want 1 (stderr %q)", run.code, run.err)
	}
	if !strings.Contains(run.err, "--installer was removed") {
		t.Errorf("stderr = %q, want the removal notice", run.err)
	}
	if got := mustRead(t, filepath.Join(root, ".kwik/project.json")); got != manifestBefore {
		t.Error("a refused flag modified the manifest")
	}
}

// ---------------------------------------------------------------------------
// `kwik new`: step 4 is the native installer (ROADMAP 7.4)
// ---------------------------------------------------------------------------

// localTemplateRepo builds a throwaway template repository: `kwik new` clones it
// exactly as it clones the real one, so the module step, the strip and the
// manifest can be exercised without the network. It has a `develop` branch (the
// CLI's default ref), a `.github/` entry, which step 3 strips, and an
// `update_kwik.sh` that installs the plugin the way the template's does — so
// `--installer script` has a script to run.
func localTemplateRepo(t *testing.T) string {
	t.Helper()
	if _, err := exec.LookPath("git"); err != nil {
		t.Skip("git is not on PATH")
	}
	repo := t.TempDir()
	mustWriteLua(t, filepath.Join(repo, "Solar2D/main.lua"), "return {}\n")
	mustWriteLua(t, filepath.Join(repo, ".github/ci.yml"), "on: push\n")
	mustWriteLua(t, filepath.Join(repo, "update_kwik.sh"), `#!/bin/sh
mkdir -p Solar2D/lua_modules/kwiksher
echo 'return { version = "script" }' > Solar2D/lua_modules/kwiksher/kwik.lua
`)

	runGit(t, repo, "init", "-q", "-b", "develop")
	runGit(t, repo, "add", "-A")
	runGit(t, repo, "-c", "user.name=kwik", "-c", "user.email=kwik@localhost",
		"commit", "-q", "-m", "template")
	return repo
}

func runGit(t *testing.T, dir string, args ...string) string {
	t.Helper()
	cmd := exec.Command("git", args...)
	cmd.Dir = dir
	out, err := cmd.CombinedOutput()
	if err != nil {
		t.Fatalf("git %s: %v (%s)", strings.Join(args, " "), err, out)
	}
	return string(out)
}

// TestNewInstallsNativelyFromALocalTemplate: `kwik new` step 4 is the native
// installer (SPEC.md §27.2, ROADMAP 7.4) — no shell-out to update_kwik — and it
// installs without the approval prompt, because `kwik new` *is* the request. The
// manifest records the tag, the verified digest and the install time (ISSUES
// #23), and `--json` prints that same manifest.
func TestNewInstallsNativelyFromALocalTemplate(t *testing.T) {
	plugin := pluginTGZ(t)
	stub := newInstallStub(t, []stubRelease{{tag: "20260518-1743", asset: true}}, plugin, sourceTGZ(t))
	serveReleaseFromStub(t, stub)

	template := localTemplateRepo(t)
	root := filepath.Join(t.TempDir(), "Demo")
	skins := filepath.Join(t.TempDir(), "Skins")

	run := runInstall(t, skins, nil,
		"new", "Demo", "--dir", root, "--template", template, "--no-exporter", "--json")
	if run.code != 0 {
		t.Fatalf("exit code = %d, want 0 (stderr %q)", run.code, run.err)
	}
	if run.reads != 0 {
		t.Errorf("kwik new read stdin %d time(s); it installs without a prompt", run.reads)
	}

	manifest := manifestOf(t, root)
	if got, _ := manifest["project"].(string); got != "Demo" {
		t.Errorf("project = %q, want Demo", got)
	}
	if got := pluginField(manifest, "tag"); got != "20260518-1743" {
		t.Errorf("plugin.tag = %q, want the installed tag", got)
	}
	if got := pluginField(manifest, "digest"); got != sha256Hex(plugin) {
		t.Errorf("plugin.digest = %q, want the asset digest", got)
	}
	if got := pluginField(manifest, "installedAt"); got == "" {
		t.Error("plugin.installedAt was not recorded")
	}

	var printed map[string]any
	if err := json.Unmarshal([]byte(run.out), &printed); err != nil {
		t.Fatalf("kwik new --json is not JSON: %v (%q)", err, run.out)
	}
	if got := pluginField(printed, "digest"); got != sha256Hex(plugin) {
		t.Errorf("the printed manifest digest = %q, want %q", got, sha256Hex(plugin))
	}

	if got := mustRead(t, filepath.Join(root, "Solar2D/lua_modules/kwiksher/kwik.lua")); !strings.Contains(got, `"new"`) {
		t.Errorf("plugin kwik.lua = %q, want the installed tarball's", got)
	}
	if !fileExists(filepath.Join(root, "Solar2D/lua_modules/btree/init.lua")) {
		t.Error("lua_modules/btree was not copied from the release source tarball")
	}
	for _, name := range []string{"kwikEditorLandscape.lua", "kwikEditorPortrait2x.lua"} {
		if !fileExists(filepath.Join(skins, name)) {
			t.Errorf("skin %s is missing from %s", name, skins)
		}
	}
	if fileExists(filepath.Join(root, ".github")) {
		t.Error("the stripped .github survived")
	}
	if !isDir(filepath.Join(root, ".git")) {
		t.Error("the initial git repository was not created")
	}
	if got := strings.TrimSpace(runGit(t, root, "rev-list", "--count", "HEAD")); got != "1" {
		t.Errorf("git rev-list --count HEAD = %q, want one initial commit", got)
	}
}

// TestNewNoModulesUsesTheReleaseTagAlone: `--no-modules` skips step 4 entirely,
// so the manifest still names the release channel's tag (as it always did) but
// records no digest — there is no install to verify (ISSUES #23).
func TestNewNoModulesUsesTheReleaseTagAlone(t *testing.T) {
	stub := newInstallStub(t, []stubRelease{{tag: "20260518-1743", asset: true}},
		pluginTGZ(t), sourceTGZ(t))
	serveReleaseFromStub(t, stub)

	template := localTemplateRepo(t)
	root := filepath.Join(t.TempDir(), "NoModules")

	run := runInstall(t, filepath.Join(t.TempDir(), "Skins"), nil,
		"new", "NoModules", "--dir", root, "--template", template, "--no-exporter", "--no-modules", "--json")
	if run.code != 0 {
		t.Fatalf("exit code = %d, want 0 (stderr %q)", run.code, run.err)
	}

	manifest := manifestOf(t, root)
	if got := pluginField(manifest, "tag"); got != "20260518-1743" {
		t.Errorf("plugin.tag = %q, want the release channel's tag", got)
	}
	if got := pluginField(manifest, "digest"); got != "" {
		t.Errorf("plugin.digest = %q, want nothing recorded with --no-modules", got)
	}
	if isDir(filepath.Join(root, "Solar2D/lua_modules/kwiksher")) {
		t.Error("--no-modules installed the plugin")
	}
	if !stub.askedFor("/releases/latest") {
		t.Error("the release channel did not go through the test override")
	}
	if got := stub.requestsFor("/kwik5-plugin.tgz"); got != 0 {
		t.Error("--no-modules downloaded the plugin")
	}
}

// TestNewInstallerFlagIsRefused: `kwik new --installer …` is a usage error now
// that the template's installer scripts are gone (Q5), and nothing is created.
func TestNewInstallerFlagIsRefused(t *testing.T) {
	template := localTemplateRepo(t)
	root := filepath.Join(t.TempDir(), "Scripted")

	run := runInstall(t, filepath.Join(t.TempDir(), "Skins"), nil,
		"new", "Scripted", "--dir", root, "--template", template,
		"--installer", "script", "--no-exporter", "--json")
	if run.code != 1 {
		t.Fatalf("exit code = %d, want 1 (stderr %q)", run.code, run.err)
	}
	if !strings.Contains(run.err, "--installer was removed") {
		t.Errorf("stderr = %q, want the removal notice", run.err)
	}
	if fileExists(filepath.Join(root, ".kwik/project.json")) {
		t.Error("a refused flag still created the project")
	}
}

// TestNewInstallFailureKeepsTheCheckoutHint: a failed module step keeps the
// installer's own exit code and diagnosis (5 here: no usable release asset) and
// adds the only next step there is — the checkout is kept, so fix the cause and
// run `kwik update` on it.
func TestNewInstallFailureKeepsTheCheckoutHint(t *testing.T) {
	stub := newInstallStub(t, []stubRelease{{tag: "20260701-0001", asset: false}},
		pluginTGZ(t), sourceTGZ(t))
	serveReleaseFromStub(t, stub)

	template := localTemplateRepo(t)
	root := filepath.Join(t.TempDir(), "Broken")

	run := runInstall(t, filepath.Join(t.TempDir(), "Skins"), nil,
		"new", "Broken", "--dir", root, "--template", template, "--no-exporter")
	if run.code != 5 {
		t.Fatalf("exit code = %d, want 5 (stderr %q)", run.code, run.err)
	}
	if !strings.Contains(run.err, "kwik update "+root) {
		t.Errorf("the failure does not point at `kwik update %s`: %q", root, run.err)
	}
	if !isDir(root) {
		t.Error("the checkout was removed by a failed install")
	}
}

// ---------------------------------------------------------------------------
// `kwik doctor`: the recorded digest (ROADMAP 7.4)
// ---------------------------------------------------------------------------

// doctorCheck is one entry of `doctor --json`'s check list. `notes` is an empty
// object when a check has none, so it is decoded raw (the way `doctor --json`'s
// own test does).
type doctorCheck struct {
	Name    string          `json:"name"`
	Status  string          `json:"status"`
	Message string          `json:"message"`
	Notes   json.RawMessage `json:"notes"`
}

// doctorCheckOf runs `kwik doctor --json` and returns the named check. The other
// checks are environment-dependent, so only the named one is asserted.
func doctorCheckOf(t *testing.T, root, name string) doctorCheck {
	t.Helper()
	_, out := runCLI(t, "doctor", root, "--json")

	var got struct {
		Checks []doctorCheck `json:"checks"`
	}
	if err := json.Unmarshal([]byte(out), &got); err != nil {
		t.Fatalf("doctor --json is not JSON: %v (%q)", err, out)
	}
	for _, check := range got.Checks {
		if check.Name == name {
			return check
		}
	}
	t.Fatalf("doctor reported no %q check (got %+v)", name, got.Checks)
	return doctorCheck{}
}

// writeManifest records the tag and digest an install leaves behind, for a
// project whose modules are in place.
func writeManifest(t *testing.T, root, digest string) {
	t.Helper()
	mustWriteLua(t, filepath.Join(root, ".kwik/project.json"), fmt.Sprintf(
		`{"manifestVersion":1,"project":"doctor","plugin":{"source":"Kwik-Dev/kwik5-project-template",`+
			`"tag":"20260518-1743","digest":%q}}`, digest))
}

// TestDoctorWarnsWhenTheRecordedDigestChanged: the recorded digest catches a
// re-uploaded asset under the same tag (ISSUES #23) — a warn, never a failure,
// so doctor's exit-code contract (2 on failure) is untouched.
func TestDoctorWarnsWhenTheRecordedDigestChanged(t *testing.T) {
	plugin := pluginTGZ(t)
	stub := newInstallStub(t, []stubRelease{{tag: "20260518-1743", asset: true}}, plugin, sourceTGZ(t))
	serveReleaseFromStub(t, stub)

	// the plugin tree is in place, so the modules check itself passes
	root := installProject(t, map[string]string{"kwik.lua": "return {}\n"})

	writeManifest(t, root, strings.Repeat("a", 64))
	check := doctorCheckOf(t, root, "channels")
	if check.Status != "warn" {
		t.Errorf("channels status = %q, want warn (message %q, notes %v)", check.Status, check.Message, check.Notes)
	}
	if text := check.Message + string(check.Notes); !strings.Contains(text, "replaced") {
		t.Errorf("the channel check does not say the asset was replaced: %q", text)
	}

	// the digest the release publishes is not a mismatch
	writeManifest(t, root, sha256Hex(plugin))
	if check := doctorCheckOf(t, root, "channels"); check.Status != "ok" {
		t.Errorf("release status = %q, want ok (message %q, notes %v)", check.Status, check.Message, check.Notes)
	}
}

// TestInstallTakesModulesFromTheTemplateWhenTheReleaseHasNone: the plugin
// repository publishes the plugin and no `Solar2D/lua_modules` — that is its real
// tree. While it was private the unauthenticated release lookup could not see it
// and fell back to the template's legacy release, which does carry the modules; the
// day it became public (issue #21) its own release won the lookup and every
// `kwik install` and `kwik new` died at step 4 with exit 8 on a missing directory.
// The installer now takes the modules from the template channel, which is where
// they live, and says so.
func TestInstallTakesModulesFromTheTemplateWhenTheReleaseHasNone(t *testing.T) {
	plugin := pluginTGZ(t)
	stub := newInstallStub(t, []stubRelease{{tag: "20261127-1200", asset: true}}, plugin, noModulesSourceTGZ(t))
	stub.templateSource = sourceTGZ(t)
	serveReleaseFromStub(t, stub)

	root := installProject(t, nil)
	run := runInstall(t, filepath.Join(t.TempDir(), "Skins"), nil,
		"install", root, "--yes", "--no-skins")
	if run.code != 0 {
		t.Fatalf("exit code = %d, want 0 (stderr %q)", run.code, run.err)
	}
	if !fileExists(filepath.Join(root, "Solar2D/lua_modules/btree/init.lua")) {
		t.Error("lua_modules/btree was not copied from the template release")
	}
	if fileExists(filepath.Join(root, "Solar2D/lua_modules/kwiksher/from_source.lua")) {
		t.Error("the source tarball's kwiksher was copied over the plugin tarball's")
	}
	if !stub.askedFor("/source-Kwik-Dev-kwik5-project-template.tgz") {
		t.Error("the installer never fetched the template channel's source tarball")
	}
}
