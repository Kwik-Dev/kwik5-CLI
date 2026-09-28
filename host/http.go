package host

import (
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"time"

	lua "github.com/yuin/gopher-lua"
)

const downloadTimeout = 10 * time.Minute

// httpDownloadFn implements
// kwik.http.download(url, dest, opts) -> {sha256, bytes} | nil, err.
//
// opts.sha256  — expected digest; a mismatch is an error.
// opts.progress — print a progress line to stderr (default true).
//
// The body is written to dest via a temporary file in the same directory, so a
// failed download never leaves a truncated file behind.
func httpDownloadFn(L *lua.LState) int {
	url := L.CheckString(1)
	dest := L.CheckString(2)
	opts := optionalTable(L, 3)

	wantSHA := ""
	progress := true
	if opts != nil {
		if v := opts.RawGetString("sha256"); v != lua.LNil {
			wantSHA = lua.LVAsString(v)
		}
		if v := opts.RawGetString("progress"); v != lua.LNil {
			progress = lua.LVAsBool(v)
		}
	}

	client := &http.Client{Timeout: downloadTimeout}
	resp, err := client.Get(url)
	if err != nil {
		return fail(L, "download failed: %v", err)
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		return fail(L, "download failed: HTTP %s for %s", resp.Status, url)
	}

	if err := os.MkdirAll(filepath.Dir(dest), 0o755); err != nil {
		return fail(L, "%v", err)
	}
	tmp, err := os.CreateTemp(filepath.Dir(dest), ".kwik-download-*")
	if err != nil {
		return fail(L, "%v", err)
	}
	tmpName := tmp.Name()
	defer os.Remove(tmpName) // no-op once renamed

	hasher := sha256.New()
	written, err := copyWithProgress(io.MultiWriter(tmp, hasher), resp.Body, resp.ContentLength, dest, progress)
	closeErr := tmp.Close()
	if err != nil {
		return fail(L, "download failed: %v", err)
	}
	if closeErr != nil {
		return fail(L, "%v", closeErr)
	}

	gotSHA := hex.EncodeToString(hasher.Sum(nil))
	if wantSHA != "" && !equalSHA(wantSHA, gotSHA) {
		return fail(L, "checksum mismatch for %s: expected %s, got %s", filepath.Base(dest), wantSHA, gotSHA)
	}

	if err := os.Rename(tmpName, dest); err != nil {
		return fail(L, "%v", err)
	}

	result := L.NewTable()
	result.RawSetString("sha256", lua.LString(gotSHA))
	result.RawSetString("bytes", lua.LNumber(written))
	return ok(L, result)
}

func copyWithProgress(dst io.Writer, src io.Reader, total int64, dest string, progress bool) (int64, error) {
	if !progress {
		return io.Copy(dst, src)
	}

	buf := make([]byte, 64*1024)
	var written int64
	lastReport := time.Now()
	for {
		n, readErr := src.Read(buf)
		if n > 0 {
			if _, err := dst.Write(buf[:n]); err != nil {
				return written, err
			}
			written += int64(n)
			if time.Since(lastReport) > 500*time.Millisecond {
				lastReport = time.Now()
				fmt.Fprintf(os.Stderr, "\r  %s  %s", filepath.Base(dest), humanBytes(written, total))
			}
		}
		if readErr == io.EOF {
			break
		}
		if readErr != nil {
			return written, readErr
		}
	}
	fmt.Fprintf(os.Stderr, "\r  %s  %s\n", filepath.Base(dest), humanBytes(written, total))
	return written, nil
}

func humanBytes(done, total int64) string {
	const mib = 1024 * 1024
	if total > 0 {
		return fmt.Sprintf("%.1f/%.1f MiB (%d%%)", float64(done)/mib, float64(total)/mib, done*100/total)
	}
	return fmt.Sprintf("%.1f MiB", float64(done)/mib)
}

func equalSHA(a, b string) bool {
	return len(a) == len(b) && a == b
}
