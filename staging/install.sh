#!/bin/sh
# Installs the Yocrow Companion (staging) on macOS or Linux.
#   curl -fsSL https://get.yocrow.dev/staging/install.sh | sh
set -eu

CHANNEL_URL="https://get.yocrow.dev/staging"
DOWNLOAD_URL="https://github.com/Yocrow-dev/yocrow-companion-releases/releases/download"
ARCHIVE_PREFIX="yocrow-staging"
MINIMUM_VERSION="1.1.0-staging.8"
INSTALL_DIR="${YOCROW_INSTALL_DIR:-$HOME/.local/bin}"
# Base64 SubjectPublicKeyInfo DER of the ECDSA P-256 key that signs checksums.txt.
CHECKSUMS_PUBLIC_KEY="MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEyD+nFkAMtSQJq6seRrWT/QBEnOYel27utmnqS5g7fHvm+xy7QgfTlRlBrCVcohbLux+w0CCApSkumHE430UQlw=="
# URL and key overrides are for local testing only.
if [ "${YOCROW_INSTALL_DEV:-}" = 1 ]; then
  CHANNEL_URL="${YOCROW_CHANNEL_URL:-$CHANNEL_URL}"
  DOWNLOAD_URL="${YOCROW_DOWNLOAD_URL:-$DOWNLOAD_URL}"
  CHECKSUMS_PUBLIC_KEY="${YOCROW_CHECKSUMS_PUBLIC_KEY:-$CHECKSUMS_PUBLIC_KEY}"
fi

fail() { echo "yocrow install: $*" >&2; exit 1; }

case "$(uname -s)" in
  Darwin) os=darwin ;;
  Linux) os=linux ;;
  *) fail "unsupported OS $(uname -s). Use install.ps1 on Windows." ;;
esac
case "$(uname -m)" in
  x86_64 | amd64) arch=amd64 ;;
  arm64 | aarch64) arch=arm64 ;;
  *) fail "unsupported architecture $(uname -m)" ;;
esac

command -v curl >/dev/null 2>&1 || fail "curl is required"
command -v openssl >/dev/null 2>&1 || fail "openssl is required"
[ -n "$CHECKSUMS_PUBLIC_KEY" ] || fail "this installer has no checksums signing key"
if command -v sha256sum >/dev/null 2>&1; then sha="sha256sum"
elif command -v shasum >/dev/null 2>&1; then sha="shasum -a 256"
else fail "sha256sum or shasum is required"; fi

