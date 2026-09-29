package host

import (
	"io"
	"os"
	"path/filepath"

	lua "github.com/yuin/gopher-lua"
)

// fsExistsFn implements kwik.fs.exists(path) -> bool.
func fsExistsFn(L *lua.LState) int {
	_, err := os.Stat(L.CheckString(1))
	return ok(L, lua.LBool(err == nil))
}

// fsIsFileFn implements kwik.fs.is_file(path) -> bool (regular file only).
func fsIsFileFn(L *lua.LState) int {
	st, err := os.Stat(L.CheckString(1))
	return ok(L, lua.LBool(err == nil && st.Mode().IsRegular()))
}

// fsIsDirFn implements kwik.fs.is_dir(path) -> bool (directory only).
func fsIsDirFn(L *lua.LState) int {
	st, err := os.Stat(L.CheckString(1))
	return ok(L, lua.LBool(err == nil && st.IsDir()))
}

// fsReadFn implements kwik.fs.read(path) -> data | nil, err.
func fsReadFn(L *lua.LState) int {
	data, err := os.ReadFile(L.CheckString(1))
	if err != nil {
		return fail(L, "%v", err)
	}
	return ok(L, lua.LString(string(data)))
}

// fsWriteFn implements kwik.fs.write(path, data) -> true | nil, err.
// Parent directories are created as needed.
func fsWriteFn(L *lua.LState) int {
	path := L.CheckString(1)
	data := L.CheckString(2)

	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return fail(L, "%v", err)
	}
	if err := os.WriteFile(path, []byte(data), 0o644); err != nil {
		return fail(L, "%v", err)
	}
	return ok(L, lua.LTrue)
}

// fsMkdirFn implements kwik.fs.mkdir(path) -> true | nil, err (mkdir -p).
func fsMkdirFn(L *lua.LState) int {
	if err := os.MkdirAll(L.CheckString(1), 0o755); err != nil {
		return fail(L, "%v", err)
	}
	return ok(L, lua.LTrue)
}

// fsRmRFFn implements kwik.fs.rm_rf(path) -> true | nil, err. A missing path is
// not an error, so callers can call it unconditionally.
func fsRmRFFn(L *lua.LState) int {
	if err := os.RemoveAll(L.CheckString(1)); err != nil {
		return fail(L, "%v", err)
	}
	return ok(L, lua.LTrue)
}

// fsListFn implements kwik.fs.list(path) -> {names} | nil, err.
func fsListFn(L *lua.LState) int {
	entries, err := os.ReadDir(L.CheckString(1))
	if err != nil {
		return fail(L, "%v", err)
	}
	tbl := L.NewTable()
	for i, e := range entries {
		tbl.RawSetInt(i+1, lua.LString(e.Name()))
	}
	return ok(L, tbl)
}

// fsCopyTreeFn implements kwik.fs.copy_tree(src, dst) -> true | nil, err.
// It mirrors `cp -R src/. dst/`: dst is created and src's contents are merged
// into it (which is how the installer's lua_modules refresh behaves).
func fsCopyTreeFn(L *lua.LState) int {
	src := L.CheckString(1)
	dst := L.CheckString(2)

	if err := copyTree(src, dst); err != nil {
		return fail(L, "%v", err)
	}
	return ok(L, lua.LTrue)
}

func copyTree(src, dst string) error {
	srcInfo, err := os.Stat(src)
	if err != nil {
		return err
	}
	if !srcInfo.IsDir() {
		return copyFile(src, dst, srcInfo.Mode())
	}
	if err := os.MkdirAll(dst, srcInfo.Mode().Perm()); err != nil {
		return err
	}
	entries, err := os.ReadDir(src)
	if err != nil {
		return err
	}
	for _, e := range entries {
		if err := copyTree(filepath.Join(src, e.Name()), filepath.Join(dst, e.Name())); err != nil {
			return err
		}
	}
	return nil
}

func copyFile(src, dst string, mode os.FileMode) error {
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()

	if err := os.MkdirAll(filepath.Dir(dst), 0o755); err != nil {
		return err
	}
	out, err := os.OpenFile(dst, os.O_WRONLY|os.O_CREATE|os.O_TRUNC, mode.Perm())
	if err != nil {
		return err
	}
	defer out.Close()

	_, err = io.Copy(out, in)
	return err
}
