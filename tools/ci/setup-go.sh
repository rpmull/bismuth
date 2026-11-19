#!/usr/bin/env bash
# Go 1.22+ on the job's PATH: the runner host's own when it's new enough,
# else the latest stable release from go.dev, checked against its published
# SHA-256 and kept on the host for later runs.
set -euo pipefail
# a runner may start jobs with no HOME (the mesh's Linux runners, as root)
if [ -z "${HOME:-}" ]; then
  HOME=$(getent passwd "$(id -u)" 2>/dev/null | cut -d: -f6)
  export HOME="${HOME:-/root}"
  echo "HOME=$HOME" >>"$GITHUB_ENV"
fi
minor() { go version 2>/dev/null | sed -nE 's/.*go1\.([0-9]+).*/\1/p'; }
if [ -n "$(minor)" ] && [ "$(minor)" -ge 22 ]; then
  go version
  exit 0
fi
case "$(uname -s)-$(uname -m)" in
  Linux-x86_64) plat=linux-amd64 ;;
  Linux-aarch64 | Linux-arm64) plat=linux-arm64 ;;
  Darwin-arm64) plat=darwin-arm64 ;;
  Darwin-x86_64) plat=darwin-amd64 ;;
  *)
    echo "::error::Go 1.22+ is required, and none is downloaded for $(uname -s) $(uname -m)"
    exit 1
    ;;
esac
json=$(curl -fsSL 'https://go.dev/dl/?mode=json')
# the file name and SHA-256 of the latest stable release for $plat, with jq
# or, on hosts without it (the Raspberry Pi runner), python3
if command -v jq >/dev/null; then
  file=$(jq -r --arg p "$plat.tar.gz" '[.[] | select(.stable)][0].files[] | select(.filename | endswith($p)) | .filename' <<<"$json")
  sum=$(jq -r --arg f "$file" '[.[] | select(.stable)][0].files[] | select(.filename == $f) | .sha256' <<<"$json")
else
  read -r file sum < <(python3 -c '
import json, sys
r = [x for x in json.load(sys.stdin) if x["stable"]][0]
f = [f for f in r["files"] if f["filename"].endswith(sys.argv[1])][0]
print(f["filename"], f["sha256"])' "$plat.tar.gz" <<<"$json")
fi
[ -n "$file" ] || { echo "::error::no $plat build listed on go.dev"; exit 1; }
dir="${XDG_CACHE_HOME:-$HOME/.cache}/bismuth-ci/${file%.tar.gz}"
if [ ! -x "$dir/go/bin/go" ]; then
  tmp=$(mktemp -d)
  curl -fsSL -o "$tmp/$file" "https://go.dev/dl/$file"
  echo "$sum  $tmp/$file" | sha256sum -c -
  mkdir -p "$dir"
  tar -xzf "$tmp/$file" -C "$dir"
  rm -rf "$tmp"
fi
echo "$dir/go/bin" >>"$GITHUB_PATH"
"$dir/go/bin/go" version
