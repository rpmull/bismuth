#!/bin/sh
# Builds and installs the Bismuth toolchain: bic (compiler, formatter) and
# bils (language server). Needs Go 1.22+.
#
#   scripts/install.sh            installs into ~/.local/bin
#   PREFIX=/usr/local scripts/install.sh   installs into /usr/local/bin
set -eu
cd "$(dirname "$0")/.."
bin="${PREFIX:-$HOME/.local}/bin"
mkdir -p "$bin"
go build -o "$bin/bic" ./cmd/bic
go build -o "$bin/bils" ./cmd/bils
echo "installed bic and bils in $bin"
case ":$PATH:" in
  *":$bin:"*) ;;
  *) echo "note: $bin is not on your PATH" ;;
esac
