package host

import (
	"os"
	"path/filepath"
	"runtime"

	lua "github.com/yuin/gopher-lua"
)

// simulatorCandidateList is the platform-specific search order for the
// Solar2D / Corona Simulator executable. Lua owns the documented override
// order (--solar2d, KWIK_SOLAR2D_PATH, manifest, default); this list is the
// "default" step, and it doubles as the list doctor prints when nothing is
// found.
func simulatorCandidateList() []string {
	home, _ := os.UserHomeDir()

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

// platformFn implements kwik.platform() -> {os, arch}.
func platformFn(L *lua.LState) int {
	tbl := L.NewTable()
	tbl.RawSetString("os", lua.LString(runtime.GOOS))
	tbl.RawSetString("arch", lua.LString(runtime.GOARCH))
	return ok(L, tbl)
}
