#!/usr/bin/env bash
# Picks this host's build of bic from a dist/ directory (package.sh's
# out/dist, as the release and ci workflows download it) and checks every
# program with it: natively built executables on Linux x64 and arm64 (bic's
# default there is arm64 code), Windows and macOS (arm64 code on Apple
# Silicon, x86-64 on Intel). Programs run in the default profile, then
# with --debug, -Os and --allocator=bismuth; TEST_DIST_DEFAULT_ONLY=1 runs
# the default profile alone (the release's check). CHECK_PROGRAMS_ONLY=<regex>
# narrows each run to the programs whose path it matches
# (tools/ci/check-programs.sh).
#
#   tools/ci/test-dist.sh dist [platform]
#
# With a platform (linux-x86_64, windows-x86_64, macos), the host must be
# one: a job that a runner of another kind took fails rather than testing
# another build than the one it is named for.
set -euo pipefail
dist=${1:-dist}
expect=${2:-}
case "$(uname -s)-$(uname -m)" in
  Linux-x86_64) name=linux-x86_64 ;;
  Linux-aarch64 | Linux-arm64) name=linux-arm64 ;;
  Darwin-arm64) name=macos-arm64 ;;
  Darwin-x86_64) name=macos-x86_64 ;;
  MINGW* | MSYS* | CYGWIN*) name=windows-x86_64 ;;
  *) echo "::error::no bic build for $(uname -s) $(uname -m)"; exit 1 ;;
esac
if [ -n "$expect" ] && [ "${name#"$expect"}" = "$name" ]; then
  echo "::error::this job tests $expect, but $(hostname) is $name"
  exit 1
fi
bic="$dist/$name/bic"
[ -f "$bic.exe" ] && bic="$bic.exe"
chmod +x "$bic" 2>/dev/null || true
"$bic" version
bash tools/ci/check-programs.sh "$bic"
[ -z "${TEST_DIST_DEFAULT_ONLY:-}" ] || exit 0
bash tools/ci/check-programs.sh "$bic" --debug
bash tools/ci/check-programs.sh "$bic" -Os
bash tools/ci/check-programs.sh "$bic" --allocator=bismuth
