package host

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"sync"

	lua "github.com/yuin/gopher-lua"
)

// isWSL reports whether this process runs inside the Windows Subsystem for Linux.
//
// A Linux build inside WSL is the supported Windows setup (SPEC §12): the CLI is
// `linux`, but the Simulator it must launch, the paths it must pass it and the
// window it must bring forward are all Windows'.
//
// WSL sets WSL_DISTRO_NAME (and WSL_INTEROP in WSL2) in the environment; older
// setups only say so in the kernel release string ("4.4.0-19041-Microsoft",
// "5.15.90.1-microsoft-standard-WSL2"), so both are checked. A container image
// of the same distro is not WSL, and must stay on the Linux path.
func isWSL() bool {
	if runtime.GOOS != "linux" {
		return false
	}
	if os.Getenv("WSL_DISTRO_NAME") != "" || os.Getenv("WSL_INTEROP") != "" {
		return true
	}
	for _, p := range []string{"/proc/sys/kernel/osrelease", "/proc/version"} {
		b, err := os.ReadFile(p)
		if err != nil {
			continue
		}
		if strings.Contains(strings.ToLower(string(b)), "microsoft") {
			return true
		}
	}
	return false
}

// wslSimulatorCandidates is the Windows Simulator's search order, seen from WSL.
//
// The Windows install is the only Simulator a WSL run may launch — a Linux snap or
// /opt Solar2D inside the distro is a different runtime, not a fallback — so this
// list replaces the Linux one entirely (SPEC §12). The 32-bit installer puts the
// Simulator in "Program Files (x86)" on a 64-bit machine, which is why that comes
// first. Per-user installs are covered for the common case where the Windows
// profile name equals the WSL user name; the rest needs KWIK_SOLAR2D_PATH.
func wslSimulatorCandidates() []string {
	const mnt = "/mnt/c"
	out := []string{
		mnt + "/Program Files (x86)/Corona Labs/Corona/Corona Simulator.exe",
		mnt + "/Program Files/Corona Labs/Corona/Corona Simulator.exe",
		mnt + "/Program Files (x86)/Solar2D/Solar2D Simulator.exe",
		mnt + "/Program Files/Solar2D/Solar2D Simulator.exe",
	}
	if user := os.Getenv("USER"); user != "" {
		profile := filepath.Join(mnt, "Users", user)
		out = append(out,
			filepath.Join(profile, "AppData/Local/Programs/Solar2D/Solar2D Simulator.exe"),
			filepath.Join(profile, "AppData/Local/Corona Labs/Corona/Corona Simulator.exe"),
		)
	}
	return out
}

// simulatorCandidateList is the platform-specific search order for the
// Solar2D / Corona Simulator executable. Lua owns the documented override
// order (--solar2d, KWIK_SOLAR2D_PATH, manifest, default); this list is the
// "default" step, and it doubles as the list doctor prints when nothing is
// found.
func simulatorCandidateList() []string {
	home, _ := os.UserHomeDir()

	if isWSL() {
		return wslSimulatorCandidates()
	}

	switch runtime.GOOS {
	case "darwin":
		return []string{
			"/Applications/Corona/Corona Simulator.app/Contents/MacOS/Corona Simulator",
			filepath.Join(home, "Applications/Corona/Corona Simulator.app/Contents/MacOS/Corona Simulator"),
		}
	case "windows":
		candidates := []string{
			filepath.Join(os.Getenv("ProgramFiles"), "Corona Labs", "Corona", "Corona Simulator.exe"),
			filepath.Join(os.Getenv("LOCALAPPDATA"), "Corona Labs", "Corona", "Corona Simulator.exe"),
		}
		return candidates
	default:
		return []string{"/opt/Corona/Corona Simulator"}
	}
}

// simulatorPathFn implements kwik.simulator_path() -> path|nil.
// KWIK_SOLAR2D_PATH wins; otherwise the first existing candidate.
func simulatorPathFn(L *lua.LState) int {
	if v := os.Getenv("KWIK_SOLAR2D_PATH"); v != "" {
		return ok(L, lua.LString(v))
	}
	for _, c := range simulatorCandidateList() {
		if st, err := os.Stat(c); err == nil && !st.IsDir() {
			return ok(L, lua.LString(c))
		}
	}
	return ok(L, lua.LNil)
}

// simulatorCandidatesFn implements kwik.simulator_candidates() -> {paths}.
func simulatorCandidatesFn(L *lua.LState) int {
	tbl := L.NewTable()
	for i, c := range simulatorCandidateList() {
		tbl.RawSetInt(i+1, lua.LString(c))
	}
	return ok(L, tbl)
}

// skinsDirFn implements kwik.skins_dir() -> path. The directory may not exist
// yet; the installer creates it.
func skinsDirFn(L *lua.LState) int {
	home, _ := os.UserHomeDir()

	var dir string
	switch runtime.GOOS {
	case "darwin":
		dir = filepath.Join(home, "Library/Application Support/Corona/Simulator/Skins")
	case "windows":
		dir = filepath.Join(os.Getenv("APPDATA"), "Corona", "Simulator", "Skins")
	default:
		dir = filepath.Join(home, ".corona", "Simulator", "Skins")
	}
	return ok(L, lua.LString(dir))
}

// platformFn implements kwik.platform() -> {os, arch, wsl}.
//
// `os` stays the Go build's GOOS — under WSL that is "linux", which is what the
// binary is — and `wsl` is the flag a caller branches on when the *Simulator* is
// a Windows program. `lib/shell` uses `os` (quoting is POSIX under WSL); `run`
// uses `os == "windows" or wsl` (the Simulator is not).
func platformFn(L *lua.LState) int {
	tbl := L.NewTable()
	tbl.RawSetString("os", lua.LString(runtime.GOOS))
	tbl.RawSetString("arch", lua.LString(runtime.GOARCH))
	tbl.RawSetString("wsl", lua.LBool(isWSL()))
	return ok(L, tbl)
}

