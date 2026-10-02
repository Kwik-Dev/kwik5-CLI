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
	digest   string // what the plugin asset claims to hash to ("sha256:…")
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
// (/repos/kwiksher/kwik5-project-template/releases) — only the origin changes.
// Test-only: nothing in the CLI's help or README mentions it.
func serveReleaseFromStub(t *testing.T, stub *installStub) {
	t.Helper()
	t.Setenv("KWIK_TEST_RELEASE_API", stub.URL)
}

// releaseJSON is one release object, with URLs pointing back at the stub.
func (s *installStub) releaseJSON(rel stubRelease) map[string]any {
	out := map[string]any{
		"tag_name":    rel.tag,
		"tarball_url": s.URL + "/source.tgz",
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

	if strings.HasSuffix(r.URL.Path, "/releases") {
		list := []map[string]any{}
		for _, rel := range s.releases {
			list = append(list, s.releaseJSON(rel))
		}
		writeStubJSON(w, list)
		return
	}
	if i := strings.Index(r.URL.Path, "/releases/tags/"); i >= 0 {
		tag := r.URL.Path[i+len("/releases/tags/"):]
		for _, rel := range s.releases {
			if rel.tag == tag {
				writeStubJSON(w, s.releaseJSON(rel))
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

// installRun is one `kwik install` in a fresh Lua state: the exit code, the
// `--json` document, everything written to stderr (the approval prompt), and how
// many times the command read stdin.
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
// which is what a non-interactive stdin does (SPEC.md §27.2 step 0).
func runInstall(t *testing.T, skins string, answer *string, args ...string) installRun {
	t.Helper()
	L := newLuaState(t, args...)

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

// TestInstallScriptInstallerIsTheFallback: `--installer script` keeps the
// template's own installer, and a dry run reports it without running it.
func TestInstallScriptInstallerIsTheFallback(t *testing.T) {
	root := installProject(t, nil)
	run := runInstall(t, filepath.Join(t.TempDir(), "Skins"), nil,
		"install", root, "--installer", "script", "--dry-run", "--json")
	if run.code != 0 {
		t.Fatalf("exit code = %d, want 0 (stderr %q)", run.code, run.err)
	}
	report := run.report(t)
	if report.Installer != "script" || report.Source != "script" {
		t.Errorf("report = %+v, want the script installer", report)
	}
	if !strings.Contains(report.Command, "update_kwik") {
		t.Errorf("command = %q, want the template's update_kwik script", report.Command)
	}
	if report.Changed {
		t.Error("a dry run changed something")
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
