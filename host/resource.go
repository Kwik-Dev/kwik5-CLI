package host

import (
	"errors"
	"fmt"
	"io/fs"
	"path"
	"strings"

	lua "github.com/yuin/gopher-lua"
)

// shareRoot is where the bundled resources live inside the embedded FS the
// root package exposes. Resource names are relative to it, so
// kwik.resource.read("create_layered_psd.py") reads "share/create_layered_psd.py".
const shareRoot = "share"

// resourceReadFn implements kwik.resource.read(name) -> content | nil, err.
//
// The CLI bundles non-Lua files (currently share/create_layered_psd.py) inside
// the binary; this reads one back out. `kwik psd new` uses it to extract the
// bundled PSD tool to a temporary file before running it (SPEC.md §4.1, §27.4).
// With no resource tree configured it reports a diagnosed miss rather than
// raising, so a caller can fall back.
func resourceReadFn(fsys fs.FS) lua.LGFunction {
	return func(L *lua.LState) int {
		name := L.CheckString(1)
		if fsys == nil {
			return fail(L, "no bundled resources are available")
		}
		full, err := resourcePath(name)
		if err != nil {
			return fail(L, "%v", err)
		}
		data, rerr := fs.ReadFile(fsys, full)
		if rerr != nil {
			return fail(L, "no bundled resource %q", name)
		}
		L.Push(lua.LString(string(data)))
		return 1
	}
}

// resourcePath validates a resource name and maps it into the share/ tree.
// Names are bundle-relative; absolute paths and any ".." are rejected so a name
// can never reach outside share/.
func resourcePath(name string) (string, error) {
	if name == "" {
		return "", errors.New("resource.read needs a name")
	}
	if strings.HasPrefix(name, "/") || path.IsAbs(name) {
		return "", fmt.Errorf("resource name %q must be relative to the bundle", name)
	}
	clean := path.Clean(name)
	if clean == ".." || strings.HasPrefix(clean, "../") {
		return "", fmt.Errorf("resource name %q escapes the bundle", name)
	}
	return path.Join(shareRoot, clean), nil
}
