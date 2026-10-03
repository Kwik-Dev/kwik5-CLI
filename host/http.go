package host

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"

	lua "github.com/yuin/gopher-lua"
)

const downloadTimeout = 10 * time.Minute

// requestTimeout is the default timeout for kwik.http.request. It is much
// shorter than downloadTimeout because a request is an interactive round trip,
// not a large file transfer.
const requestTimeout = 30 * time.Second

// maxResponseBytes caps how much of a response body is read into memory, so a
// runaway server cannot exhaust the CLI's memory.
const maxResponseBytes = 8 << 20

// httpRequestFn implements
// kwik.http.request(method, url, opts) -> {status, ok, headers, body} | nil, err.
//
// opts.body    — request body. A string is sent as-is; a table is JSON-encoded
//
//	and the Content-Type defaults to application/json.
//
// opts.headers — table of header name -> value.
// opts.timeout — seconds; 0 or absent uses requestTimeout.
//
// Unlike kwik.http.download this returns the response instead of writing it to
// a file, and a non-2xx status is a *result* (returned with ok=false) rather
// than an error: the interaction endpoint carries failures in a 200 body, and
// callers often want to inspect an error response.
func httpRequestFn(L *lua.LState) int {
	method := strings.ToUpper(strings.TrimSpace(L.CheckString(1)))
	url := L.CheckString(2)
	opts := optionalTable(L, 3)

	if method == "" {
		method = http.MethodGet
	}

	timeout := requestTimeout
	var rawBody string
	hasBody := false
	jsonBody := false
	headers := map[string]string{}

	if opts != nil {
		if v := opts.RawGetString("headers"); v != lua.LNil {
			if tbl, isTable := v.(*lua.LTable); isTable {
				tbl.ForEach(func(k, val lua.LValue) {
					headers[lua.LVAsString(k)] = lua.LVAsString(val)
				})
			}
		}
		if v := opts.RawGetString("body"); v != lua.LNil {
			hasBody = true
			switch t := v.(type) {
			case *lua.LTable:
				encoded, err := marshalLua(t)
				if err != nil {
					return fail(L, "request body: %v", err)
				}
				rawBody, jsonBody = encoded, true
			default:
				rawBody = lua.LVAsString(v)
			}
		}
		if v := opts.RawGetString("timeout"); v != lua.LNil {
			if secs := float64(lua.LVAsNumber(v)); secs > 0 {
				timeout = time.Duration(secs * float64(time.Second))
			}
		}
	}

	var body io.Reader
	if hasBody {
		body = strings.NewReader(rawBody)
	}

	req, err := http.NewRequest(method, url, body)
	if err != nil {
		return fail(L, "request failed: %v", err)
	}
	for name, value := range headers {
		req.Header.Set(name, value)
	}
	// A table body is JSON, so default the content type unless the caller named
	// one. Header.Set canonicalises the name, so this sees any case.
	if hasBody && jsonBody && req.Header.Get("Content-Type") == "" {
		req.Header.Set("Content-Type", "application/json")
	}

	client := &http.Client{Timeout: timeout}
	resp, err := client.Do(req)
	if err != nil {
		return fail(L, "request failed: %v", err)
	}
	defer resp.Body.Close()

	data, err := io.ReadAll(io.LimitReader(resp.Body, maxResponseBytes))
	if err != nil {
		return fail(L, "request failed: reading response: %v", err)
	}

	result := L.NewTable()
	result.RawSetString("status", lua.LNumber(resp.StatusCode))
	result.RawSetString("body", lua.LString(string(data)))
	result.RawSetString("ok", lua.LBool(resp.StatusCode >= 200 && resp.StatusCode < 300))

	hdr := L.NewTable()
	for name, values := range resp.Header {
		hdr.RawSetString(name, lua.LString(strings.Join(values, ", ")))
	}
	result.RawSetString("headers", hdr)
	return ok(L, result)
}

// marshalLua encodes a Lua value with the same table conventions as
// kwik.json_encode, so a request body and the CLI's JSON output agree.
func marshalLua(tbl *lua.LTable) (string, error) {
	data, err := json.Marshal(fromLua(tbl))
	if err != nil {
		return "", err
	}
	return string(data), nil
}

