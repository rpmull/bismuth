#!/usr/bin/env bash
# bootstrap.sh: build the self-hosted compiler three times and check that
# it reproduces itself.
#
#   stage 1  the Go bic builds selfhost/bic.bi
#   stage 2  stage 1 builds selfhost/bic.bi
#   stage 3  stage 2 builds selfhost/bic.bi
#
# Stages 2 and 3 are the same compiler built by itself, so they must be
# byte-identical. The compilers land in selfhost/out/. Needs Go and x86-64
# Linux (the self-hosted compiler only writes x86-64 Linux executables).
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
out="$here/out"
mkdir -p "$out"
cd "$here"

echo "building the Go bic"
(cd .. && go build -o "$out/go-bic" ./cmd/bic)

echo "stage 1: the Go bic builds bic.bi"
"$out/go-bic" build --no-lint -o "$out/stage1" bic.bi
echo "stage 2: stage 1 builds bic.bi"
"$out/stage1" -o "$out/stage2" bic.bi
echo "stage 3: stage 2 builds bic.bi"
"$out/stage2" -o "$out/stage3" bic.bi

if cmp -s "$out/stage2" "$out/stage3"; then
    echo "fixed point: stage 2 and stage 3 are identical ($(wc -c < "$out/stage3") bytes)"
else
    echo "stage 2 and stage 3 differ" >&2
    exit 1
fi
