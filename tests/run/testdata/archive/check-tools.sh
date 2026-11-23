#!/usr/bin/env bash
# Checks std.io.archive's writers against the system tools: builds
# write.bi with the bic given, then tests out.zip with unzip -t and lists
# out.tar.gz with tar -tzvf, unpacks both with the tools and compares the
# files with the originals. Not part of tests/run (it needs zip, unzip and
# GNU tar); run it by hand from the repository root:
#
#   tests/run/testdata/archive/check-tools.sh path/to/bic
set -euo pipefail
# unzip turns UTF-8 names into #Uxxxx escapes unless the locale is UTF-8
export LC_ALL=C.UTF-8
bic=$1
case "$bic" in /*) ;; *) bic="$PWD/$bic" ;; esac
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
"$bic" run --no-lint "$here/write.bi" "$work"
unzip -t "$work/out.zip"
unzip -Z -l "$work/out.zip"
tar -tzvf "$work/out.tar.gz"
mkdir "$work/x-zip" "$work/x-tar"
unzip -q "$work/out.zip" -d "$work/x-zip"
tar -xzf "$work/out.tar.gz" -C "$work/x-tar"
for x in x-zip x-tar; do
  [ "$(readlink "$work/$x/link")" = hello.txt ] || { echo "FAIL $x: link"; exit 1; }
  rm "$work/$x/link"
  diff -r "$work/src" "$work/$x" || { echo "FAIL $x: files differ"; exit 1; }
done
echo "ok: unzip and tar read std's archives"
