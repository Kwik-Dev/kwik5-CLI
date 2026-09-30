package host

import (
	"io"
	"net/http"
	"net/http/httptest"
	"testing"

	lua "github.com/yuin/gopher-lua"
)

// TestHTTPRequestPostsJSON covers the binding the interaction endpoint is
// driven with: a table body becomes JSON, headers are sent, and the response is
// returned (rather than written to a file, as download does).
func TestHTTPRequestPostsJSON(t *testing.T) {
	var gotBody string
	var gotHeader, gotContentType string

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		gotBody = string(body)
		gotHeader = r.Header.Get("X-Test")
		gotContentType = r.Header.Get("Content-Type")
		w.Header().Set("X-Reply", "yes")
		_, _ = w.Write([]byte(`{"success":true}`))
	}))
	defer srv.Close()

	L := newTestState(t)
	err := L.DoString(`
		local r, err = kwik.http.request("POST", ` + luaQuote(srv.URL) + `, {
			body = { layer = "kwkwitch", channel = "tap" },
			headers = { ["X-Test"] = "yes" },
		})
		if not r then error(err) end
		return table.concat({
			tostring(r.status),
			tostring(r.ok),
			r.body,
			r.headers["X-Reply"],
		}, "|")
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}

	want := `200|true|{"success":true}|yes`
	if got := lua.LVAsString(L.Get(-1)); got != want {
		t.Errorf("response = %q, want %q", got, want)
	}
	if gotContentType != "application/json" {
		t.Errorf("Content-Type = %q, want application/json", gotContentType)
	}
	if gotHeader != "yes" {
		t.Errorf("X-Test = %q, want yes", gotHeader)
	}
	if gotBody != `{"channel":"tap","layer":"kwkwitch"}` {
		t.Errorf("body = %s", gotBody)
	}
}

// TestHTTPRequestKeepsAStringBodyVerbatim: a caller that already has the wire
// form must not get it re-encoded.
func TestHTTPRequestKeepsAStringBodyVerbatim(t *testing.T) {
	var gotBody, gotContentType string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		gotBody = string(body)
		gotContentType = r.Header.Get("Content-Type")
		_, _ = w.Write([]byte("ok"))
	}))
	defer srv.Close()

	L := newTestState(t)
	err := L.DoString(`
		local r, err = kwik.http.request("POST", ` + luaQuote(srv.URL) + `, { body = "raw text" })
		if not r then error(err) end
		return tostring(r.status) .. "|" .. r.body
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got != "200|ok" {
		t.Errorf("response = %q, want %q", got, "200|ok")
	}
	if gotBody != "raw text" {
		t.Errorf("body = %q, want %q", gotBody, "raw text")
	}
	if gotContentType != "" {
		t.Errorf("Content-Type = %q, want empty for a verbatim body", gotContentType)
	}
}

// TestHTTPRequestNon2xxIsAResult: the endpoint carries errors in the body, and a
// caller may want to read an error response, so a non-2xx status is returned
// with ok=false rather than raised.
func TestHTTPRequestNon2xxIsAResult(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusBadGateway)
		_, _ = w.Write([]byte("upstream down"))
	}))
	defer srv.Close()

	L := newTestState(t)
	err := L.DoString(`
		local r, err = kwik.http.request("GET", ` + luaQuote(srv.URL) + `)
		if not r then error(err) end
		return tostring(r.status) .. "|" .. tostring(r.ok) .. "|" .. r.body
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got != "502|false|upstream down" {
		t.Errorf("response = %q, want %q", got, "502|false|upstream down")
	}
}

// TestHTTPRequestUnreachableIsAnError: a connection failure follows kwik's
// (nil, message) convention.
func TestHTTPRequestUnreachableIsAnError(t *testing.T) {
	L := newTestState(t)
	err := L.DoString(`
		local r, err = kwik.http.request("GET", "http://127.0.0.1:1")
		return tostring(r == nil) .. "|" .. tostring(err ~= nil)
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got != "true|true" {
		t.Errorf("(r==nil,err~=nil) = %q, want true|true", got)
	}
}
