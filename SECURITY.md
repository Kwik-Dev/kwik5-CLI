# Security

## Reporting a vulnerability

Use GitHub's **Private vulnerability reporting** on this repository (Security → Report a
vulnerability), or email **support@kwiksher.com**. An advisory is preferred: it stays private from
the first message and we can fix, release and disclose in one place.

Please do not open a public issue for a vulnerability. We aim to answer within a week.

## What this repository holds, and what it cannot leak

* **No cloud credentials.** The CLI holds none, and asks for none: cloud commands take the user's own
  API token from their environment.
* **The licence key** is stored HMAC-wrapped and bound to `system.getInfo("deviceID")`; copying the
  file to another machine fails closed. A leaked key is revoked in the Polar dashboard — it is not a
  patch, so report it to **support@kwiksher.com** rather than opening an issue with the key in it.
* **Shelling out** to Solar2D, `ffmpeg` and `python3` is by design (`kwik run`, `kwik record`,
  `kwik psd`); arguments are quoted, and the archive extractor rejects path escapes.

## Supported versions

The latest release of each channel is supported. Kwik is pre-1.0 where it is pre-1.0 — the
`version.txt` a release stamps and `kwik version` are the truth; older tags are not patched.

## Not a security boundary

Kwik's paid product is **Kwik Cloud** (GPU time and the credit ledger). Everything in this
repository runs on the user's machine and talks to no server of ours except where the user configures
one — so a bug here is a local bug, not a leak of someone else's data.
