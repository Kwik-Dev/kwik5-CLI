// Package kwik holds the embedded Lua sources that implement the CLI.
//
// All command logic lives in lua/. The Go side owns only the Lua VM and the
// OS primitives exposed as `kwik.*` (see host/).
package kwik

import "embed"

//go:embed all:lua
var LuaFS embed.FS
