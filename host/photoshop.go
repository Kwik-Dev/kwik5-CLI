package host

import (
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"

	lua "github.com/yuin/gopher-lua"
)

// photoshop.go — finding and detecting Adobe Photoshop (SPEC.md §28).
//
// Only two primitives: the candidate list (so Lua can resolve a path the same
// way it resolves the Simulator — --path, then env, then this list) and a
// process check. Launching is kwik.spawn plus `open -a` / `start`, which the
// Lua side already has primitives for.

// photoshopCandidateList returns the platform defaults, newest first.
//
// macOS ships Photoshop as an app bundle with the version in the path, so the
// list is globbed rather than enumerated; Windows uses a fixed Program Files
// layout with the version in the folder name.
//
// Under WSL the answer is the *Windows* install (SPEC §12): the CLI is a Linux
// binary and Photoshop is a Windows program, so the same glob is run against
// /mnt/c. Without this the list is empty there and `kwik exporter` cannot even
// name what it is missing.
func photoshopCandidateList() []string {
	if isWSL() {
		var out []string
		for _, pattern := range []string{
			"/mnt/c/Program Files/Adobe/Adobe Photoshop */Photoshop.exe",
			"/mnt/c/Program Files/Adobe/Adobe Photoshop*/Photoshop.exe",
		} {
			matches, err := filepath.Glob(pattern)
			if err != nil {
				continue
			}
			out = append(out, matches...)
		}
		sortDescending(out)
		return out
	}

	switch runtime.GOOS {
	case "darwin":
		patterns := []string{
			"/Applications/Adobe Photoshop */Adobe Photoshop *.app",
			"/Applications/Adobe Photoshop*.app",
		}
		var out []string
		for _, pattern := range patterns {
			matches, err := filepath.Glob(pattern)
			if err != nil {
				continue
			}
			out = append(out, matches...)
		}
		// Newest version first, so "Adobe Photoshop 2026" beats "2024".
		sortDescending(out)
		return out
	case "windows":
		patterns := []string{
			`C:\Program Files\Adobe\Adobe Photoshop *\Photoshop.exe`,
			`C:\Program Files (x86)\Adobe\Adobe Photoshop *\Photoshop.exe`,
		}
		var out []string
		for _, pattern := range patterns {
			matches, err := filepath.Glob(pattern)
			if err != nil {
				continue
			}
			out = append(out, matches...)
		}
		sortDescending(out)
		return out
	default:
		return nil
	}
}

// sortDescending is a tiny insertion sort: candidate lists are a handful of
// entries, and importing sort for one reversed comparison is not worth it.
func sortDescending(values []string) {
	for i := 1; i < len(values); i++ {
		for j := i; j > 0 && values[j] > values[j-1]; j-- {
			values[j], values[j-1] = values[j-1], values[j]
		}
	}
}

// photoshopCandidatesFn implements kwik.photoshop_candidates() -> {path, …}.
//
// The host does not filter by existence: the list is what `doctor` prints, and
// showing a candidate that is not installed is the point of a candidate list.
func photoshopCandidatesFn(L *lua.LState) int {
	tbl := L.NewTable()
	for i, path := range photoshopCandidateList() {
		tbl.RawSetInt(i+1, lua.LString(path))
	}
	L.Push(tbl)
	return 1
}

// appRunningFn implements kwik.app_running(needle) -> bool.
//
// A process check, not a path check: Photoshop's executable path varies by
// version, and "is it up" is what decides whether an export can run at all.
func appRunningFn(L *lua.LState) int {
	needle := L.CheckString(1)
	L.Push(lua.LBool(appRunning(needle)))
	return 1
}

func appRunning(needle string) bool {
	if strings.TrimSpace(needle) == "" {
		return false
	}
	switch {
	case runtime.GOOS == "windows":
		return tasklistRunning("tasklist", needle)
	case isWSL():
		// pgrep only sees WSL processes, so the Windows side has to answer: a
		// shell command line that merely mentions "Adobe Photoshop" would
		// otherwise report Photoshop as running (observed, SPEC §12).
		tasklist := windowsExe("tasklist.exe")
		if tasklist == "" {
			return false
		}
		return tasklistRunning(tasklist, needle)
	default:
		// pgrep matches the full command line, which is how the app bundle path
		// is visible.
		return exec.Command("pgrep", "-f", needle).Run() == nil
	}
}

// tasklistRunning asks Windows whether an image is running.
//
// The CSV form is matched rather than the human message: tasklist's "no tasks"
// line is localized, so looking for it works in English and nowhere else. A row
// carries the image name in its first field, which is what this looks for.
func tasklistRunning(tasklist, needle string) bool {
	name := needle
	if !strings.HasSuffix(strings.ToLower(name), ".exe") {
		name += ".exe"
	}
	out, err := exec.Command(tasklist, "/FI", "IMAGENAME eq "+name, "/FO", "CSV", "/NH").Output()
	if err != nil {
		return false
	}
	for _, line := range strings.Split(string(out), "\n") {
		if strings.Contains(strings.ToLower(line), strings.ToLower(name)) {
			return true
		}
	}
	return false
}