tag="${YOCROW_VERSION:-$(curl -fsSL "$CHANNEL_URL/latest.txt")}" || fail "could not resolve the latest version"
tag="v${tag#v}"
VERSION_PATTERN='[0-9]+\.[0-9]+\.[0-9]+(-staging\.[0-9]+)?'
valid_version() { [ "$(printf '%s\n' "$1" | wc -l)" -eq 1 ] && printf '%s' "$1" | grep -Eq "^${VERSION_PATTERN}\$"; }
valid_version "${tag#v}" || fail "invalid version tag from the release channel"
# Prints "major minor patch release staging" so a final release ranks above its staging builds.
version_key() {
  printf '%s' "$1" | sed -E 's/^([0-9]+)\.([0-9]+)\.([0-9]+)(-staging\.([0-9]+))?$/\1 \2 \3 \5/' |
    awk '{ if ($4 == "") print $1, $2, $3, 1, 0; else print $1, $2, $3, 0, $4 }'
}
# older A B prints 1 when A ranks below B.
older() { { version_key "$1"; version_key "$2"; } | awk 'NR == 1 { for (i = 1; i <= 5; i++) a[i] = $i + 0; next }
  { for (i = 1; i <= 5; i++) { b = $i + 0; if (a[i] < b) { print 1; exit } if (a[i] > b) { print 0; exit } } print 0 }'; }
[ "$(older "${tag#v}" "$MINIMUM_VERSION")" = 0 ] || fail "${tag#v} is no longer available. The oldest supported version is $MINIMUM_VERSION"
if [ -z "${YOCROW_VERSION:-}" ] && [ -x "$INSTALL_DIR/yocrow" ]; then
  installed="$("$INSTALL_DIR/yocrow" version 2>/dev/null | head -n 1 | tr -d '\r' || true)"
  installed="${installed#v}"
  if valid_version "$installed"; then
    older="$( { version_key "$installed"; version_key "${tag#v}"; } | awk '
      NR == 1 { for (i = 1; i <= 5; i++) a[i] = $i + 0; next }
      { for (i = 1; i <= 5; i++) { b = $i + 0; if (b < a[i]) { print 1; exit } if (b > a[i]) { print 0; exit } } print 0 }')"
    [ "$older" = 0 ] || fail "refusing to downgrade from $installed to ${tag#v}. Set YOCROW_VERSION to install an older version"
  fi
fi
archive="${ARCHIVE_PREFIX}_${tag#v}_${os}_${arch}.tar.gz"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

echo "Downloading Yocrow Companion $tag for $os/$arch"
curl -fsSL -o "$tmp/$archive" "$DOWNLOAD_URL/$tag/$archive" || fail "download failed for $archive"
curl -fsSL -o "$tmp/checksums.txt" "$DOWNLOAD_URL/$tag/checksums.txt" || fail "checksum download failed"
curl -fsSL -o "$tmp/checksums.txt.sig" "$DOWNLOAD_URL/$tag/checksums.txt.sig" || fail "checksum signature download failed"
{ printf '%s\n' '-----BEGIN PUBLIC KEY-----'; printf '%s' "$CHECKSUMS_PUBLIC_KEY" | fold -w 64; printf '\n%s\n' '-----END PUBLIC KEY-----'; } >"$tmp/checksums-key.pem"
openssl dgst -sha256 -verify "$tmp/checksums-key.pem" -signature "$tmp/checksums.txt.sig" "$tmp/checksums.txt" >/dev/null 2>&1 || fail "checksums signature is invalid"

expected="$(awk -v f="$archive" '$2 == f { print $1 }' "$tmp/checksums.txt")"
[ -n "$expected" ] || fail "no checksum listed for $archive"
actual="$(cd "$tmp" && $sha "$archive" | awk '{ print $1 }')"
[ "$expected" = "$actual" ] || fail "checksum mismatch for $archive"

tar -xzf "$tmp/$archive" -C "$tmp" yocrow || fail "archive does not contain yocrow"
mkdir -p "$INSTALL_DIR"
install -m 0755 "$tmp/yocrow" "$INSTALL_DIR/yocrow"

echo "Installed $("$INSTALL_DIR/yocrow" --version 2>/dev/null || echo yocrow) to $INSTALL_DIR/yocrow"

# Persist INSTALL_DIR on PATH in the user's shell profile, idempotently.
add_to_path() {
  case ":$PATH:" in *":$INSTALL_DIR:"*) return 0 ;; esac
  line="export PATH=\"$INSTALL_DIR:\$PATH\""
  if [ "${YOCROW_NO_MODIFY_PATH:-}" = 1 ]; then
    echo "Skipped PATH setup. Add this to your shell profile: $line"
    return 0
  fi
  case "${SHELL##*/}" in
    zsh) files="$HOME/.zshrc" ;;
    bash)
      files=""
      for f in "$HOME/.bashrc" "$HOME/.bash_profile"; do
        if [ -f "$f" ]; then files="$files $f"; fi
      done
      files="${files:-$HOME/.profile}"
      ;;
    fish)
      files="${XDG_CONFIG_HOME:-$HOME/.config}/fish/config.fish"
      line="fish_add_path \"$INSTALL_DIR\""
      mkdir -p "${files%/*}"
      ;;
    *) files="$HOME/.profile" ;;
  esac
  # ponytail: unquoted split, so profile paths with spaces are not supported.
  for f in $files; do
    if grep -qsF "$line" "$f"; then
      echo "PATH already set in $f"
    else
      printf '\n# Added by the Yocrow installer\n%s\n' "$line" >>"$f"
      echo "Added $INSTALL_DIR to PATH in $f"
    fi
  done
  echo "Open a new terminal to use yocrow, or source $f"
}
add_to_path
echo "Next, run: yocrow login"
