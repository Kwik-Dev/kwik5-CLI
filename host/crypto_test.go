package host

import (
	"crypto/ed25519"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"testing"

	lua "github.com/yuin/gopher-lua"
)

// RFC 8032 §7.1, TEST 1 — the empty message. A published vector beats anything
// this repo could generate, because it pins the *encoding* too: a signature that
// only verifies against itself would still pass a round-trip test.
const (
	rfc8032Seed = "9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60"
	rfc8032Pub  = "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a"
	rfc8032Sig  = "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b"
)

func b64OfHex(t *testing.T, h string) string {
	t.Helper()
	raw, err := hex.DecodeString(h)
	if err != nil {
		t.Fatalf("bad hex constant %q: %v", h, err)
	}
	return base64.StdEncoding.EncodeToString(raw)
}

func sha256Hex(s string) string {
	sum := sha256.Sum256([]byte(s))
	return hex.EncodeToString(sum[:])
}

// TestCryptoSHA256HashesBytes pins that the primitive hashes a Lua string as
// bytes, not as text: a Merkle node starts with a NUL, and a digest that dropped
// it would make two different trees collide.
func TestCryptoSHA256HashesBytes(t *testing.T) {
	L := newTestState(t)
	err := L.DoString(`
		return kwik.crypto.sha256("abc") .. "|" .. kwik.crypto.sha256("\0abc")
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	want := sha256Hex("abc") + "|" + sha256Hex("\x00abc")
	if got := lua.LVAsString(L.Get(-1)); got != want {
		t.Errorf("kwik.crypto.sha256 = %q, want %q", got, want)
	}
}

// TestCryptoEd25519RFC8032Vector proves the whole path — key derivation, signing
// and verification — against a published vector, so wrong padding or a wrong
// private-key layout cannot pass by agreeing with itself.
func TestCryptoEd25519RFC8032Vector(t *testing.T) {
	seed, err := hex.DecodeString(rfc8032Seed)
	if err != nil {
		t.Fatalf("bad seed: %v", err)
	}
	priv := base64.StdEncoding.EncodeToString(ed25519.NewKeyFromSeed(seed))

	L := newTestState(t)
	if err := L.DoString(`
		local priv = ` + luaQuote(priv) + `
		local pub = kwik.crypto.ed25519_public(priv)
		local sig = kwik.crypto.ed25519_sign(priv, "")
		local good = kwik.crypto.ed25519_verify(pub, "", sig)
		local bad = kwik.crypto.ed25519_verify(pub, "x", sig)
		return pub .. "|" .. sig .. "|" .. tostring(good) .. "|" .. tostring(bad)
	`); err != nil {
		t.Fatalf("lua error: %v", err)
	}

	want := b64OfHex(t, rfc8032Pub) + "|" + b64OfHex(t, rfc8032Sig) + "|true|false"
	if got := lua.LVAsString(L.Get(-1)); got != want {
		t.Errorf("ed25519 = %q\nwant %q", got, want)
	}
}

// TestCryptoEd25519RejectsGarbage pins the two failures a user can actually
// cause by pasting: not a key, and not a signature. They read differently,
// because "your key is corrupt" and "this document was tampered with" are
// different support conversations.
func TestCryptoEd25519RejectsGarbage(t *testing.T) {
	L := newTestState(t)
	err := L.DoString(`
		local _, e1 = kwik.crypto.ed25519_sign("not-a-key", "m")
		local _, e2 = kwik.crypto.ed25519_verify("not-a-key", "m", "AAAA")
		return tostring(e1 or "") .. "|" .. tostring(e2 or "")
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	want := "not an ed25519 private key|not an ed25519 public key"
	if got := lua.LVAsString(L.Get(-1)); got != want {
		t.Errorf("garbage handling = %q, want %q", got, want)
	}
}

// TestCryptoES256VerifiesRawSignature pins the other half of the wire format: the cloud signs
// with WebCrypto, which emits the raw r‖s concatenation (64 bytes), while Go's own verifier wants
// DER. The fixture below came from node's `crypto.subtle.sign`, not from Go, so a wrong split
// cannot pass by agreeing with itself — and the negative cases prove the check is not vacuous.
func TestCryptoES256VerifiesRawSignature(t *testing.T) {
	const (
		spkiB64 = "MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAE2221jmMqeGL+JDVaw8LaqQYb2NxBYFufAQQ+OrAF5KZyUJ4K/8h+QKVvwU+MBdGSKwduDdsCZ19FgANiKR7w7Q=="
		sigB64  = "4N347aIOJRF7bPhEdIWyu81mlVDjHQfl6RQ4RzPQpGcdIXnVemHa4UMXZQJLR62TsmWDNYXQD7QNWFDhin1NKQ=="
	)

	L := newTestState(t)
	if err := L.DoString(`
		local signed = [[{"v":1,"issuer":"kwik cloud"}]]
		local ok = kwik.crypto.es256_verify(` + luaQuote(spkiB64) + `, signed, ` + luaQuote(sigB64) + `)
		local tampered = kwik.crypto.es256_verify(` + luaQuote(spkiB64) + `, [[{"v":2,"issuer":"kwik cloud"}]], ` + luaQuote(sigB64) + `)
		local _, err = kwik.crypto.es256_verify(` + luaQuote(spkiB64) + `, "m", "AAAA")
		return tostring(ok) .. "|" .. tostring(tampered) .. "|" .. tostring(err or "")
	`); err != nil {
		t.Fatalf("lua error: %v", err)
	}
	want := "true|false|not an es256 signature"
	if got := lua.LVAsString(L.Get(-1)); got != want {
		t.Errorf("es256 verify = %q, want %q", got, want)
	}
}

// TestJSONCanonicalSortsAndStrips pins the bytes a signature is computed over:
// sorted keys, no spaces, no HTML escaping, arrays untouched. Pretty-printing
// the document afterwards must not change the canonical form — that is the
// property that lets an editor re-format a seal without breaking it.
func TestJSONCanonicalSortsAndStrips(t *testing.T) {
	L := newTestState(t)
	err := L.DoString(`
		local pretty = [[{
		  "b": 2,
		  "a": { "z": "<tag>", "y": [1, 2] },
		  "c": "1"
		}]]
		return kwik.json_canonical(pretty)
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	want := `{"a":{"y":[1,2],"z":"<tag>"},"b":2,"c":"1"}`
	if got := lua.LVAsString(L.Get(-1)); got != want {
		t.Errorf("kwik.json_canonical = %q, want %q", got, want)
	}
}

// TestJSONCanonicalKeepsNumberText: a number keeps the text it arrived with, so
// a document that said 1 does not become 1.0 on the way through the signer.
func TestJSONCanonicalKeepsNumberText(t *testing.T) {
	L := newTestState(t)
	if err := L.DoString(`return kwik.json_canonical('{"n":1,"l":1.5e3}')`); err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got, want := lua.LVAsString(L.Get(-1)), `{"l":1.5e3,"n":1}`; got != want {
		t.Errorf("kwik.json_canonical = %q, want %q", got, want)
	}
}

// TestJSONCanonicalOmitKeepsEmptyArrays is the regression pin for the defect a real cloud document
// exposed: Lua decodes `[]` and `{}` to the same empty table, so canonicalising through a table turned
// a service-signed `"render":[]` into `"render":{}` and every such document failed verification.
func TestJSONCanonicalOmitKeepsEmptyArrays(t *testing.T) {
	L := newTestState(t)
	if err := L.DoString(`
		local text = '{"document":{"render":[],"unverified":[],"seal":{"sig":"x"},"v":1},"scopes":{}}'
		local whole = kwik.json_canonical_omit(text, {"seal"})
		local inner = kwik.json_canonical_omit(text, {"seal"}, "document")
		local missing, err = kwik.json_canonical_omit(text, {}, "nope")
		return whole .. "|" .. inner .. "|" .. tostring(missing) .. tostring(err)
	`); err != nil {
		t.Fatalf("lua error: %v", err)
	}
	want := `{"document":{"render":[],"seal":{"sig":"x"},"unverified":[],"v":1},"scopes":{}}` +
		`|{"render":[],"unverified":[],"v":1}` + `|nilno object at "nope"`
	if got := lua.LVAsString(L.Get(-1)); got != want {
		t.Errorf("json_canonical_omit = %q\nwant %q", got, want)
	}
}

// TestJSONCanonicalRefusesTrailingData: a signature must not ignore extra bytes.
func TestJSONCanonicalRefusesTrailingData(t *testing.T) {
	L := newTestState(t)
	err := L.DoString(`
		local _, e = kwik.json_canonical('{"a":1} {"b":2}')
		return tostring(e or "")
	`)
	if err != nil {
		t.Fatalf("lua error: %v", err)
	}
	if got := lua.LVAsString(L.Get(-1)); got == "" {
		t.Error("trailing data was accepted; a signature must not ignore extra bytes")
	}
}
