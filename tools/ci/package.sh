#!/usr/bin/env bash
# Builds bic, bils and bimake for every platform they run on, with one bic
# on one Linux machine (bic cross-compiles), and packages them with the docs,
# the samples, third_party/ (the C sources bic builds for bundled
# libraries, found beside bic) and skills/bismuth (the Claude Code skill
# bic install puts in ~/.claude/skills):
#
#   tools/ci/package.sh VERSION [OUT]
#
# The building bic is $BIC, else one made by tools/ci/bootstrap.sh from a
# released bic. OUT (default out/) gets bic-VERSION-<platform>.tar.gz
# (.zip for Windows), the install scripts (install.sh, install.ps1),
# SHA256SUMS of all of them, and dist/<platform>/bic[.exe], bils[.exe] and bimake[.exe]
# (the bare binaries, for the test jobs).
#
# The macOS packages hold native executables: arm64 for Apple Silicon,
# x86-64 for Intel Macs. Each bic builds that CPU's code by default.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
version=$1
# absolute, without needing it to exist (macOS realpath has no -m)
out="${2:-out}"
case $out in /*) ;; *) out=$PWD/$out ;; esac
src=$root/compiler
rm -rf "$out"
mkdir -p "$out/dist"
bic=${BIC:-}
if [ -z "$bic" ]; then
  bic=$out/boot/bic
  bash "$root/tools/ci/bootstrap.sh" "$bic" "$version"
fi
bic=$(realpath "$bic")
for t in linux:amd64:linux-x86_64 linux:arm64:linux-arm64 windows:amd64:windows-x86_64 macos:amd64:macos-x86_64 macos:arm64:macos-arm64; do
  target=${t%%:*}
  rest=${t#*:}
  arch=${rest%%:*}
  name=${rest#*:}
  x=
  [ "$target" = windows ] && x=.exe
  dir=$out/dist/$name
  mkdir -p "$dir"
  flags=(--release --target "$target" --arch "$arch")
  echo "== $name"
  # build.sh writes the generated sources (the embedded std, the version);
  # bic allocates through BismuthAllocator, which builds bic about a fifth
  # faster than the C library's malloc at no more peak memory (#203)
  bash "$src/build.sh" "$bic" "$dir/bic$x" "$version" "${flags[@]}" --allocator=bismuth
  (cd "$src" && "$bic" build --no-lint "${flags[@]}" -o "$dir/bils$x" bils.bi)
  (cd "$src" && "$bic" build --no-lint "${flags[@]}" -o "$dir/bimake$x" bimake.bi)
  pkg="bic-$version-$name"
  stage="$out/stage/$pkg"
  mkdir -p "$stage/samples" "$stage/docs"
  cp "$dir/bic$x" "$dir/bils$x" "$dir/bimake$x" "$stage/"
  cp "$root/README.md" "$stage/"
  cp "$root"/docs/*.md "$stage/docs/"
  cp "$root"/samples/*.bi "$root"/samples/*.out "$root"/samples/README.md "$stage/samples/"
  cp -r "$root/third_party" "$stage/"
  # the Claude Code skill, with the docs it points to; bic install puts it
  # in ~/.claude/skills/bismuth
  mkdir -p "$stage/skills/bismuth/docs"
  cp "$root/tools/claude-skill/bismuth/SKILL.md" "$stage/skills/bismuth/"
  cp "$root"/docs/*.md "$stage/skills/bismuth/docs/"
  if [ "$target" = windows ]; then
    (cd "$out/stage" && python3 -m zipfile -c "../$pkg.zip" "$pkg")
  else
    tar -C "$out/stage" -czf "$out/$pkg.tar.gz" "$pkg"
  fi
done
rm -rf "$out/stage" "$out/boot"
cp "$root/scripts/install.sh" "$root/scripts/install.ps1" "$out/"
(cd "$out" && sha256sum bic-*.tar.gz bic-*.zip install.sh install.ps1 > SHA256SUMS)
ls -l "$out"
