#!/usr/bin/env bash
# Windowed programs: builds examples/window for every target, then runs
# what this host can show. Windows: the window event test
# (tests/gui/events_windows.bi against its .out) and examples/window for
# 60 frames on Vulkan (when a Vulkan driver is installed) and Direct3D 11.
# Linux: examples/window on Vulkan under Xvfb (X11) when xvfb-run and a
# Vulkan driver (lavapipe will do) are there, and under a headless weston
# (Wayland) when weston is there, with and without libdecor; the Wayland
# window event test (tests/gui/events_wayland.bi) in weston's X11 backend
# nested in Xvfb, which gives it a seat that XTest drives. What a host
# lacks is skipped (the mesh runners may have no weston). macOS:
# examples/window on Metal, which needs a logged-in desktop session.
#
#   tools/ci/check-gui.sh path/to/bic
set -uo pipefail
bic=$1
case "$bic" in /*) ;; *) bic="$PWD/$bic" ;; esac
mkdir -p out
out=$(mktemp -d "$PWD/out/gui.XXXXXX")   # in the workspace: run-desktop.ps1's user must reach it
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
  if "$@" --frames 60 >"$log" 2>&1 && tr -d '\r' <"$log" | grep -q "^frames: 60"; then
    ok "$name: $(tr -d '\r' <"$log" | grep -E '^(backend|adapter|frames)' | tr '\n' ' ')"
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
    run=("$out/window.exe")
    session=$(powershell -NoProfile -Command '(Get-Process -Id $PID).SessionId' | tr -d '\r')
    if [ "$session" = 0 ]; then
      desktops=$(powershell -NoProfile -Command '@(Get-Process explorer -ErrorAction SilentlyContinue | Where-Object SessionId -gt 0).Count' | tr -d '\r')
      if [ "${desktops:-0}" = 0 ]; then
        echo "skip  examples/window runs: session 0 and no one logged on to present to"
        run=()
      else
        echo "note  session 0 (no desktop): running examples/window in the logged-in desktop session"
        run=(powershell -NoProfile -ExecutionPolicy Bypass -File "$(cygpath -w tools/ci/run-desktop.ps1)" "$(cygpath -w "$out/window.exe")")
      fi
    fi
    if [ ${#run[@]} -gt 0 ]; then
      if [ -f "${SYSTEMROOT:-C:/Windows}/System32/vulkan-1.dll" ]; then
        frames "examples/window, Vulkan" "${run[@]}" --backend vulkan
      else
        echo "skip  examples/window, Vulkan: no vulkan-1.dll on this host"
      fi
      frames "examples/window, Direct3D 11" "${run[@]}" --backend d3d11
    fi
    ;;
  Linux)
    native=0
    [ "$(uname -m)" = x86_64 ] && native=1
    vulkan=0
    ls /usr/share/vulkan/icd.d/*.json >/dev/null 2>&1 && vulkan=1
    "$bic" build --no-lint -o "$out/window" examples/window/main.bi
    if command -v xvfb-run >/dev/null && [ $vulkan = 1 ] && [ $native = 1 ]; then
      frames "examples/window, Vulkan under Xvfb (X11)" env BISMUTH_WINDOW=x11 xvfb-run -a "$out/window" --backend vulkan
    else
      echo "skip  examples/window under Xvfb: needs xvfb-run and a Vulkan driver (mesa-vulkan-drivers)"
    fi
    weston=tools/ci/with-weston.sh
    if [ $native = 0 ]; then
      echo "skip  Wayland runs: not an x86-64 host"
    elif ! command -v weston >/dev/null; then
      echo "skip  Wayland runs: no weston (weston --backend=headless runs them)"
    elif ! $weston --backend=headless -- true 2>/dev/null; then
      echo "skip  Wayland runs: weston --backend=headless does not start here"
    else
      if [ $vulkan = 1 ]; then
        frames "examples/window, Vulkan under headless weston (Wayland)" $weston --backend=headless -- "$out/window" --backend vulkan
        frames "examples/window, Vulkan under headless weston, no libdecor" env BISMUTH_LIBDECOR=0 $weston --backend=headless -- "$out/window" --backend vulkan
      else
        echo "skip  examples/window under weston: no Vulkan driver"
      fi
      ev=tests/gui/events_wayland
      if ! "$bic" build --no-lint -o "$out/events" "$ev.bi"; then
        bad "$ev.bi does not build"
      elif ! command -v xvfb-run >/dev/null || ! ldconfig -p 2>/dev/null | grep -q 'libXtst.so.6'; then
        echo "skip  $ev.bi: needs xvfb-run and libXtst (to drive weston's X11 backend)"
      else
        for decor in 1 0; do
          rm -f "$out/events.out"
          BISMUTH_LIBDECOR=$decor xvfb-run -a -s "-screen 0 1024x768x24" \
            $weston --backend=x11 --renderer=pixman --shell=kiosk --width=640 --height=480 -- \
            sh -c "'$out/events' >'$out/events.out'" >"$out/log" 2>&1
          rc=$?
          if [ $rc = 77 ] || grep -q 'did not start' "$out/log"; then
            echo "skip  $ev.bi: weston's X11 backend does not start here"
            break
          elif [ $rc = 0 ] && cmp -s "$out/events.out" "$ev.out"; then
            ok "$ev.bi (libdecor $decor)"
          else
            bad "$ev.bi (libdecor $decor): exit $rc, output differs"
            diff "$ev.out" "$out/events.out"
            cat "$out/log"
          fi
        done
      fi
    fi
    ;;
  Darwin)
    "$bic" build --no-lint -o "$out/window" examples/window/main.bi
    frames "examples/window, Metal" "$out/window" --backend metal
    ;;
esac
rm -rf "$out"
[ "$fail" -eq 0 ]