// isWindowsForm reports whether p is already a path a Windows program can open:
// a drive path (C:\\..., C:/...) or a UNC share (\\\\server\\share\\...).
func isWindowsForm(p string) bool {
	if len(p) >= 3 && p[1] == ':' && (p[2] == '\\' || p[2] == '/') &&
		((p[0] >= 'a' && p[0] <= 'z') || (p[0] >= 'A' && p[0] <= 'Z')) {
		return true
	}
	return strings.HasPrefix(p, `\\`)
}

// windowsPathFn implements kwik.windows_path(path) -> wpath|nil, err.
//
// Translates a WSL path to the Windows form a Windows program can open
// (/mnt/c/Books/MyBook/Solar2D/main.lua -> C:\Books\MyBook\Solar2D\main.lua).
//
// Off WSL the path is already in the form its own programs want, so it is
// returned unchanged; that keeps the caller a single expression. A Windows-form
// path is returned unchanged everywhere, and not just because there is nothing to
// do: wslpath would *escape* it -- WSL writes `:` and `\` into the private-use
// area (U+F03A, U+F05C) so that path lists stay unambiguous, and a Windows
// program cannot open those bytes. Anything else is made absolute first: the
// Simulator is a separate process with its own working directory, so a relative
// path is the wrong thing to hand it even when it happens to resolve. The
// translation itself is wslpath's, which ships with WSL, and it fails loudly
// rather than guessing: a wrong path would launch the Simulator on a project it
// cannot read.
func windowsPathFn(L *lua.LState) int {
	p := L.CheckString(1)
	translated, err := toWindowsPath(p, isWSL())
	if err != nil {
		return fail(L, "%v", err)
	}
	return ok(L, lua.LString(translated))
}

// toWindowsPath is windowsPathFn without the Lua, and with the decision passed in
// rather than read from the machine: `wsl` is what makes the translation happen,
// so a test can exercise both answers on any host (the branch that asks wslpath
// is unreachable on macOS CI otherwise, which is how a broken test got past a
// local run).
func toWindowsPath(p string, wsl bool) (string, error) {
	if !wsl || isWindowsForm(p) {
		return p, nil
	}
	abs, err := filepath.Abs(p)
	if err != nil {
		return "", fmt.Errorf("cannot resolve %q: %v", p, err)
	}
	out, err := exec.Command("wslpath", "-w", abs).Output()
	if err != nil {
		return "", fmt.Errorf("wslpath -w failed for %q: %v", abs, err)
	}
	translated := strings.TrimSpace(string(out))
	if translated == "" {
		return "", fmt.Errorf("wslpath -w returned nothing for %q", abs)
	}
	return translated, nil
}

// ---------------------------------------------------------------------------
// the Windows side, seen from WSL (SPEC §12)
// ---------------------------------------------------------------------------

var (
	system32Once sync.Once
	system32Dir  string
)

// windowsSystem32 is C:\Windows\System32 as a WSL path.
//
// Derived with `wslpath -u` rather than assumed to be /mnt/c: the drive's mount
// point is configurable, and $PATH cannot be relied on either — WSL's
// `appendWindowsPath` is a setting and this distro does not carry C:\Windows on
// it. The literal /mnt/c is the fallback for a distro where wslpath is missing.
func windowsSystem32() string {
	system32Once.Do(func() {
		if out, err := exec.Command("wslpath", "-u", `C:\Windows\System32`).Output(); err == nil {
			dir := strings.TrimSpace(string(out))
			if dir != "" {
				if st, err := os.Stat(dir); err == nil && st.IsDir() {
					system32Dir = dir
					return
				}
			}
		}
		system32Dir = "/mnt/c/Windows/System32"
	})
	return system32Dir
}

// windowsExe resolves a Windows tool by its path relative to System32
// ("taskkill.exe", "WindowsPowerShell/v1.0/powershell.exe"). It returns "" when
// the tool is neither in System32 nor on $PATH, so a caller can degrade instead
// of running a command that cannot be found.
func windowsExe(rel string) string {
	if !isWSL() {
		return ""
	}
	path := windowsSystem32() + "/" + rel
	if st, err := os.Stat(path); err == nil && !st.IsDir() {
		return path
	}
	if p, err := exec.LookPath(filepath.Base(rel)); err == nil {
		return p
	}
	return ""
}

// windowsExeFn implements kwik.windows_exe(relpath) -> path|nil.
//
// The Lua side needs the same resolution (`lib/editor` to stop a Simulator,
// `lib/photoshop` to ask whether Photoshop is up), and a second implementation
// there would drift from this one.
func windowsExeFn(L *lua.LState) int {
	p := windowsExe(L.CheckString(1))
	if p == "" {
		return ok(L, lua.LNil)
	}
	return ok(L, lua.LString(p))
}

// stdoutIsTerminal reports whether stdout is a terminal rather than a pipe or a file.
//
// It exists for one decision: a command that updates in place (`kwik cloud wait`) may only
// use carriage returns and ANSI erases when a person is watching. Piped into `tee`, a log
// file or a CI capture those bytes are garbage in the middle of a line, so the same command
// prints complete lines instead. stdlib only — a dependency for one stat is not worth it.
func stdoutIsTerminal() bool {
	st, err := os.Stdout.Stat()
	if err != nil {
		return false
	}
	return st.Mode()&os.ModeCharDevice != 0
}

// stdoutTTYFn implements kwik.stdout_tty() -> boolean.
func stdoutTTYFn(L *lua.LState) int {
	return ok(L, lua.LBool(stdoutIsTerminal()))
}