// httpDownloadFn implements
// kwik.http.download(url, dest, opts) -> {sha256, bytes, resumed} | nil, err.
//
// opts.sha256  — expected digest; a mismatch is an error.
// opts.progress — print a progress line to stderr (default true).
// opts.resume   — continue a partial download (default true).
//
// The body is written to `<dest>.partial` and renamed into place only when it is
// complete and (when asked) matches sha256, so a failed download never leaves a
// truncated `dest` behind. A `.partial` left by a previous run is continued with
// an HTTP Range request, so a dropped 25 MiB download does not start over
// (ISSUES #12); a server that ignores the range (answers 200) restarts the file
// rather than appending. `resume = false` always starts from zero.
func httpDownloadFn(L *lua.LState) int {
	url := L.CheckString(1)
	dest := L.CheckString(2)
	opts := optionalTable(L, 3)

	wantSHA := ""
	progress := true
	resume := true
	if opts != nil {
		if v := opts.RawGetString("sha256"); v != lua.LNil {
			wantSHA = lua.LVAsString(v)
		}
		if v := opts.RawGetString("progress"); v != lua.LNil {
			progress = lua.LVAsBool(v)
		}
		if v := opts.RawGetString("resume"); v != lua.LNil {
			resume = lua.LVAsBool(v)
		}
	}

	if err := os.MkdirAll(filepath.Dir(dest), 0o755); err != nil {
		return fail(L, "%v", err)
	}

	partial := dest + ".partial"
	var offset int64
	if resume {
		if info, statErr := os.Stat(partial); statErr == nil && info.Size() > 0 {
			offset = info.Size()
		}
	}

	client := &http.Client{Timeout: downloadTimeout}
	req, err := http.NewRequest(http.MethodGet, url, nil)
	if err != nil {
		return fail(L, "download failed: %v", err)
	}
	if offset > 0 {
		req.Header.Set("Range", fmt.Sprintf("bytes=%d-", offset))
	}
	resp, err := client.Do(req)
	if err != nil {
		return fail(L, "download failed: %v", err)
	}
	defer resp.Body.Close()

	switch {
	case resp.StatusCode == http.StatusOK:
		offset = 0 // full body: the server ignored the range, so start over
	case resp.StatusCode == http.StatusPartialContent:
		// resume from what is already on disk
	case resp.StatusCode == http.StatusRequestedRangeNotSatisfiable && offset > 0:
		// the `.partial` is already the whole file (or longer): verify and install it
		return finishPartial(L, partial, dest, wantSHA, offset)
	default:
		return fail(L, "download failed: HTTP %s for %s", resp.Status, url)
	}

	hasher := sha256.New()
	if offset > 0 {
		existing, openErr := os.Open(partial)
		if openErr != nil {
			return fail(L, "download failed: %v", openErr)
		}
		if _, copyErr := io.Copy(hasher, existing); copyErr != nil {
			existing.Close()
			return fail(L, "download failed: %v", copyErr)
		}
		existing.Close()
	}

	flags := os.O_CREATE | os.O_WRONLY
	if offset > 0 {
		flags |= os.O_APPEND
	} else {
		flags |= os.O_TRUNC
	}
	out, err := os.OpenFile(partial, flags, 0o644)
	if err != nil {
		return fail(L, "download failed: %v", err)
	}

	written, copyErr := copyWithProgress(io.MultiWriter(out, hasher), resp.Body, resp.ContentLength, dest, progress)
	closeErr := out.Close()
	if copyErr != nil {
		return fail(L, "download failed: %v", copyErr)
	}
	if closeErr != nil {
		return fail(L, "download failed: %v", closeErr)
	}

	gotSHA := hex.EncodeToString(hasher.Sum(nil))
	if wantSHA != "" && !equalSHA(wantSHA, gotSHA) {
		os.Remove(partial)
		return fail(L, "checksum mismatch for %s: expected %s, got %s", filepath.Base(dest), wantSHA, gotSHA)
	}

	if err := os.Rename(partial, dest); err != nil {
		return fail(L, "%v", err)
	}

	result := L.NewTable()
	result.RawSetString("sha256", lua.LString(gotSHA))
	result.RawSetString("bytes", lua.LNumber(offset+written))
	result.RawSetString("resumed", lua.LBool(offset > 0))
	return ok(L, result)
}

// finishPartial installs a `.partial` the server says is already complete (it
// answered 416 to our Range request), after verifying its digest. A mismatch
// removes it so the next call starts clean.
func finishPartial(L *lua.LState, partial, dest, wantSHA string, size int64) int {
	file, err := os.Open(partial)
	if err != nil {
		return fail(L, "download failed: %v", err)
	}
	hasher := sha256.New()
	_, copyErr := io.Copy(hasher, file)
	file.Close()
	if copyErr != nil {
		return fail(L, "download failed: %v", copyErr)
	}

	gotSHA := hex.EncodeToString(hasher.Sum(nil))
	if wantSHA != "" && !equalSHA(wantSHA, gotSHA) {
		os.Remove(partial)
		return fail(L, "checksum mismatch for %s: expected %s, got %s", filepath.Base(dest), wantSHA, gotSHA)
	}
	if err := os.Rename(partial, dest); err != nil {
		return fail(L, "%v", err)
	}

	result := L.NewTable()
	result.RawSetString("sha256", lua.LString(gotSHA))
	result.RawSetString("bytes", lua.LNumber(size))
	result.RawSetString("resumed", lua.LBool(true))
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
