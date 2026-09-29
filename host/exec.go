package host

import (
	"bytes"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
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

// openLog returns the file named by opts.log, creating parent directories as
// needed, or nil when opts.log is unset.
func openLog(opts *lua.LTable) (*os.File, error) {
	if opts == nil {
		return nil, nil
	}
	v := opts.RawGetString("log")
	if v == lua.LNil {
		return nil, nil
	}

	path := lua.LVAsString(v)
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return nil, fmt.Errorf("cannot create log directory: %w", err)
	}
	f, err := os.Create(path)
	if err != nil {
		return nil, fmt.Errorf("cannot open log %s: %w", path, err)
	}
	return f, nil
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
// terminal so long installers and `kwik run --follow` show live progress.
//
// opts.log tees the child's output into that file as well, so a watched run is
// also recorded for later reading.
func execStreamFn(L *lua.LState) int {
	cmdstr := L.CheckString(1)
	opts := optionalTable(L, 2)
	cmd := buildCmd(L, cmdstr, opts)

	logFile, err := openLog(opts)
	if err != nil {
		return fail(L, "%v", err)
	}
	if logFile != nil {
		defer logFile.Close()
		cmd.Stdout = io.MultiWriter(os.Stdout, logFile)
		cmd.Stderr = io.MultiWriter(os.Stderr, logFile)
	} else {
		cmd.Stdout = os.Stdout
		cmd.Stderr = os.Stderr
	}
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
//
// opts.log redirects the child's stdout+stderr into that file. Since the CLI
// exits immediately, that log is the only record of what a detached process
// printed — which is what makes `kwik run` usable by an agent. The file is kept
// open until the child exits, then closed.
func spawnFn(L *lua.LState) int {
	cmdstr := L.CheckString(1)
	opts := optionalTable(L, 2)
	cmd := buildCmd(L, cmdstr, opts)

	logFile, err := openLog(opts)
	if err != nil {
		return fail(L, "%v", err)
	}
	if logFile != nil {
		cmd.Stdout = logFile
		cmd.Stderr = logFile
	}

	if err := cmd.Start(); err != nil {
		if logFile != nil {
			_ = logFile.Close()
		}
		return fail(L, "cannot start %q: %v", cmdstr, err)
	}

	pid := cmd.Process.Pid
	// Reap the child, then release the log handle.
	go func() {
		_ = cmd.Wait()
		if logFile != nil {
			_ = logFile.Close()
		}
	}()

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
