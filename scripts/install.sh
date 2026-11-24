#!/bin/sh
# Installs the Bismuth toolchain (bic and bils) on Linux or macOS from a
# release on https://git.philab.io/ryan/bismuth/releases:
#
#   curl -fsSL https://git.philab.io/ryan/bismuth/raw/main/scripts/install.sh | sh
#
# It downloads the package for this machine, checks it against the
# release's SHA256SUMS, clears macOS's quarantine and runs `bic install`,
# which puts bic in ~/.local/bin and that on PATH, and the package's Claude
# Code skill for Bismuth in ~/.claude/skills/bismuth so Claude Code knows
# the language. Flags after `sh -s --` go to bic install
# (curl ... | sh -s -- --system).
#
#   BISMUTH_VERSION=0.1.30    install that release instead of the latest
#   BISMUTH_NO_CLAUDE_SKILL=1 leave out the Claude Code skill
#   BISMUTH_RELEASES_API, BISMUTH_DOWNLOAD
#                             a mirror: the releases list (JSON) and the base
#                             of the files, at $BISMUTH_DOWNLOAD/<tag>/<file>;
#                             file:// URLs work
#
# On Windows, use install.ps1.
set -eu

api=${BISMUTH_RELEASES_API:-https://git.philab.io/api/v1/repos/ryan/bismuth/releases}
dl=${BISMUTH_DOWNLOAD:-https://git.philab.io/ryan/bismuth/releases/download}

say() { printf 'bismuth: %s\n' "$*" >&2; }
die() {
  say "error: $*"
  exit 1
}

fetch() {
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL --retry 3 -o "$2" "$1" || die "could not download $1"
  elif command -v wget >/dev/null 2>&1; then
    wget -q -O "$2" "$1" || die "could not download $1"
  else
    die "curl or wget is needed"
  fi
}

sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | cut -d' ' -f1
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | cut -d' ' -f1
  else
    die "sha256sum or shasum is needed to check the download"
  fi
}

case "$(uname -s)" in
  Linux) os=linux ;;
  Darwin) os=macos ;;
  MINGW* | MSYS* | CYGWIN*) die "on Windows, use install.ps1 (or run bic.exe install from the .zip)" ;;
  *) die "no bic release for $(uname -s)" ;;
esac
case "$(uname -m)" in
  x86_64 | amd64) arch=x86_64 ;;
  aarch64 | arm64) arch=arm64 ;;
  *) die "no bic release for $(uname -m)" ;;
esac
# a shell running under Rosetta 2 reports x86_64 on an Apple Silicon Mac
if [ "$os" = macos ] && [ "$arch" = x86_64 ] && [ "$(sysctl -n sysctl.proc_translated 2>/dev/null || echo 0)" = 1 ]; then
  arch=arm64
fi
plat=$os-$arch

tmp=$(mktemp -d 2>/dev/null || mktemp -d -t bismuth)
trap 'rm -rf "$tmp"' EXIT INT TERM

if [ -n "${BISMUTH_VERSION:-}" ]; then
  tag=v${BISMUTH_VERSION#v}
else
  fetch "$api" "$tmp/releases.json"
  # the highest vX.Y.Z tag in the list
  tag=$(tr ',{' '\n\n' <"$tmp/releases.json" |
    sed -n 's/^[[:space:]]*"tag_name"[[:space:]]*:[[:space:]]*"v\([0-9][0-9A-Za-z.+-]*\)".*/\1/p' |
    sort -t. -k1,1n -k2,2n -k3,3n | tail -n 1)
  [ -n "$tag" ] || die "no releases listed at $api"
  tag=v$tag
fi
ver=${tag#v}
pkg=bic-$ver-$plat
say "installing bic $ver for $plat"

fetch "$dl/$tag/SHA256SUMS" "$tmp/SHA256SUMS"
want=$(awk -v f="$pkg.tar.gz" '$2 == f || $2 == "*" f { print $1 }' "$tmp/SHA256SUMS")
[ -n "$want" ] || die "SHA256SUMS of $tag has no $pkg.tar.gz"
fetch "$dl/$tag/$pkg.tar.gz" "$tmp/$pkg.tar.gz"
got=$(sha256 "$tmp/$pkg.tar.gz")
[ "$got" = "$want" ] || die "$pkg.tar.gz has SHA-256 $got, but SHA256SUMS says $want; not installing it"
say "checked $pkg.tar.gz against SHA256SUMS"

tar -xzf "$tmp/$pkg.tar.gz" -C "$tmp"
[ -f "$tmp/$pkg/bic" ] || die "$pkg.tar.gz has no bic"
if [ "$os" = macos ]; then
  xattr -dr com.apple.quarantine "$tmp/$pkg" 2>/dev/null || true
fi
chmod +x "$tmp/$pkg/bic" "$tmp/$pkg/bils" "$tmp/$pkg/bimake" 2>/dev/null || true
"$tmp/$pkg/bic" install "$@"
