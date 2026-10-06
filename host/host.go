// Package host is the thin syscall surface exposed to the Lua CLI.
//
// It deliberately contains no CLI logic: argument parsing, subcommand
// behaviour, messages and exit codes all live in lua/. See SPEC.md §4.1.
package host

import (
	"fmt"
	"io/fs"

	lua "github.com/yuin/gopher-lua"
)

// Options configures the `kwik` table registered into the Lua state.
type Options struct {
	// Version is the CLI version reported by kwik.host_version().
	Version string
	// Args is os.Args[1:] as seen by the Lua CLI.
	Args []string
	// Resources is the embedded `share/` tree (kwik.ShareFS) that backs
	// kwik.resource.read. Nil disables the primitive, which then reports miss.
	Resources fs.FS
}

// Register installs the `kwik` global and its sub-tables into L.
func Register(L *lua.LState, opts Options) {
	mod := L.NewTable()

	set := func(tbl *lua.LTable, name string, fn lua.LGFunction) {
		tbl.RawSetString(name, L.NewFunction(fn))
	}

	set(mod, "platform", platformFn)
	set(mod, "exec", execFn)
	set(mod, "exec_stream", execStreamFn)
	set(mod, "spawn", spawnFn)
	set(mod, "simulator_path", simulatorPathFn)
	set(mod, "simulator_candidates", simulatorCandidatesFn)
	set(mod, "skins_dir", skinsDirFn)
	set(mod, "env", envFn)
	set(mod, "args", argsFn(opts.Args))
	set(mod, "json_encode", jsonEncodeFn)
	set(mod, "json_decode", jsonDecodeFn)
	set(mod, "host_version", func(L *lua.LState) int {
		L.Push(lua.LString(opts.Version))
		return 1
	})

	fsTbl := L.NewTable()
	set(fsTbl, "exists", fsExistsFn)
	set(fsTbl, "read", fsReadFn)
	set(fsTbl, "sha256", fsSHA256Fn)
	set(fsTbl, "write", fsWriteFn)
	set(fsTbl, "mkdir", fsMkdirFn)
	set(fsTbl, "rm_rf", fsRmRFFn)
	set(fsTbl, "copy_tree", fsCopyTreeFn)
	set(fsTbl, "list", fsListFn)
	set(fsTbl, "is_file", fsIsFileFn)
	set(fsTbl, "is_dir", fsIsDirFn)
	mod.RawSetString("fs", fsTbl)

	httpTbl := L.NewTable()
	set(httpTbl, "download", httpDownloadFn)
	set(httpTbl, "request", httpRequestFn)
	mod.RawSetString("http", httpTbl)

	imageTbl := L.NewTable()
	set(imageTbl, "write", imageWriteFn)
	mod.RawSetString("image", imageTbl)

	archiveTbl := L.NewTable()
	set(archiveTbl, "extract", archiveExtractFn)
	mod.RawSetString("archive", archiveTbl)

	resourceTbl := L.NewTable()
	set(resourceTbl, "read", resourceReadFn(opts.Resources))
	mod.RawSetString("resource", resourceTbl)

	exporterTbl := L.NewTable()
	set(exporterTbl, "paths", exporterPathsFn)
	set(exporterTbl, "heartbeat", exporterHeartbeatFn)
	set(exporterTbl, "queue", exporterQueueFn)
	set(exporterTbl, "run", exporterRunFn)
	set(exporterTbl, "enqueue", exporterEnqueueFn)
	set(exporterTbl, "take_result", exporterTakeResultFn)
	set(exporterTbl, "sweep", exporterSweepFn)
	set(exporterTbl, "serve_start", exporterServeStartFn)
	set(exporterTbl, "serve_wait", exporterServeWaitFn)
	set(exporterTbl, "serve_stop", exporterServeStopFn)
	mod.RawSetString("exporter", exporterTbl)

	set(mod, "photoshop_candidates", photoshopCandidatesFn)
	set(mod, "app_running", appRunningFn)

	L.SetGlobal("kwik", mod)
}

// argsFn returns the argv table captured at startup.
func argsFn(args []string) lua.LGFunction {
	return func(L *lua.LState) int {
		tbl := L.NewTable()
		for i, a := range args {
			tbl.RawSetInt(i+1, lua.LString(a))
		}
		L.Push(tbl)
		return 1
	}
}

// fail pushes (nil, message) — the error convention used across kwik.*.
func fail(L *lua.LState, format string, args ...any) int {
	L.Push(lua.LNil)
	L.Push(lua.LString(fmt.Sprintf(format, args...)))
	return 2
}

// ok pushes a single success value.
func ok(L *lua.LState, v lua.LValue) int {
	L.Push(v)
	return 1
}
