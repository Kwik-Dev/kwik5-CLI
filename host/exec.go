package host

import (
	"bytes"
	"os"
	"os/exec"
	"runtime"

	lua "github.com/yuin/gopher-lua"
)

// shellCommand wraps a command string so Lua can pass a single string, as the
// installer scripts and git invocations do.
func shellCommand(cmdstr string) (string, []string) {
	if runtime.GOOS == "windows" {
		return "cmd", []string{"/c", cmdstr}
	}
	return "sh", []string{"-c", cmdstr}
}

// buildCmd applies opts (cwd, env) to cmd.
func buildCmd(L *lua.LState, cmdstr string, opts *lua.LTable) *exec.Cmd {
	name, args := shellCommand(cmdstr)
	cmd := exec.Command(name, args...)

	if opts != nil {
		if cwd := opts.RawGetString("cwd"); cwd != lua.LNil {
			cmd.Dir = lua.LVAsString(cwd)
		}
		if env := opts.RawGetString("env"); env != lua.LNil {
			if envTbl, isTbl := env.(*lua.LTable); isTbl {
				envTbl.ForEach(func(k, v lua.LValue) {
					cmd.Env = append(cmd.Env, lua.LVAsString(k)+"="+lua.LVAsString(v))
				})
				cmd.Env = append(os.Environ(), cmd.Env...)
			}
		}
	}
	return cmd
}

// optionalTable returns argument n as a table, or nil.
func optionalTable(L *lua.LState, n int) *lua.LTable {
	v := L.Get(n)
	if tbl, isTbl := v.(*lua.LTable); isTbl {
		return tbl
	}
	return nil
}

// execFn implements kwik.exec(cmd, opts) -> { code, stdout, stderr }.
//
// A non-zero exit is NOT an error: Lua decides what a failure means. The
// function only reports an error when the shell itself cannot be started.
func execFn(L *lua.LState) int {
	cmdstr := L.CheckString(1)
	cmd := buildCmd(L, cmdstr, optionalTable(L, 2))

	var out, errBuf bytes.Buffer
	cmd.Stdout = &out
	cmd.Stderr = &errBuf

	code := 0
	if err := cmd.Run(); err != nil {
		if ee, isExit := err.(*exec.ExitError); isExit {
			code = ee.ExitCode()
		} else {
			// Shell missing, permission denied, bad cwd …
			return fail(L, "cannot run %q: %v", cmdstr, err)
		}
	}

	tbl := L.NewTable()
	tbl.RawSetString("code", lua.LNumber(code))
	tbl.RawSetString("stdout", lua.LString(out.String()))
	tbl.RawSetString("stderr", lua.LString(errBuf.String()))
	return ok(L, tbl)
}

// execStreamFn implements kwik.exec_stream(cmd, opts) -> code, inheriting the
// terminal so long installers show live progress.
func execStreamFn(L *lua.LState) int {
	cmdstr := L.CheckString(1)
	cmd := buildCmd(L, cmdstr, optionalTable(L, 2))
	cmd.Stdout = os.Stdout
	cmd.Stderr = os.Stderr
	cmd.Stdin = os.Stdin

	code := 0
	if err := cmd.Run(); err != nil {
		if ee, isExit := err.(*exec.ExitError); isExit {
			code = ee.ExitCode()
		} else {
			return fail(L, "cannot run %q: %v", cmdstr, err)
		}
	}
	return ok(L, lua.LNumber(code))
}

// spawnFn implements kwik.spawn(cmd, opts) -> pid | nil, err.
//
// The process is started detached and never waited on by the CLI: `kwik run`
// launches a GUI application that would otherwise block until it is quit.
func spawnFn(L *lua.LState) int {
	cmdstr := L.CheckString(1)
	cmd := buildCmd(L, cmdstr, optionalTable(L, 2))
	cmd.Stdout = nil
	cmd.Stderr = nil
	cmd.Stdin = nil

	if err := cmd.Start(); err != nil {
		return fail(L, "cannot start %q: %v", cmdstr, err)
	}
	pid := cmd.Process.Pid
	// Release the process handle in the background so it is not left as a
	// zombie when the child exits.
	go func() { _ = cmd.Wait() }()

	return ok(L, lua.LNumber(pid))
}

// envFn implements kwik.env(name) -> value|nil.
func envFn(L *lua.LState) int {
	v, found := os.LookupEnv(L.CheckString(1))
	if !found {
		return ok(L, lua.LNil)
	}
	return ok(L, lua.LString(v))
}
