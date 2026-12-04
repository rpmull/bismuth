#!/usr/bin/env bash
# Builds bic from its Bismuth sources, with a released bic as the only
# other compiler:
#
#   tools/ci/bootstrap.sh OUT [VERSION]
#
# Stage 0 is a released bic for this host: the latest release whose files
# download (one of the last five), or BISMUTH_BOOT_VERSION's, downloaded from the mesh's git and checked
# against that release's SHA256SUMS (BISMUTH_BOOT=path uses a bic already
# here instead). Stage 0 builds stage 1 from compiler/, stage 1 builds
# stage 2 and stage 2 builds stage 3, which must be byte for byte stage 2:
# the compiler reproduces itself. OUT gets stage 3, which says VERSION
# (default 0.1.0-dev) in `bic version`.
#
# BISMUTH_RELEASES_API and BISMUTH_DOWNLOAD point it at a mirror, as for
# scripts/install.sh.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
# absolute, without needing it to exist (macOS realpath has no -m)
out="$1"
case $out in /*) ;; *) out=$PWD/$out ;; esac
version=${2:-0.1.0-dev}
src=$root/compiler
api=${BISMUTH_RELEASES_API:-https://git.philab.io/api/v1/repos/ryan/bismuth/releases}
dl=${BISMUTH_DOWNLOAD:-https://git.philab.io/ryan/bismuth/releases/download}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

sha256() { if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1; }

boot=${BISMUTH_BOOT:-}
# absolute: build.sh runs in compiler/
if [ -n "$boot" ]; then boot=$(cd "$(dirname "$boot")" && pwd)/$(basename "$boot"); fi
if [ -z "$boot" ]; then
  case "$(uname -s)-$(uname -m)" in
    Linux-x86_64) plat=linux-x86_64 ext=tar.gz ;;
    Linux-aarch64 | Linux-arm64) plat=linux-arm64 ext=tar.gz ;;
    Darwin-arm64) plat=macos-arm64 ext=tar.gz ;;
    Darwin-x86_64) plat=macos-x86_64 ext=tar.gz ;;
    MINGW* | MSYS* | CYGWIN*) plat=windows-x86_64 ext=zip ;;
    *) echo "bootstrap: no bic release for $(uname -s) $(uname -m)" >&2; exit 1 ;;
  esac
  # BISMUTH_BOOT_VERSION's, or the newest of the last few releases whose
  # files download and match: a newest release whose files the forge
  # cannot serve yet (pmh/phosphorus#1176) falls back to the one before
  if [ -n "${BISMUTH_BOOT_VERSION:-}" ]; then
    vers=$BISMUTH_BOOT_VERSION
  else
    vers=$(curl -fsSL "$api?limit=5" | tr ',{' '\n\n' | sed -n 's/^"tag_name":"v\([^"]*\)".*/\1/p')
    [ -n "$vers" ] || { echo "bootstrap: no releases listed at $api" >&2; exit 1; }
  fi
  ver=
  for v in $vers; do
    pkg=bic-$v-$plat
    echo "stage 0: bic $v ($pkg.$ext)"
    if ! curl -fsSL -o "$work/$pkg.$ext" "$dl/v$v/$pkg.$ext" || ! curl -fsSL -o "$work/SHA256SUMS" "$dl/v$v/SHA256SUMS"; then
      echo "bootstrap: cannot download bic $v" >&2
      continue
    fi
    want=$(awk -v f="$pkg.$ext" '$2 == f || $2 == "*" f { print $1 }' "$work/SHA256SUMS")
    got=$(sha256 "$work/$pkg.$ext")
    [ -n "$want" ] && [ "$want" = "$got" ] || { echo "bootstrap: $pkg.$ext does not match SHA256SUMS" >&2; exit 1; }
    ver=$v
    break
  done
  [ -n "$ver" ] || { echo "bootstrap: no release's bic downloads: $(echo $vers)" >&2; exit 1; }
  if [ "$ext" = zip ]; then
    (cd "$work" && python3 -m zipfile -e "$pkg.$ext" .)
    boot=$work/$pkg/bic.exe
  else
    tar -xzf "$work/$pkg.$ext" -C "$work"
    boot=$work/$pkg/bic
  fi
  chmod +x "$boot" 2>/dev/null || true
fi

x=
case "$(uname -s)" in MINGW* | MSYS* | CYGWIN*) x=.exe ;; esac
stage() {
  local n=$1 bic=$2
  echo "stage $n: built by $("$bic" version | head -n1)"
  local t0=$SECONDS
  bash "$src/build.sh" "$bic" "$work/stage$n$x" "$version"
  echo "stage $n: $((SECONDS - t0))s"
}
stage 1 "$boot"
stage 2 "$work/stage1$x"
stage 3 "$work/stage2$x"
if ! cmp -s "$work/stage2$x" "$work/stage3$x"; then
  echo "bootstrap: stage 2 and stage 3 differ: the compiler does not reproduce itself" >&2
  exit 1
fi
echo "stage 2 = stage 3"
mkdir -p "$(dirname "$out")"
cp "$work/stage3$x" "$out"
