package host

// kwik.fs.hash_tree — walk a directory and return {role, sha256, bytes} for every
// file that survives the include/exclude patterns, sorted by role.
//
// Why this is one Go call instead of a Lua walk: the Lua walk called three host
// primitives per file, and at a few thousand files gopher-lua's registry
// overflowed ("registry overflow" at ~2 700 files, measured on a real book
// checkout). Doing the traversal here also makes a seal of a 1 GB book take
// about a second instead of ten.
//
// The *policy* still belongs to Lua: this function is handed the finished
// include/exclude lists (defaults, user flags and the seal's own output file are
// merged in lib/seal.lua) and applies them with the rules documented there.

import (
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"

	lua "github.com/yuin/gopher-lua"
)

// hashTreeOptions is the Lua table decoded into something Go can use.
type hashTreeOptions struct {
	include []*regexp.Regexp
	exclude []*regexp.Regexp
	// excludeExact is the seal's own output path, relative to root: a document
	// must never describe itself, or every rebuild would change the book id.
	excludeExact string
	// source is the scope label the caller puts on every artifact ("assembly").
	source string
}

// fsHashTreeFn implements
// kwik.fs.hash_tree(root, {include = {..}, exclude = {..}, out = "<path>"})
//
//	-> {artifacts = {{role, sha256, bytes}}, skipped = n} | nil, err
func fsHashTreeFn(L *lua.LState) int {
	root := L.CheckString(1)
	opts, err := decodeHashTreeOptions(L, root)
	if err != nil {
		return fail(L, "%v", err)
	}

	info, statErr := os.Stat(root)
	if statErr != nil {
		return fail(L, "%v", statErr)
	}
	if !info.IsDir() {
		return fail(L, "not a directory: %s", root)
	}

	artifacts := make([]hashedFile, 0, 256)
	skipped := 0

	// Explicit stack, not recursion: a deep tree should not depend on the
	// interpreter's call depth.
	type frame struct{ dir, rel string }
	stack := []frame{{dir: root, rel: ""}}

	for len(stack) > 0 {
		current := stack[len(stack)-1]
		stack = stack[:len(stack)-1]

		entries, readErr := os.ReadDir(current.dir)
		if readErr != nil {
			return fail(L, "%v", readErr)
		}
		for _, entry := range entries {
			rel := entry.Name()
			if current.rel != "" {
				rel = current.rel + "/" + entry.Name()
			}

			full := filepath.Join(current.dir, entry.Name())

			if entry.IsDir() {
				if opts.matches(opts.exclude, rel+"/") {
					skipped++
					continue
				}
				stack = append(stack, frame{dir: full, rel: rel})
				continue
			}

			// A symlink is followed when it points at a file and skipped when it
			// points at a directory: descending into one invites a cycle, and a
			// `lua_modules/kwiksher -> ../..` link is exactly that shape. Counted
			// as skipped so the seal says it did not look.
			if entry.Type()&os.ModeSymlink != 0 {
				target, linkErr := os.Stat(full)
				if linkErr != nil || target.IsDir() {
					skipped++
					continue
				}
			}

			if rel == opts.excludeExact || opts.matches(opts.exclude, rel) {
				skipped++
				continue
			}
			if opts.include != nil && !opts.matches(opts.include, rel) {
				skipped++
				continue
			}

			digest, size, hashErr := hashFile(full)
			if hashErr != nil {
				return fail(L, "%v", hashErr)
			}
			artifacts = append(artifacts, hashedFile{role: rel, sha256: digest, bytes: size})
		}
	}

	sort.Slice(artifacts, func(i, j int) bool { return artifacts[i].role < artifacts[j].role })

	tbl := L.NewTable()
	list := L.NewTable()
	// The book's identity, from the same rule lib/seal.lua documents:
	// sha256 of "role:sha256" lines, in role order. Computed here because a Lua
	// loop over a few thousand artifacts is what overflowed gopher-lua's registry;
	// doing it in the same pass costs nothing.
	key := sha256.New()
	for i, a := range artifacts {
		if i > 0 {
			key.Write([]byte("\n"))
		}
		key.Write([]byte(a.role + ":" + a.sha256))

		entry := L.NewTable()
		entry.RawSetString("role", lua.LString(a.role))
		entry.RawSetString("sha256", lua.LString(a.sha256))
		entry.RawSetString("bytes", lua.LNumber(a.bytes))
		entry.RawSetString("source", lua.LString(opts.source))
		list.RawSetInt(i+1, entry)
	}
	tbl.RawSetString("artifacts", list)
	tbl.RawSetString("skipped", lua.LNumber(skipped))
	tbl.RawSetString("key", lua.LString(hex.EncodeToString(key.Sum(nil))))
	return ok(L, tbl)
}

