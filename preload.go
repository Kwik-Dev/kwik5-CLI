package kwik

import (
	"bytes"
	"fmt"
	"io/fs"
	"os"
	"strings"

	lua "github.com/yuin/gopher-lua"
)

// PreloadLua registers every .lua file under lua/ as a module, so Lua code can
// `require("cli")` and `require("lib.log")` without touching the filesystem.
//
// When dir is non-empty the scripts are read from disk instead of the embedded
// copy, which is what makes `kwik --lua-dir <dir>` useful during development.
func PreloadLua(L *lua.LState, dir string) error {
	var (
		fsys fs.FS = LuaFS
		base       = "lua"
	)
	if dir != "" {
		info, err := os.Stat(dir)
		if err != nil {
			return fmt.Errorf("--lua-dir %s: %w", dir, err)
		}
		if !info.IsDir() {
			return fmt.Errorf("--lua-dir %s is not a directory", dir)
		}
		fsys = os.DirFS(dir)
		base = "."
	}

	count := 0
	err := fs.WalkDir(fsys, base, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if d.IsDir() || !strings.HasSuffix(p, ".lua") {
			return nil
		}

		rel := p
		if base != "." {
			rel = strings.TrimPrefix(p, base+"/")
		}
		modname := strings.ReplaceAll(strings.TrimSuffix(rel, ".lua"), "/", ".")

		src, err := fs.ReadFile(fsys, p)
		if err != nil {
			return err
		}

		L.PreloadModule(modname, luaLoader(modname, src))
		count++
		return nil
	})
	if err != nil {
		return fmt.Errorf("loading lua modules: %w", err)
	}
	if count == 0 {
		return fmt.Errorf("no Lua modules found (base %q)", base)
	}
	return nil
}

// luaLoader compiles an embedded Lua file and returns its module value.
// gopher-lua's require expects package.preload[name] to be a function that
// yields the module, which is the shape PreloadModule wants.
func luaLoader(modname string, src []byte) lua.LGFunction {
	return func(L *lua.LState) int {
		fn, err := L.Load(bytes.NewReader(src), "@"+modname+".lua")
		if err != nil {
			L.RaiseError("loading %s: %v", modname, err)
			return 0
		}
		L.Push(fn)
		L.Call(0, 1)
		return 1
	}
}
