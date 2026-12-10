package host

// host/prompt.go — hidden terminal input for secrets (`kwik cloud login`).
//
// A licence key typed in clear view ends up in a screen recording, so the prompt
// has to turn echo off. It cannot be done from Lua in a child shell: `kwik.exec`
// captures the child's output but leaves cmd.Stdin nil (host/exec.go, execFn), so
// the child reads /dev/null. That made the old `stty -echo; IFS= read` prompt fail
// in *every* terminal — typed key or not — with "could not read the key with echo
// off", which reads like a TTY problem and was never one.
//
// The terminal belongs to this process, so the prompt lives here, next to the fd
// that owns it. `charmbracelet/x/term` is already a direct dependency (host/tui.go).

import (
	"fmt"
	"os"

	xterm "github.com/charmbracelet/x/term"
	lua "github.com/yuin/gopher-lua"
)

// promptSecretFn implements kwik.prompt_secret(prompt) -> key | nil, err.
//
// The prompt goes to stderr so stdout stays machine-readable for `--json`, and the
// key is never put in a frame, argv, or log. A non-terminal stdin is reported as an
// error naming the flag that works instead of returning an empty string: `--key-stdin`
// is what CI, agents and pipes are supposed to use, and saying so is the whole
// difference between a fix and another mystery.
func promptSecretFn(L *lua.LState) int {
	prompt := L.OptString(1, "key (input hidden): ")
	fd := os.Stdin.Fd()
	if !xterm.IsTerminal(fd) {
		return fail(L, "stdin is not a terminal — pipe the key instead: kwik cloud login --key-stdin")
	}
	fmt.Fprint(os.Stderr, prompt)
	b, err := xterm.ReadPassword(fd)
	// The newline is ours: the terminal never echoes the Enter that ended the read.
	fmt.Fprintln(os.Stderr)
	if err != nil {
		return fail(L, "cannot read the key with echo off: %v", err)
	}
	return ok(L, lua.LString(string(b)))
}
