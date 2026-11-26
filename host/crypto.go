package host

// The `crypto` table: the two primitives a provenance seal needs and Lua cannot
// do portably — a real digest of *bytes* (kwik.fs.sha256 only hashes a file) and
// a real signature.
//
// Nothing here is a security boundary of its own. Keys are generated on the
// machine, never leave it, and a signature over a document proves exactly one
// thing: the holder of that key produced it (`docs/provenance-plan.md` §4.3).
// That is why there is no key directory, no keychain access and no passphrase:
// the threat model is "did this book change after it was built", not "who stole
// the laptop".

import (
	"crypto/ecdsa"
	"crypto/ed25519"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"encoding/hex"
	"math/big"

	lua "github.com/yuin/gopher-lua"
)

// cryptoSHA256Fn implements kwik.crypto.sha256(message) -> hex.
// The message is a Lua string, which may hold arbitrary bytes (the Merkle tree
// in the anchor job hashes binary nodes).
func cryptoSHA256Fn(L *lua.LState) int {
	sum := sha256.Sum256([]byte(L.CheckString(1)))
	L.Push(lua.LString(hex.EncodeToString(sum[:])))
	return 1
}

// cryptoEd25519KeygenFn implements
// kwik.crypto.ed25519_keygen() -> {private, public} | nil, err.
// Both halves are base64 (std, padded) of the raw 64- and 32-byte values.
func cryptoEd25519KeygenFn(L *lua.LState) int {
	pub, priv, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		return fail(L, "%v", err)
	}
	tbl := L.NewTable()
	tbl.RawSetString("private", lua.LString(base64.StdEncoding.EncodeToString(priv)))
	tbl.RawSetString("public", lua.LString(base64.StdEncoding.EncodeToString(pub)))
	return ok(L, tbl)
}

// cryptoEd25519SignFn implements
// kwik.crypto.ed25519_sign(private_b64, message) -> signature_b64 | nil, err.
func cryptoEd25519SignFn(L *lua.LState) int {
	priv, err := decodeEd25519Private(L.CheckString(1))
	if err != nil {
		return fail(L, "%v", err)
	}
	sig := ed25519.Sign(priv, []byte(L.CheckString(2)))
	L.Push(lua.LString(base64.StdEncoding.EncodeToString(sig)))
	return 1
}

// cryptoEd25519VerifyFn implements
// kwik.crypto.ed25519_verify(public_b64, message, signature_b64) -> bool | nil, err.
// A bad signature is `false`, not an error: an error means the input was not a
// key or not a signature, and the caller must report those two differently.
func cryptoEd25519VerifyFn(L *lua.LState) int {
	pub, err := decodeEd25519Public(L.CheckString(1))
	if err != nil {
		return fail(L, "%v", err)
	}
	sig, err := base64.StdEncoding.DecodeString(L.CheckString(3))
	if err != nil || len(sig) != ed25519.SignatureSize {
		return fail(L, "not an ed25519 signature")
	}
	L.Push(lua.LBool(ed25519.Verify(pub, []byte(L.CheckString(2)), sig)))
	return 1
}

// cryptoTreeKeyFn implements
// kwik.crypto.tree_key(artifacts) -> hex.
//
// The deterministic identity of an artifact set: sha256 over "role:sha256" lines
// in the order given. It lives here for the same reason fs.hash_tree does — a Lua
// loop over a few thousand artifacts is what overflows gopher-lua's registry, and
// `verify` needs to recompute this key without touching files.
func cryptoTreeKeyFn(L *lua.LState) int {
	tbl := L.CheckTable(1)
	h := sha256.New()
	for i := 1; i <= tbl.Len(); i++ {
		entry, isTable := tbl.RawGetInt(i).(*lua.LTable)
		if !isTable {
			return fail(L, "artifact %d is not a table", i)
		}
		if i > 1 {
			h.Write([]byte("\n"))
		}
		h.Write([]byte(lua.LVAsString(entry.RawGetString("role")) + ":" +
			lua.LVAsString(entry.RawGetString("sha256"))))
	}
	L.Push(lua.LString(hex.EncodeToString(h.Sum(nil))))
	return 1
}

// cryptoEs256VerifyFn implements
// kwik.crypto.es256_verify(public_key_spki_b64, message, signature_b64) -> bool | nil, err.
//
// The cloud issuer signs with ES256 because that is what workerd's WebCrypto guarantees, and it
// hands back the **raw r‖s concatenation** WebCrypto produces (64 bytes), not the ASN.1 DER
// sequence Go's own `ecdsa.VerifyASN1` expects. Splitting the 64 bytes in half is the whole trick,
// and getting it wrong looks like "the signature is invalid" on every valid document.
func cryptoEs256VerifyFn(L *lua.LState) int {
	pubB64 := L.CheckString(1)
	message := []byte(L.CheckString(2))
	sigB64 := L.CheckString(3)

	der, err := base64.StdEncoding.DecodeString(pubB64)
	if err != nil {
		return fail(L, "not an es256 public key")
	}
	parsed, err := x509.ParsePKIXPublicKey(der)
	if err != nil {
		return fail(L, "not an es256 public key")
	}
	pub, ok := parsed.(*ecdsa.PublicKey)
	if !ok || pub.Curve != elliptic.P256() {
		return fail(L, "not an es256 public key")
	}

	raw, err := base64.StdEncoding.DecodeString(sigB64)
	if err != nil || len(raw) != 64 {
		return fail(L, "not an es256 signature")
	}
	r := new(big.Int).SetBytes(raw[:32])
	sv := new(big.Int).SetBytes(raw[32:])

	digest := sha256.Sum256(message)
	L.Push(lua.LBool(ecdsa.Verify(pub, digest[:], r, sv)))
	return 1
}

// cryptoPublicFromPrivateFn implements
// kwik.crypto.ed25519_public(private_b64) -> public_b64 | nil, err.
// A document carries its own public key (`seal.pub`), so verification on another
// machine needs no key store; this is how the signing side derives what to embed.
func cryptoPublicFromPrivateFn(L *lua.LState) int {
	priv, err := decodeEd25519Private(L.CheckString(1))
	if err != nil {
		return fail(L, "%v", err)
	}
	pub, _ := priv.Public().(ed25519.PublicKey)
	L.Push(lua.LString(base64.StdEncoding.EncodeToString(pub)))
	return 1
}

func decodeEd25519Private(s string) (ed25519.PrivateKey, error) {
	raw, err := base64.StdEncoding.DecodeString(s)
	if err != nil {
		return nil, errBase64("private key")
	}
	if len(raw) != ed25519.PrivateKeySize {
		return nil, errBase64("private key")
	}
	return ed25519.PrivateKey(raw), nil
}

func decodeEd25519Public(s string) (ed25519.PublicKey, error) {
	raw, err := base64.StdEncoding.DecodeString(s)
	if err != nil {
		return nil, errBase64("public key")
	}
	if len(raw) != ed25519.PublicKeySize {
		return nil, errBase64("public key")
	}
	return ed25519.PublicKey(raw), nil
}

// errBase64 keeps the two malformed-input messages short and identical in shape,
// because they reach a user who pasted something.
func errBase64(what string) error { return &cryptoErr{what: what} }

type cryptoErr struct{ what string }

func (e *cryptoErr) Error() string { return "not an ed25519 " + e.what }
