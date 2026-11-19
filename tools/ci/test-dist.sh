#!/usr/bin/env bash
# Picks this host's build of bic from a dist/ directory (package.sh's
# out/dist, as the release and ci workflows download it) and checks every
# program with it: natively built executables on Linux x64, Windows and
# macOS (x86-64 code, through Rosetta 2 on Apple Silicon); interpreted on
# hosts that can't run x86-64 code. Programs run in the default profile,
# then with --debug and -Os.
#
#   tools/ci/test-dist.sh dist
set -euo pipefail
dist=${1:-dist}
case "$(uname -s)-$(uname -m)" in
  Linux-x86_64) name=linux-x86_64 ;;
  Linux-aarch64 | Linux-arm64) name=linux-arm64 ;;
  Darwin-arm64) name=macos-arm64 ;;
  Darwin-x86_64) name=macos-x86_64 ;;
  MINGW* | MSYS* | CYGWIN*) name=windows-x86_64 ;;
  *) echo "::error::no bic build for $(uname -s) $(uname -m)"; exit 1 ;;
esac
bic="$dist/$name/bic"
[ -f "$bic.exe" ] && bic="$bic.exe"
chmod +x "$bic" 2>/dev/null || true
"$bic" version
bash tools/ci/check-programs.sh "$bic"
bash tools/ci/check-programs.sh "$bic" --debug
bash tools/ci/check-programs.sh "$bic" -Os
