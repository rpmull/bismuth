#!/usr/bin/env bash
# Windowed programs: builds examples/window for every target, then runs
# what this host can show. Windows: the window event test
# (tests/gui/events_windows.bi against its .out) and examples/window for
# 60 frames on Vulkan (when a Vulkan driver is installed) and Direct3D 11.
# Linux: examples/window on Vulkan under Xvfb when xvfb-run and a Vulkan
# driver (lavapipe will do) are there; otherwise build only. macOS:
# examples/window on Metal, which needs a logged-in desktop session.
#
#   tools/ci/check-gui.sh path/to/bic
set -uo pipefail
bic=$1
case "$bic" in /*) ;; *) bic="$PWD/$bic" ;; esac
out=$(mktemp -d)
fail=0
ok() { echo "ok    $*"; }
bad() { echo "FAIL  $*"; fail=1; }

for t in linux windows macos; do
  if "$bic" build --no-lint --target "$t" -o "$out/window-$t" examples/window/main.bi; then
    ok "examples/window builds for $t"
  else
    bad "examples/window for $t"
  fi
done
"$bic" build --no-lint --gui --target windows -o "$out/window-gui.exe" examples/window/main.bi \
  && ok "examples/window builds with --gui" || bad "examples/window --gui"

frames() { # name, command...
  local name=$1
  shift
  local log="$out/log"
  if "$@" --frames 60 >"$log" 2>&1 && grep -q "^frames: 60" "$log"; then
    ok "$name: $(grep -E '^(backend|adapter)' "$log" | tr '\n' ' ')$(grep '^frames' "$log")"
  else
    bad "$name"
    cat "$log"
  fi
}

case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN*)
    if "$bic" build --no-lint -o "$out/events.exe" tests/gui/events_windows.bi; then
      got=$("$out/events.exe" | tr -d '\r')
      if [ "$got" = "$(tr -d '\r' < tests/gui/events_windows.out)" ]; then
        ok "tests/gui/events_windows.bi"
      else
        bad "tests/gui/events_windows.bi: output differs"
        diff <(tr -d '\r' < tests/gui/events_windows.out) <(echo "$got")
      fi
    else
      bad "tests/gui/events_windows.bi does not build"
    fi
    "$bic" build --no-lint -o "$out/window.exe" examples/window/main.bi
    if [ -f "${SYSTEMROOT:-C:/Windows}/System32/vulkan-1.dll" ]; then
      frames "examples/window, Vulkan" "$out/window.exe" --backend vulkan
    else
      echo "skip  examples/window, Vulkan: no vulkan-1.dll on this host"
    fi
    frames "examples/window, Direct3D 11" "$out/window.exe" --backend d3d11
    ;;
  Linux)
    if command -v xvfb-run >/dev/null && ls /usr/share/vulkan/icd.d/*.json >/dev/null 2>&1 && [ "$(uname -m)" = x86_64 ]; then
      "$bic" build --no-lint -o "$out/window" examples/window/main.bi
      frames "examples/window, Vulkan under Xvfb" xvfb-run -a "$out/window" --backend vulkan
    else
      echo "skip  examples/window run: needs xvfb-run and a Vulkan driver (mesa-vulkan-drivers)"
    fi
    ;;
  Darwin)
    "$bic" build --no-lint -o "$out/window" examples/window/main.bi
    frames "examples/window, Metal" "$out/window" --backend metal
    ;;
esac
rm -rf "$out"
[ "$fail" -eq 0 ]
