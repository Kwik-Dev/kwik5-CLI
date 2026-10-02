package host

import (
	"archive/tar"
	"compress/gzip"
	"fmt"
	"io"
	"os"
	"path"
	"path/filepath"
	"strings"

	lua "github.com/yuin/gopher-lua"
)

// archiveExtractFn implements
// kwik.archive.extract(tgz, dest, opts) -> {files, bytes, skipped} | nil, err.
//
// opts.strip drops the leading N path components of every entry (default 0);
// an entry with N or fewer components is skipped. `files` counts the regular
// files written, `bytes` their total size, `skipped` the entries left out (a
// stripped name, a symlink that leaves dest, a hard link, a device).
//
// The archive is a downloaded tarball, so nothing is trusted: an entry whose
// name is absolute, leaves dest, or writes through a symlink is an error rather
// than a silently skipped file (SPEC.md §27.2). A directory is 0755 and a file
// 0644, so an archive cannot drop an executable into the project.
func archiveExtractFn(L *lua.LState) int {
	tgz := L.CheckString(1)
	dest := filepath.Clean(L.CheckString(2))
	opts := optionalTable(L, 3)

	strip := 0
	if opts != nil {
		if n, has := tableInt(opts, "strip"); has {
			if n < 0 {
				return fail(L, "archive.extract strip must be >= 0 (got %d)", n)
			}
			strip = n
		}
	}

	f, err := os.Open(tgz)
	if err != nil {
		return fail(L, "archive.extract: %v", err)
	}
	defer f.Close()

	gz, err := gzip.NewReader(f)
	if err != nil {
		return fail(L, "archive.extract: %s is not a gzip archive: %v", tgz, err)
	}
	defer gz.Close()

	if err := os.MkdirAll(dest, 0o755); err != nil {
		return fail(L, "archive.extract: %v", err)
	}

	res, err := extractTar(tar.NewReader(gz), dest, strip)
	if err != nil {
		return fail(L, "archive.extract: %s: %v", tgz, err)
	}

	tbl := L.NewTable()
	tbl.RawSetString("files", lua.LNumber(res.files))
	tbl.RawSetString("bytes", lua.LNumber(res.bytes))
	tbl.RawSetString("skipped", lua.LNumber(res.skipped))
	return ok(L, tbl)
}

// extractResult is what a successful extraction reports back to Lua.
type extractResult struct {
	files   int
	bytes   int64
	skipped int
}

// extractTar walks the archive and writes each entry under dest.
func extractTar(tr *tar.Reader, dest string, strip int) (extractResult, error) {
	var res extractResult

	for {
		hdr, err := tr.Next()
		if err == io.EOF {
			return res, nil
		}
		if err != nil {
			return res, err
		}

		rel, err := archiveRelPath(hdr.Name, strip)
		if err != nil {
			return res, err
		}
		if rel == "" {
			res.skipped++
			continue
		}

		target, err := archiveTarget(dest, rel)
		if err != nil {
			return res, err
		}
		if err := rejectSymlinkParents(dest, rel); err != nil {
			return res, err
		}

		switch hdr.Typeflag {
		case tar.TypeDir:
			if err := os.MkdirAll(target, 0o755); err != nil {
				return res, err
			}
		case tar.TypeReg:
			n, err := writeArchiveFile(tr, target)
			if err != nil {
				return res, err
			}
			res.files++
			res.bytes += n
		case tar.TypeSymlink:
			if !symlinkStaysInside(dest, rel, hdr.Linkname) {
				res.skipped++
				continue
			}
			if err := writeArchiveSymlink(target, hdr.Linkname); err != nil {
				return res, err
			}
		default:
			// A hard link, a device, a fifo: nothing we recreate safely.
			res.skipped++
		}
	}
}

