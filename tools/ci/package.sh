#!/usr/bin/env bash
# Cross-builds bic and bils for every platform they run on and packages
# each pair with the docs and samples:
#
#   tools/ci/package.sh VERSION [OUT]
#
# OUT (default out/) gets bic-VERSION-<platform>.tar.gz (.zip for Windows),
# the install scripts (install.sh, install.ps1), SHA256SUMS of all of them,
# and dist/<platform>/bic[.exe] and bils[.exe] (the bare binaries, for the
# test jobs). Both are pure Go: one Linux machine builds them all.
set -euo pipefail
version=$1
out=${2:-out}
rm -rf "$out"
mkdir -p "$out/dist"
targets="linux/amd64:linux-x86_64 linux/arm64:linux-arm64 windows/amd64:windows-x86_64 darwin/amd64:macos-x86_64 darwin/arm64:macos-arm64"
for t in $targets; do
  goos=${t%%/*}
  rest=${t#*/}
  goarch=${rest%%:*}
  name=${rest#*:}
  x=
  [ "$goos" = windows ] && x=.exe
  mkdir -p "$out/dist/$name"
  for tool in bic bils; do
    CGO_ENABLED=0 GOOS=$goos GOARCH=$goarch go build -trimpath -ldflags "-s -w -X main.version=$version -X git.philab.io/ryan/bismuth/lsp.Version=$version" -o "$out/dist/$name/$tool$x" "./cmd/$tool"
  done
  pkg="bic-$version-$name"
  stage="$out/stage/$pkg"
  mkdir -p "$stage/samples" "$stage/docs"
  cp "$out/dist/$name/bic$x" "$out/dist/$name/bils$x" "$stage/"
  cp README.md "$stage/"
  cp docs/*.md "$stage/docs/"
  cp samples/*.bi samples/*.out samples/README.md "$stage/samples/"
  if [ "$goos" = windows ]; then
    (cd "$out/stage" && python3 -m zipfile -c "../$pkg.zip" "$pkg")
  else
    tar -C "$out/stage" -czf "$out/$pkg.tar.gz" "$pkg"
  fi
done
rm -rf "$out/stage"
cp scripts/install.sh scripts/install.ps1 "$out/"
(cd "$out" && sha256sum bic-*.tar.gz bic-*.zip install.sh install.ps1 > SHA256SUMS)
ls -l "$out"
