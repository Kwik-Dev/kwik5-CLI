// Package kwik holds the embedded Lua sources that implement the CLI.
//
// All command logic lives in lua/. The Go side owns only the Lua VM and the
// OS primitives exposed as `kwik.*` (see host/).
package kwik

import "embed"

//go:embed all:lua
var LuaFS embed.FS

// ShareFS is the embedded `share/` tree: the non-Lua resources the CLI ships
// inside the binary (currently create_layered_psd.py, which `kwik psd new`
// extracts and runs — SPEC.md §4.1, §27.4). Names passed to kwik.resource.read
// are relative to share/.
//
//go:embed all:share
var ShareFS embed.FS