// archiveRelPath validates a tar entry name and applies strip. It returns ""
// (and no error) when strip removes the whole name, which skips the entry.
func archiveRelPath(name string, strip int) (string, error) {
	if strings.TrimSpace(name) == "" {
		return "", fmt.Errorf("empty entry name")
	}
	clean := path.Clean(name)
	if path.IsAbs(clean) {
		return "", fmt.Errorf("entry %q is an absolute path", name)
	}
	if clean == ".." || strings.HasPrefix(clean, "../") {
		return "", fmt.Errorf("entry %q escapes the destination", name)
	}
	// A Windows drive/UNC name survives path.Clean, so check it here rather
	// than on the joined path.
	if filepath.VolumeName(filepath.FromSlash(clean)) != "" {
		return "", fmt.Errorf("entry %q is not a relative path", name)
	}

	parts := strings.Split(clean, "/")
	if len(parts) <= strip {
		return "", nil
	}
	rel := path.Join(parts[strip:]...)
	if rel == "." {
		return "", nil
	}
	return rel, nil
}

// archiveTarget joins a validated entry name onto dest and re-checks the
// result, so no name can land outside dest however it is spelled.
func archiveTarget(dest, rel string) (string, error) {
	target := filepath.Join(dest, filepath.FromSlash(rel))
	r, err := filepath.Rel(dest, target)
	if err != nil || r == ".." || filepath.IsAbs(r) ||
		strings.HasPrefix(r, ".."+string(os.PathSeparator)) {
		return "", fmt.Errorf("entry %q escapes the destination", rel)
	}
	return target, nil
}

// rejectSymlinkParents refuses an entry that would be written through a
// symlink. A tarball can create one, and dest may already carry a stale one;
// either way the symlink is never followed while extracting.
func rejectSymlinkParents(dest, rel string) error {
	dir := path.Dir(rel)
	if dir == "." {
		return nil
	}
	cur := dest
	for _, part := range strings.Split(dir, "/") {
		cur = filepath.Join(cur, part)
		st, err := os.Lstat(cur)
		if err != nil {
			if os.IsNotExist(err) {
				return nil
			}
			return err
		}
		if st.Mode()&os.ModeSymlink != 0 {
			return fmt.Errorf("entry %q writes through the symlink %q", rel, cur)
		}
	}
	return nil
}

// symlinkStaysInside reports whether a symlink entry may be recreated: its
// target must resolve to a path inside dest. An absolute or empty target, or
// one that climbs out with "..", is skipped by the caller.
func symlinkStaysInside(dest, rel, linkname string) bool {
	if linkname == "" || path.IsAbs(linkname) {
		return false
	}
	resolved := path.Clean(path.Join(path.Dir(rel), linkname))
	if resolved == "." || resolved == ".." || strings.HasPrefix(resolved, "../") {
		return false
	}
	_, err := archiveTarget(dest, resolved)
	return err == nil
}

// writeArchiveFile copies one regular file to target at mode 0644, replacing a
// stale symlink rather than writing through it.
func writeArchiveFile(tr *tar.Reader, target string) (int64, error) {
	if err := os.MkdirAll(filepath.Dir(target), 0o755); err != nil {
		return 0, err
	}
	if err := removeStaleSymlink(target); err != nil {
		return 0, err
	}
	out, err := os.OpenFile(target, os.O_WRONLY|os.O_CREATE|os.O_TRUNC, 0o644)
	if err != nil {
		return 0, err
	}
	n, copyErr := io.Copy(out, tr)
	if closeErr := out.Close(); copyErr == nil {
		copyErr = closeErr
	}
	return n, copyErr
}

// writeArchiveSymlink recreates an in-dest symlink entry.
func writeArchiveSymlink(target, linkname string) error {
	if err := os.MkdirAll(filepath.Dir(target), 0o755); err != nil {
		return err
	}
	if err := removeStaleSymlink(target); err != nil {
		return err
	}
	return os.Symlink(filepath.FromSlash(linkname), target)
}

// removeStaleSymlink unlinks target when it already is a symlink, so both a
// repeated extraction and a hostile dest cannot redirect a write.
func removeStaleSymlink(target string) error {
	st, err := os.Lstat(target)
	if err != nil || st.Mode()&os.ModeSymlink == 0 {
		return nil
	}
	return os.Remove(target)
}
