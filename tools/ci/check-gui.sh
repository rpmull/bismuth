#!/usr/bin/env bash
# Windowed programs: builds examples/window for every target, then runs
# what this host can show. Windows: the window event test
# (tests/gui/events_windows.bi against its .out) and examples/window for
# 60 frames on Vulkan (when a Vulkan driver is installed) and Direct3D 11,
# then its --app build (GUI subsystem, manifest, icon, version
# information) on Direct3D 11, with the version information and icon read
# back through Windows. Linux: examples/window on Vulkan under Xvfb (X11)
# when xvfb-run and a Vulkan driver (lavapipe will do) are there, and under
# a headless weston (Wayland) when weston is there, with and without
# libdecor; the Wayland window event test (tests/gui/events_wayland.bi) in
# weston's X11 backend nested in Xvfb, which gives it a seat that XTest
# drives. What a host lacks is skipped (the mesh runners may have no
# weston); the packaged builds' resources are listed with llvm-readobj when
# it is installed. macOS: the .app bundle's signature checked with
# codesign, then examples/window on Metal, plain and from the bundle,
# which needs a logged-in desktop session.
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

# packaging (#19): Windows resources and a macOS .app bundle
app=(--no-lint --app --icon install/assets/bismuth-app.png --app-name "Bismuth Window" --app-version 1.2.3 --company Bismuth --copyright "Bismuth authors")
"$bic" build "${app[@]}" --target windows -o "$out/window-app.exe" examples/window/main.bi \
  && ok "examples/window builds with --app for Windows" || bad "examples/window --app for Windows"
"$bic" build "${app[@]}" --app-id dev.bismuth.window --target macos -o "$out/Window.app" examples/window/main.bi \
  && [ -f "$out/Window.app/Contents/_CodeSignature/CodeResources" ] && [ -f "$out/Window.app/Contents/Resources/AppIcon.icns" ] \
  && ok "examples/window builds as Window.app" || bad "examples/window --app for macOS"
if command -v llvm-readobj >/dev/null; then
  res=$(llvm-readobj --coff-resources "$out/window-app.exe" 2>&1)
  if grep -q "MANIFEST (ID 24)" <<<"$res" && grep -q "GROUP_ICON (ID 14)" <<<"$res" && grep -q "VERSIONINFO (ID 16)" <<<"$res"; then
    ok "window-app.exe has a manifest, an icon and version information"
  else
    bad "window-app.exe resources"
    echo "$res"
  fi
fi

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
    run_app=("$out/window-app.exe")
    session=$(powershell -NoProfile -Command '(Get-Process -Id $PID).SessionId' | tr -d '\r')
    if [ "$session" = 0 ]; then
      desktops=$(powershell -NoProfile -Command '@(Get-Process explorer -ErrorAction SilentlyContinue | Where-Object SessionId -gt 0).Count' | tr -d '\r')
      if [ "${desktops:-0}" = 0 ]; then
        echo "skip  examples/window runs: session 0 and no one logged on to present to"
        run=()
      else
        echo "note  session 0 (no desktop): running examples/window in the logged-in desktop session"
        run=(powershell -NoProfile -ExecutionPolicy Bypass -File "$(cygpath -w tools/ci/run-desktop.ps1)" "$(cygpath -w "$out/window.exe")")
        run_app=("${run[@]:0:${#run[@]}-1}" "$(cygpath -w "$out/window-app.exe")")
      fi
    fi
    if [ ${#run[@]} -gt 0 ]; then
      if [ -f "${SYSTEMROOT:-C:/Windows}/System32/vulkan-1.dll" ]; then
        frames "examples/window, Vulkan" "${run[@]}" --backend vulkan
      else
        echo "skip  examples/window, Vulkan: no vulkan-1.dll on this host"
      fi
      frames "examples/window, Direct3D 11" "${run[@]}" --backend d3d11
      # the --app build: GUI subsystem, per-monitor-v2 and UTF-8 manifest,
      # icon; stdout still reaches the log, which is redirected
      frames "examples/window --app (manifest, icon), Direct3D 11" "${run_app[@]}" --backend d3d11
    fi
    exe=$(cygpath -w "$out/window-app.exe")
    product=$(powershell -NoProfile -Command "(Get-Item '$exe').VersionInfo.ProductName + ' ' + (Get-Item '$exe').VersionInfo.FileVersion" | tr -d '\r')
    [ "$product" = "Bismuth Window 1.2.3" ] && ok "window-app.exe version information: $product" || bad "window-app.exe version information: '$product'"
    icons=$(powershell -NoProfile -Command "Add-Type -Namespace W -Name S -MemberDefinition '[DllImport(\"shell32.dll\", CharSet = CharSet.Unicode)] public static extern uint ExtractIconExW(string f, int i, IntPtr[] l, IntPtr[] s, uint n);'; [W.S]::ExtractIconExW('$exe', -1, \$null, \$null, 0)" | tr -d '\r')
    [ "$icons" = 1 ] && ok "window-app.exe has an icon Windows reads" || bad "window-app.exe icons: '$icons'"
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
    plutil -lint "$out/Window.app/Contents/Info.plist" "$out/Window.app/Contents/_CodeSignature/CodeResources" >/dev/null \
      && ok "Window.app: Info.plist and CodeResources are valid" || bad "Window.app: plutil -lint"
    if codesign --verify --strict --verbose=2 "$out/Window.app" 2>"$out/log"; then
      ok "Window.app: codesign --verify --strict"
    else
      bad "Window.app: codesign --verify"
      cat "$out/log"
      codesign -dvvv "$out/Window.app" 2>&1
    fi
    frames "Window.app, Metal" "$out/Window.app/Contents/MacOS/Bismuth Window" --backend metal
    ;;
esac
rm -rf "$out"
[ "$fail" -eq 0 ]
