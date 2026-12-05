// Command kwik is the Go host for the kwik5 CLI.
//
// It creates a gopher-lua state, registers the `kwik.*` syscall surface, loads
// the Lua command scripts (embedded, or from --lua-dir during development), and
// runs lua/cli.lua. All CLI behaviour lives in Lua; see SPEC.md §4.
package main

import (
	"flag"
	"fmt"
	"os"

	kwik "github.com/Kwik-Dev/kwik5-CLI"
	"github.com/Kwik-Dev/kwik5-CLI/host"

	lua "github.com/yuin/gopher-lua"
)

// version is the CLI version reported by `kwik version`, written into
// `.kwik/project.json` by `kwik update`, and compared against a plugin release's
// `requires.cli` floor. The release tag does not set it — `.goreleaser.yaml`
// passes only `-s -w` — so this constant is bumped with the release.
const version = "0.2.1"

// exitLuaError is SPEC.md §13 exit code 10: an uncaught Lua-level error, i.e. a
// bug in the CLI rather than a diagnosed user-facing failure.
const exitLuaError = 10

func main() {
	luaDir := flag.String("lua-dir", "",
		"load the Lua command scripts from this directory instead of the embedded copy (development)")
	flag.Parse()

	// flag.Parse stops at the first non-flag argument, so subcommand flags
	// (kwik new MyBook --force) arrive untouched in flag.Args().
	args := flag.Args()

	L := lua.NewState()
	defer L.Close()

	host.Register(L, host.Options{Version: version, Args: args, Resources: kwik.ShareFS})

	if err := kwik.PreloadLua(L, *luaDir); err != nil {
		fmt.Fprintf(os.Stderr, "kwik: %v\n", err)
		os.Exit(exitLuaError)
	}

	if err := L.DoString("local cli = require(\"cli\")\nreturn cli.main(kwik.args())"); err != nil {
		fmt.Fprintf(os.Stderr, "kwik: %v\n", err)
		os.Exit(exitLuaError)
	}

	os.Exit(exitCodeFrom(L))
}

// exitCodeFrom reads the exit code lua/cli.lua returned.
func exitCodeFrom(L *lua.LState) int {
	if L.GetTop() == 0 {
		return 0
	}
	code := int(lua.LVAsNumber(L.Get(-1)))
	if code < 0 || code > 125 {
		return exitLuaError
	}
	return code
}