type hashedFile struct {
	role   string
	sha256 string
	bytes  int64
}

func hashFile(path string) (string, int64, error) {
	f, err := os.Open(path)
	if err != nil {
		return "", 0, err
	}
	defer f.Close()

	h := sha256.New()
	n, err := io.Copy(h, f)
	if err != nil {
		return "", 0, err
	}
	return hex.EncodeToString(h.Sum(nil)), n, nil
}

func (o hashTreeOptions) matches(patterns []*regexp.Regexp, rel string) bool {
	for _, re := range patterns {
		if re.MatchString(rel) {
			return true
		}
	}
	return false
}

func decodeHashTreeOptions(L *lua.LState, root string) (hashTreeOptions, error) {
	opts := hashTreeOptions{}
	if L.Get(2) == lua.LNil {
		return opts, nil
	}
	tbl := L.CheckTable(2)

	compile := func(field string) ([]*regexp.Regexp, error) {
		v := tbl.RawGetString(field)
		if v == lua.LNil {
			return nil, nil
		}
		list, isTable := v.(*lua.LTable)
		if !isTable {
			return nil, fmt.Errorf("%s must be a list of patterns", field)
		}
		out := make([]*regexp.Regexp, 0, list.Len())
		for i := 1; i <= list.Len(); i++ {
			pattern := lua.LVAsString(list.RawGetInt(i))
			re, err := globToRegexp(pattern)
			if err != nil {
				return nil, err
			}
			out = append(out, re)
		}
		return out, nil
	}

	var err error
	if opts.include, err = compile("include"); err != nil {
		return opts, err
	}
	if opts.exclude, err = compile("exclude"); err != nil {
		return opts, err
	}

	if v := tbl.RawGetString("source"); v != lua.LNil {
		opts.source = lua.LVAsString(v)
	}

	if v := tbl.RawGetString("out"); v != lua.LNil {
		path := lua.LVAsString(v)
		r := strings.TrimRight(root, "/")
		if r == "." || r == "" {
			opts.excludeExact = strings.TrimPrefix(path, "./")
		} else if strings.HasPrefix(path, r+"/") {
			opts.excludeExact = strings.TrimPrefix(path, r+"/")
		}
	}
	return opts, nil
}

// globToRegexp translates the three forms lib/seal.lua documents:
//
//	dir/**      the directory itself and everything under it, at any depth
//	name        no `/` in the pattern → matched against the basename
//	other       `*` and `?` never cross a `/`
func globToRegexp(pattern string) (*regexp.Regexp, error) {
	if prefix := strings.TrimSuffix(pattern, "/**"); prefix != pattern {
		return regexp.Compile("^" + regexp.QuoteMeta(prefix) + "(/.*)?$")
	}

	target := "^"
	if !strings.Contains(pattern, "/") {
		target += "(?:.*/)?"
	}

	var b strings.Builder
	b.WriteString(target)
	for i := 0; i < len(pattern); i++ {
		switch c := pattern[i]; c {
		case '*':
			b.WriteString("[^/]*")
		case '?':
			b.WriteString("[^/]")
		default:
			b.WriteString(regexp.QuoteMeta(string(c)))
		}
	}
	b.WriteString("$")
	return regexp.Compile(b.String())
}
