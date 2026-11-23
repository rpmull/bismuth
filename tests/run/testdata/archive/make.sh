#!/usr/bin/env bash
# Remakes the archives tests/run/archive_zip.bi and archive_tar.bi read,
# with Info-ZIP's zip 3.0 and GNU tar 1.35 (other versions write the same
# entries, not always the same bytes). Every file has mtime 1700000000.
#
#   tests/run/testdata/archive/make.sh
set -euo pipefail
out=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"

# zip: deflated and stored files, a directory, an empty file, a UTF-8 name
# (not flagged, as Info-ZIP writes it) and a symlink; then zip64 records forced
mkdir -p z/dir
cd z
python3 -c "
import random
open('hello.txt', 'w').write('hello from the zip tool\n' * 20)
open('dir/empty.txt', 'w').close()
r = random.Random(7)
open('dir/data.bin', 'wb').write(bytes(r.randrange(256) for _ in range(300)))
open('ünï.txt', 'w').write('a UTF-8 name\n')
"
ln -s hello.txt link
chmod 644 hello.txt dir/empty.txt ünï.txt
chmod 600 dir/data.bin
chmod 755 dir
find . -exec touch -h -d @1700000000 {} +
rm -f "$out/normal.zip" "$out/zip64.zip"
TZ=UTC zip -q -r -y -n .bin "$out/normal.zip" hello.txt dir ünï.txt link
TZ=UTC zip -q -fz "$out/zip64.zip" hello.txt dir/data.bin
cd ..

# tar: a pax long name (over 100 bytes in one part), a long symlink target,
# a symlink, a hard link, a UTF-8 name; as pax (gzipped) and GNU (L/K records)
long="long-file-name-$(printf 'x%.0s' {1..105}).txt"
target="target/$(printf 'y%.0s' {1..110})"
mkdir -p tree/sub
printf 'pax long name\n' > "tree/$long"
python3 -c "open('tree/sub/big.txt', 'w').write('tar line\n' * 400)"
: > tree/sub/empty
printf 'ünï\n' > tree/ünï.txt
ln -s sub/big.txt tree/link
ln tree/sub/big.txt tree/hard
ln -s "$target" tree/longlink
chmod 755 tree tree/sub
chmod 644 tree/sub/big.txt tree/sub/empty tree/ünï.txt "tree/$long"
find tree -exec touch -h -d @1700000000 {} +
opts=(--sort=name --mtime=@1700000000 --owner=0 --group=0 --numeric-owner --blocking-factor=1)
tar "${opts[@]}" --format=pax --pax-option=delete=atime,delete=ctime -czf "$out/pax.tar.gz" tree
tar "${opts[@]}" --format=gnu -cf "$out/gnu.tar" tree

# ustar: a 113-byte path split into the prefix and name fields
dir="u/$(printf 'p%.0s' {1..60})"
mkdir -p "$dir"
printf 'ustar split\n' > "$dir/$(printf 'q%.0s' {1..50})"
chmod 755 u "$dir"
chmod 644 "$dir"/*
find u -exec touch -h -d @1700000000 {} +
tar "${opts[@]}" --format=ustar -cf "$out/ustar.tar" u
