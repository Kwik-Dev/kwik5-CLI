#!/bin/sh
# kwik installer (SPEC.md §16).
#
# Downloads the release archive for this machine and installs the `kwik`
# binary. Unlike a GoReleaser Homebrew tap (a separate repository), this works
# with a plain `curl` and no package manager.
#
#   curl -fsSL https://raw.githubusercontent.com/<owner>/kwik5-CLI/main/install.sh | sh
#
# Env:
#   KWIK_VERSION       pin a release (with or without the leading `v`)
#   KWIK_INSTALL_DIR   destination directory (default /usr/local/bin)
#   KWIK_REPO          override the GitHub repository
set -eu

OWNER="${KWIK_OWNER:-Kwik-Dev}"
REPO="${KWIK_REPO:-$OWNER/kwik5-CLI}"
DEST="${KWIK_INSTALL_DIR:-/usr/local/bin}"
VERSION="${KWIK_VERSION:-}"

fail() {
  echo "kwik: $*" >&2
  exit 1
}

# --- platform ---------------------------------------------------------------
case "$(uname -s)" in
  Darwin) os=darwin ;;
  Linux) os=linux ;;
  *) fail "unsupported OS $(uname -s); macOS and Linux only (SPEC.md §12)" ;;
esac

case "$(uname -m)" in
  x86_64 | amd64) arch=amd64 ;;
  arm64 | aarch64) arch=arm64 ;;
  *) fail "unsupported architecture $(uname -m)" ;;
esac

# --- version ----------------------------------------------------------------
if [ -n "$VERSION" ]; then
  tag="v${VERSION#v}"
else
  tag=$(curl -fsSL "https://api.github.com/repos/$REPO/releases/latest" \
    | sed -n 's/.*"tag_name" *: *"\([^"]*\)".*/\1/p' | head -n 1)
  [ -n "$tag" ] || fail "no release found for $REPO; pass KWIK_VERSION to pin one"
fi
version="${tag#v}"

# --- download ---------------------------------------------------------------
asset="kwik_${version}_${os}_${arch}.tar.gz"
url="https://github.com/$REPO/releases/download/$tag/$asset"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

echo "kwik: downloading $tag ($os/$arch)"
curl -fL "$url" -o "$tmp/$asset" || fail "cannot download $url"

tar -xzf "$tmp/$asset" -C "$tmp" || fail "cannot extract $asset"

# --- install ----------------------------------------------------------------
mkdir -p "$DEST" 2>/dev/null || true
if [ ! -w "$DEST" ]; then
  fail "$DEST is not writable; re-run with sudo or set KWIK_INSTALL_DIR"
fi
install -m 0755 "$tmp/kwik" "$DEST/kwik"
echo "kwik: installed $DEST/kwik"
"$DEST/kwik" version
