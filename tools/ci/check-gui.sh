#!/usr/bin/env bash
# Windowed programs: builds examples/window, examples/triangle,
# examples/sprites, examples/ui, examples/webview and examples/desktop for
# every target, then runs what this host can show (examples/webview --test where WebView2 or
# WebKitGTK 4.1 is installed: in the desktop session on Windows, under
# Xvfb on Linux).
# Everywhere a backend opens, tests/gpu/gfxdraw.bi draws on a headless
# device with each of the host's backends (Vulkan; Direct3D 12 and 11 on
# Windows; Metal on macOS) and its pixels are compared with
# tests/gpu/draw.bi's CPU rasterizer, and tests/gpu/gfxmore.bi runs its
# checks of compute passes, storage buffers, mipmaps, MSAA, depth
# sampling, sorted passes, parallel translation and GPU timing, and
# tests/gpu/gfxengine.bi its checks of what an engine renderer ported from
# bgfx needs (blend state, depth-only passes, ...), and tests/gpu/hostmem.bi
# its checks of buffers over host memory, and tests/gpu/gfxprovider.bi
# its checks of a Vulkan driver named with gfx.provideVulkan and of
# frames copied into memory (gfx.openPixels) on Vulkan; headless
# devices need no desktop, so this runs in a Windows service session too. Windows: the window event test
# (tests/gui/events_windows.bi against its .out), the text, cursor, scale,
# display, wait and clipboard tests (tests/gui/text_windows.bi, cursor_windows.bi, wait_windows.bi,
# scale_windows.bi, display_windows.bi, titlebar_windows.bi,
# clipboard_windows.bi), the pointer
# lock test (tests/gui/pointer_windows.bi, in the desktop session), the UI Automation test (tests/gui/access_windows.ps1
# driving access_windows.bi, in the desktop session) and examples/window for
# 60 frames on Vulkan (when a Vulkan driver is installed) and Direct3D 11,
# then its --app build (GUI subsystem, manifest, icon, version
# information) on Direct3D 11, with the version information and icon read
# back through Windows. Linux: the text, cursor, scale, display, window
# manager, pointer and clipboard tests (tests/gui/text_x11.bi,
# cursor_x11.bi, scale_x11.bi, display_x11.bi, titlebar_x11.bi, titlebar_cursor_x11.bi, wm_x11.bi, pointer_x11.bi,
# clipboard_x11.bi) under Xvfb, the
# AT-SPI test (tests/gui/access_linux.bi) under Xvfb and dbus-run-session,
# the compose and IBus test (tests/gui/im_x11.bi, with tools/ci/with-ibus.sh
# when ibus is installed); examples/window
# on Vulkan under Xvfb (X11)
# when xvfb-run and a Vulkan driver (lavapipe will do) are there, and under
# a headless weston (Wayland) when weston is there, with and without
# libdecor, as are tests/gui/display_wayland.bi and scale_wayland.bi (under
# weston --scale=2); the
# Wayland window event and pointer lock tests (tests/gui/events_wayland.bi,
# pointer_wayland.bi) in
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
  for ex in window triangle sprites ui webview desktop; do
    if "$bic" build --no-lint --target "$t" -o "$out/$ex-$t" "examples/$ex/main.bi"; then
      ok "examples/$ex builds for $t"
    else
      bad "examples/$ex for $t"
    fi
  done
done
"$bic" build --no-lint --gui --target windows -o "$out/window-gui.exe" examples/window/main.bi \
  && ok "examples/window builds with --gui" || bad "examples/window --gui"

# packaging (#19): Windows resources and a macOS .app bundle
app=(--no-lint --app --icon compiler/assets/bismuth-app.png --app-name "Bismuth Window" --app-version 1.2.3 --company Bismuth --copyright "Bismuth authors")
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

# webviewrun <name> <command...>: examples/webview --test, which serves its
# page from a task, exchanges messages with it and closes by itself; exit 3
# means no web view on this host (WebKitGTK or WebView2 not installed)
webviewrun() {
  local name=$1
  shift
  local log="$out/log"
  "$@" --test >"$log" 2>&1
  local rc=$?
  if [ $rc = 3 ]; then
    echo "skip  $name: $(tr -d '\r' <"$log" | tail -1)"
  elif [ $rc = 0 ] && tr -d '\r' <"$log" | grep -q "^webview: ok"; then
    ok "$name: page served by a task, messages both ways, navigation filter, proxy"
  else
    bad "$name (exit $rc)"
    cat "$log"
  fi
}

# gfxdraw <backend>: tests/gpu/gfxdraw.bi on a headless device, its color
# and GUI pixels within 1 of draw.bi's CPU rasterizer and every check ok
gfxdraw() {
  local be=$1 exe=$out/gfxdraw cpu=$out/draw
  case "$(uname -s)" in MINGW* | MSYS* | CYGWIN*) exe=$exe.exe cpu=$cpu.exe ;; esac
  if [ ! -x "$exe" ]; then
    "$bic" build --no-lint -o "$exe" tests/gpu/gfxdraw.bi && "$bic" build --no-lint -o "$cpu" tests/gpu/draw.bi \
      && "$cpu" | tr -d '\r' >"$out/draw.txt" && "$bic" shader --no-lint -o "$out/shaders" tests/gpu/draw.bi >/dev/null \
      || { bad "tests/gpu/gfxdraw.bi does not build"; return; }
  fi
  BISMUTH_GFX=$be BISMUTH_TEST_SHADERS=$out/shaders "$exe" 2>"$out/gfxdraw.err" | tr -d '\r' >"$out/gfxdraw.txt"
  if grep -q '^skip:' "$out/gfxdraw.txt"; then
    echo "skip  gfxdraw, $be: $(head -1 "$out/gfxdraw.txt")"
    return
  fi
  local adapter
  adapter=$(tr -d '\r' <"$out/gfxdraw.err" | sed -n 's/^adapter: //p')
  local diff
  diff=$(awk 'NR == FNR { if ($1 ~ /:$/) s = $1; else if (s != "") cpu[s " " $1 " " $2] = $0; next }
              $1 ~ /:$/ { s = $1; next }
              /^(ok|FAIL) / { print; next }
              s != "" && NF == 6 { split(cpu[s " " $1 " " $2], c, " ");
                for (i = 3; i <= 6; i++) if ($i - c[i] > 1 || c[i] - $i > 1) { print "FAIL " s " pixel " $1 "," $2 ": " $0 " want " cpu[s " " $1 " " $2]; break } }' \
          "$out/draw.txt" "$out/gfxdraw.txt")
  if grep -q '^FAIL' <<<"$diff" || [ "$(grep -c '^ok' <<<"$diff")" -lt 16 ]; then
    bad "gfxdraw, $be ($adapter)"
    echo "$diff"
    cat "$out/gfxdraw.err"
  else
    ok "gfxdraw, $be ($adapter): pixels match the CPU, $(grep -c '^ok' <<<"$diff") checks, $(grep '^source compiles' "$out/gfxdraw.txt")"
  fi
}

# gfxchecks <name> <min> <backend>: tests/gpu/<name>.bi on a headless
# device, every check ok and at least <min> of them
gfxchecks() {
  local name=$1 min=$2 be=$3 exe=$out/$1
  case "$(uname -s)" in MINGW* | MSYS* | CYGWIN*) exe=$exe.exe ;; esac
  if [ ! -x "$exe" ]; then
    "$bic" build --no-lint -o "$exe" "tests/gpu/$name.bi" || { bad "tests/gpu/$name.bi does not build"; return; }
  fi
  BISMUTH_GFX=$be "$exe" 2>"$out/$name.err" | tr -d '\r' >"$out/$name.txt"
  if grep -q '^skip:' "$out/$name.txt"; then
    echo "skip  $name, $be: $(head -1 "$out/$name.txt")"
    return
  fi
  local adapter n
  adapter=$(tr -d '\r' <"$out/$name.err" | sed -n 's/^adapter: //p')
  n=$(grep -c '^ok' "$out/$name.txt")
  if grep -q '^FAIL' "$out/$name.txt" || [ "$n" -lt "$min" ]; then
    bad "$name, $be ($adapter)"
    cat "$out/$name.txt" "$out/$name.err"
  else
    ok "$name, $be ($adapter): $n checks"
  fi
}

# gfxmore <backend>: tests/gpu/gfxmore.bi (slice 3); gfxengine
# <backend>: tests/gpu/gfxengine.bi (what an engine renderer needs)
gfxmore() { gfxchecks gfxmore 23 "$1"; }
gfxengine() { gfxchecks gfxengine 97 "$1"; }
# hostmem <backend>: tests/gpu/hostmem.bi (buffers over host memory: two
# checks where the backend cannot import, fifteen where it can)
hostmem() { gfxchecks hostmem 2 "$1"; }
# gfxprovider: tests/gpu/gfxprovider.bi (Vulkan only: a fake driver named
# with gfx.provideVulkan in front of the loader, and gfx.openPixels)
gfxprovider() { gfxchecks gfxprovider 11 vulkan; }

# shadercache <backend>: with the precompiled DXBC ignored, the first run
# compiles HLSL and fills an empty shader cache; the second compiles none
shadercache() {
  local be=$1 exe=$out/gfxdraw.exe cache=$out/shader-cache-$1 n1 n2
  rm -rf "$cache"
  local run=(env BISMUTH_GFX="$be" BISMUTH_SHADER_BINARIES=0 BISMUTH_SHADER_CACHE="$cache" BISMUTH_TEST_SHADERS="$out/shaders" "$exe")
  "${run[@]}" 2>/dev/null | tr -d '\r' >"$out/cache1.txt"
  if grep -q '^skip:' "$out/cache1.txt"; then
    echo "skip  shader cache, $be: $(head -1 "$out/cache1.txt")"
    return
  fi
  n1=$(sed -n 's/^source compiles: //p' "$out/cache1.txt")
  n2=$("${run[@]}" 2>/dev/null | tr -d '\r' | sed -n 's/^source compiles: //p')
  if [ "${n1:-0}" -gt 0 ] && [ "$n2" = 0 ]; then
    ok "shader cache, $be: $n1 HLSL compiles, then none ($(ls "$cache" | wc -l) cached)"
  else
    bad "shader cache, $be: source compiles ${n1:-?} then ${n2:-?}, want some then 0"
  fi
}

case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN*)
    for be in vulkan d3d12 d3d11; do gfxdraw $be; gfxmore $be; gfxengine $be; hostmem $be; done
    gfxprovider
    # bic on Windows precompiles HLSL: packages carry DXBC and D3D loads it
    if [ -s "$out/shaders/colorVs.dxbc" ] && grep -q '^source compiles: 0$' "$out/gfxdraw.txt"; then
      ok "precompiled DXBC: bic shader wrote colorVs.dxbc and gfxdraw, d3d11 compiled no HLSL"
    else
      bad "precompiled DXBC: $(ls "$out/shaders" | tr '\n' ' '), $(grep '^source compiles' "$out/gfxdraw.txt")"
    fi
    for be in d3d12 d3d11; do shadercache $be; done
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
    if "$bic" build --no-lint -o "$out/text.exe" tests/gui/text_windows.bi; then
      got=$("$out/text.exe" | tr -d '\r')
      if [ "$got" = "$(tr -d '\r' < tests/gui/text_windows.out)" ]; then
        ok "tests/gui/text_windows.bi"
      else
        bad "tests/gui/text_windows.bi: output differs"
        diff <(tr -d '\r' < tests/gui/text_windows.out) <(echo "$got")
      fi
    else
      bad "tests/gui/text_windows.bi does not build"
    fi
    if "$bic" build --no-lint -o "$out/cursor.exe" tests/gui/cursor_windows.bi; then
      got=$("$out/cursor.exe" | tr -d '\r')
      if [ "$got" = "$(tr -d '\r' < tests/gui/cursor_windows.out)" ]; then
        ok "tests/gui/cursor_windows.bi"
      else
        bad "tests/gui/cursor_windows.bi: output differs"
        diff <(tr -d '\r' < tests/gui/cursor_windows.out) <(echo "$got")
      fi
    else
      bad "tests/gui/cursor_windows.bi does not build"
    fi
    if "$bic" build --no-lint -o "$out/wait.exe" tests/gui/wait_windows.bi; then
      got=$("$out/wait.exe" | tr -d '\r')
      if [ "$got" = "$(tr -d '\r' < tests/gui/wait_windows.out)" ]; then
        ok "tests/gui/wait_windows.bi"
      else
        bad "tests/gui/wait_windows.bi: output differs"
        diff <(tr -d '\r' < tests/gui/wait_windows.out) <(echo "$got")
      fi
    else
      bad "tests/gui/wait_windows.bi does not build"
    fi
    if "$bic" build --no-lint -o "$out/scale.exe" tests/gui/scale_windows.bi; then
      got=$("$out/scale.exe" 2>&1 | tr -d '\r')
      if [ "$got" = "$(tr -d '\r' < tests/gui/scale_windows.out)" ]; then
        ok "tests/gui/scale_windows.bi"
      else
        bad "tests/gui/scale_windows.bi: output differs"
        diff <(tr -d '\r' < tests/gui/scale_windows.out) <(echo "$got")
      fi
    else
      bad "tests/gui/scale_windows.bi does not build"
    fi
    if "$bic" build --no-lint -o "$out/display.exe" tests/gui/display_windows.bi; then
      got=$("$out/display.exe" 2>&1 | tr -d '\r')
      if [ "$got" = "$(tr -d '\r' < tests/gui/display_windows.out)" ]; then
        ok "tests/gui/display_windows.bi"
      else
        bad "tests/gui/display_windows.bi: output differs"
        diff <(tr -d '\r' < tests/gui/display_windows.out) <(echo "$got")
      fi
    else
      bad "tests/gui/display_windows.bi does not build"
    fi
    if "$bic" build --no-lint -o "$out/titlebar.exe" tests/gui/titlebar_windows.bi; then
      got=$("$out/titlebar.exe" 2>&1 | tr -d '\r')
      if [ "$got" = "$(tr -d '\r' < tests/gui/titlebar_windows.out)" ]; then
        ok "tests/gui/titlebar_windows.bi"
      else
        bad "tests/gui/titlebar_windows.bi: output differs"
        diff <(tr -d '\r' < tests/gui/titlebar_windows.out) <(echo "$got")
      fi
    else
      bad "tests/gui/titlebar_windows.bi does not build"
    fi
    if "$bic" build --no-lint -o "$out/clipboard.exe" tests/gui/clipboard_windows.bi; then
      got=$("$out/clipboard.exe" | tr -d '\r')
      if [ "$got" = "$(tr -d '\r' < tests/gui/clipboard_windows.out)" ]; then
        ok "tests/gui/clipboard_windows.bi"
      else
        bad "tests/gui/clipboard_windows.bi: output differs"
        diff <(tr -d '\r' < tests/gui/clipboard_windows.out) <(echo "$got")
      fi
    else
      bad "tests/gui/clipboard_windows.bi does not build"
    fi
    # SendInput and raw input need a desktop: from session 0, the logged-in one's
    if "$bic" build --no-lint -o "$out/pointer.exe" tests/gui/pointer_windows.bi; then
      psession=$(powershell -NoProfile -Command '(Get-Process -Id $PID).SessionId' | tr -d '\r')
      pdesktops=$(powershell -NoProfile -Command '@(Get-Process explorer -ErrorAction SilentlyContinue | Where-Object SessionId -gt 0).Count' | tr -d '\r')
      if [ "$psession" = 0 ] && [ "${pdesktops:-0}" = 0 ]; then
        echo "skip  tests/gui/pointer_windows.bi: session 0 and no one logged on"
      else
        prun=("$out/pointer.exe")
        [ "$psession" = 0 ] && prun=(powershell -NoProfile -ExecutionPolicy Bypass -File "$(cygpath -w tools/ci/run-desktop.ps1)" "$(cygpath -w "$out/pointer.exe")")
        got=$("${prun[@]}" | tr -d '\r')
        if [ "$got" = "$(tr -d '\r' < tests/gui/pointer_windows.out)" ]; then
          ok "tests/gui/pointer_windows.bi (raw input, in the desktop session)"
        else
          bad "tests/gui/pointer_windows.bi: output differs"
          diff <(tr -d '\r' < tests/gui/pointer_windows.out) <(echo "$got")
        fi
      fi
    else
      bad "tests/gui/pointer_windows.bi does not build"
    fi
    # UI Automation needs a desktop: from session 0, the logged-in one's
    if "$bic" build --no-lint -o "$out/access.exe" tests/gui/access_windows.bi; then
      ps=(powershell -NoProfile -ExecutionPolicy Bypass -File "$(cygpath -w tests/gui/access_windows.ps1)" -Program "$(cygpath -w "$out/access.exe")")
      asession=$(powershell -NoProfile -Command '(Get-Process -Id $PID).SessionId' | tr -d '\r')
      adesktops=$(powershell -NoProfile -Command '@(Get-Process explorer -ErrorAction SilentlyContinue | Where-Object SessionId -gt 0).Count' | tr -d '\r')
      if [ "$asession" = 0 ] && [ "${adesktops:-0}" = 0 ]; then
        echo "skip  tests/gui/access_windows.bi: session 0 and no one logged on"
      else
        if [ "$asession" = 0 ]; then
          # run-desktop.ps1 keeps its files beside the program, so the
          # client goes beside the test program, started by a .cmd there
          cp tests/gui/access_windows.ps1 "$out/"
          printf '@powershell -NoProfile -ExecutionPolicy Bypass -File "%%~dp0access_windows.ps1" -Program "%%~dp0access.exe"\r\n' >"$out/access-uia.cmd"
          ps=(powershell -NoProfile -ExecutionPolicy Bypass -File "$(cygpath -w tools/ci/run-desktop.ps1)" "$(cygpath -w "$out/access-uia.cmd")")
        fi
        got=$("${ps[@]}" | tr -d '\r')
        if [ "$got" = "$(tr -d '\r' < tests/gui/access_windows.out)" ]; then
          ok "tests/gui/access_windows.bi (UI Automation)"
        else
          bad "tests/gui/access_windows.bi: output differs"
          diff <(tr -d '\r' < tests/gui/access_windows.out) <(echo "$got")
        fi
      fi
    else
      bad "tests/gui/access_windows.bi does not build"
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
      frames "examples/window, Direct3D 12" "${run[@]}" --backend d3d12
      for ex in triangle sprites ui; do
        "$bic" build --no-lint -o "$out/$ex.exe" "examples/$ex/main.bi"
        exrun=("${run[@]:0:${#run[@]}-1}" "$(cygpath -w "$out/$ex.exe")")
        [ "${run[0]}" = "$out/window.exe" ] && exrun=("$out/$ex.exe")
        for be in vulkan d3d12 d3d11; do
          if [ $be = vulkan ] && [ ! -f "${SYSTEMROOT:-C:/Windows}/System32/vulkan-1.dll" ]; then continue; fi
          frames "examples/$ex, $be" "${exrun[@]}" --backend $be
          [ $ex = triangle ] && frames "examples/triangle, $be, 4x MSAA" "${exrun[@]}" --backend $be --samples 4
        done
      done
      "$bic" build --no-lint -o "$out/webview.exe" examples/webview/main.bi
      wvrun=("${run[@]:0:${#run[@]}-1}" "$(cygpath -w "$out/webview.exe")")
      [ "${run[0]}" = "$out/window.exe" ] && wvrun=("$out/webview.exe")
      webviewrun "examples/webview, WebView2" "${wvrun[@]}"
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
    for d in /usr/share/vulkan/icd.d /etc/vulkan/icd.d; do ls "$d"/*.json >/dev/null 2>&1 && vulkan=1; done
    [ -n "${VK_ICD_FILENAMES:-}${VK_DRIVER_FILES:-}" ] && vulkan=1
    "$bic" build --no-lint -o "$out/window" examples/window/main.bi
    if [ $vulkan = 1 ] && [ $native = 1 ]; then gfxdraw vulkan; gfxmore vulkan; gfxengine vulkan; hostmem vulkan; gfxprovider; fi
    if command -v xvfb-run >/dev/null && [ $vulkan = 1 ] && [ $native = 1 ]; then
      frames "examples/window, Vulkan under Xvfb (X11)" env BISMUTH_WINDOW=x11 xvfb-run -a "$out/window" --backend vulkan
      for ex in triangle sprites ui; do
        "$bic" build --no-lint -o "$out/$ex" "examples/$ex/main.bi"
        frames "examples/$ex, Vulkan under Xvfb (X11)" env BISMUTH_WINDOW=x11 xvfb-run -a "$out/$ex" --backend vulkan
      done
      frames "examples/triangle, Vulkan under Xvfb (X11), 4x MSAA" env BISMUTH_WINDOW=x11 xvfb-run -a "$out/triangle" --backend vulkan --samples 4
    else
      echo "skip  examples/window under Xvfb: needs xvfb-run and a Vulkan driver (mesa-vulkan-drivers)"
    fi
    if command -v xvfb-run >/dev/null && ldconfig -p 2>/dev/null | grep -q 'libwebkit2gtk-4.1.so.0'; then
      "$bic" build --no-lint -o "$out/webview" examples/webview/main.bi
      webviewrun "examples/webview, WebKitGTK under Xvfb" xvfb-run -a "$out/webview"
    else
      echo "skip  examples/webview under Xvfb: needs xvfb-run and WebKitGTK 4.1 (libwebkit2gtk-4.1-0)"
    fi
    if ! command -v xvfb-run >/dev/null || ! ldconfig -p 2>/dev/null | grep -q 'libXtst.so.6'; then
      echo "skip  tests/gui/text_x11.bi: needs xvfb-run and libXtst"
    elif ! "$bic" build --no-lint -o "$out/text" tests/gui/text_x11.bi; then
      bad "tests/gui/text_x11.bi does not build"
    elif BISMUTH_WINDOW=x11 xvfb-run -a -s "-screen 0 1024x768x24" "$out/text" >"$out/text.out" 2>&1 && cmp -s "$out/text.out" tests/gui/text_x11.out; then
      ok "tests/gui/text_x11.bi under Xvfb"
    else
      bad "tests/gui/text_x11.bi under Xvfb"
      diff tests/gui/text_x11.out "$out/text.out"
    fi
    if ! command -v xvfb-run >/dev/null || ! ldconfig -p 2>/dev/null | grep -q 'libXtst.so.6'; then
      echo "skip  tests/gui/im_x11.bi: needs xvfb-run and libXtst"
    elif ! "$bic" build --no-lint -o "$out/im" tests/gui/im_x11.bi; then
      bad "tests/gui/im_x11.bi does not build"
    else
      # dead keys and compose sequences with no input method, then through
      # an ibus-daemon (tools/ci/with-ibus.sh) when ibus is installed
      imlines='^(  Event|dead |Multi_key|ibus)'
      if BISMUTH_IM=none BISMUTH_WINDOW=x11 xvfb-run -a -s "-screen 0 1024x768x24" "$out/im" 2>&1 | grep -E "$imlines" >"$out/im.out" && cmp -s "$out/im.out" tests/gui/im_x11.out; then
        ok "tests/gui/im_x11.bi: compose sequences under Xvfb"
      else
        bad "tests/gui/im_x11.bi: compose sequences under Xvfb"
        diff tests/gui/im_x11.out "$out/im.out"
      fi
      if ! command -v ibus-daemon >/dev/null || ! command -v dbus-run-session >/dev/null; then
        echo "skip  tests/gui/im_x11.bi through IBus: needs ibus-daemon and dbus-run-session"
      elif BISMUTH_WINDOW=x11 xvfb-run -a -s "-screen 0 1024x768x24" dbus-run-session -- tools/ci/with-ibus.sh "$out/im" 2>/dev/null | grep -E "$imlines" >"$out/im-ibus.out" && cmp -s "$out/im-ibus.out" tests/gui/im_x11_ibus.out; then
        ok "tests/gui/im_x11.bi: an input method through IBus under Xvfb"
      else
        bad "tests/gui/im_x11.bi through IBus"
        diff tests/gui/im_x11_ibus.out "$out/im-ibus.out"
      fi
    fi
    if ! command -v xvfb-run >/dev/null; then
      echo "skip  tests/gui/cursor_x11.bi: needs xvfb-run"
    elif ! "$bic" build --no-lint -o "$out/cursor" tests/gui/cursor_x11.bi; then
      bad "tests/gui/cursor_x11.bi does not build"
    elif BISMUTH_WINDOW=x11 xvfb-run -a -s "-screen 0 1024x768x24" "$out/cursor" >"$out/cursor.out" 2>&1 && cmp -s "$out/cursor.out" tests/gui/cursor_x11.out; then
      ok "tests/gui/cursor_x11.bi under Xvfb"
    else
      bad "tests/gui/cursor_x11.bi under Xvfb"
      diff tests/gui/cursor_x11.out "$out/cursor.out"
    fi
    if ! command -v xvfb-run >/dev/null || ! ldconfig -p 2>/dev/null | grep -q 'libXtst.so.6'; then
      echo "skip  tests/gui/scale_x11.bi: needs xvfb-run and libXtst"
    elif ! "$bic" build --no-lint -o "$out/scale" tests/gui/scale_x11.bi; then
      bad "tests/gui/scale_x11.bi does not build"
    elif BISMUTH_WINDOW=x11 xvfb-run -a -s "-screen 0 1024x768x24" "$out/scale" >"$out/scale.out" 2>&1 && cmp -s "$out/scale.out" tests/gui/scale_x11.out; then
      ok "tests/gui/scale_x11.bi under Xvfb"
    else
      bad "tests/gui/scale_x11.bi under Xvfb"
      diff tests/gui/scale_x11.out "$out/scale.out"
    fi
    if ! command -v xvfb-run >/dev/null; then
      echo "skip  tests/gui/display_x11.bi: needs xvfb-run"
    elif ! "$bic" build --no-lint -o "$out/display" tests/gui/display_x11.bi; then
      bad "tests/gui/display_x11.bi does not build"
    elif BISMUTH_WINDOW=x11 xvfb-run -a -s "-screen 0 1024x768x24" "$out/display" >"$out/display.out" 2>&1 && cmp -s "$out/display.out" tests/gui/display_x11.out; then
      ok "tests/gui/display_x11.bi under Xvfb"
    else
      bad "tests/gui/display_x11.bi under Xvfb"
      diff tests/gui/display_x11.out "$out/display.out"
    fi
    if ! command -v xvfb-run >/dev/null; then
      echo "skip  tests/gui/titlebar_x11.bi: needs xvfb-run"
    elif ! "$bic" build --no-lint -o "$out/titlebar" tests/gui/titlebar_x11.bi; then
      bad "tests/gui/titlebar_x11.bi does not build"
    elif BISMUTH_WINDOW=x11 xvfb-run -a -s "-screen 0 1024x768x24" "$out/titlebar" >"$out/titlebar.out" 2>&1 && cmp -s "$out/titlebar.out" tests/gui/titlebar_x11.out; then
      ok "tests/gui/titlebar_x11.bi under Xvfb"
    else
      bad "tests/gui/titlebar_x11.bi under Xvfb"
      diff tests/gui/titlebar_x11.out "$out/titlebar.out"
    fi
    if ! command -v xvfb-run >/dev/null; then
      echo "skip  tests/gui/titlebar_cursor_x11.bi: needs xvfb-run"
    elif ! "$bic" build --no-lint -o "$out/titlebar_cursor" tests/gui/titlebar_cursor_x11.bi; then
      bad "tests/gui/titlebar_cursor_x11.bi does not build"
    elif BISMUTH_WINDOW=x11 xvfb-run -a -s "-screen 0 1024x768x24" "$out/titlebar_cursor" >"$out/titlebar_cursor.out" 2>&1 && cmp -s "$out/titlebar_cursor.out" tests/gui/titlebar_cursor_x11.out; then
      ok "tests/gui/titlebar_cursor_x11.bi under Xvfb"
    else
      bad "tests/gui/titlebar_cursor_x11.bi under Xvfb"
      diff tests/gui/titlebar_cursor_x11.out "$out/titlebar_cursor.out"
    fi
    if ! command -v xvfb-run >/dev/null || ! ldconfig -p 2>/dev/null | grep -q 'libX11.so.6'; then
      echo "skip  tests/gui/wm_x11.bi: needs xvfb-run and libX11"
    elif ! "$bic" build --no-lint -o "$out/wm" tests/gui/wm_x11.bi; then
      bad "tests/gui/wm_x11.bi does not build"
    elif BISMUTH_WINDOW=x11 xvfb-run -a -s "-screen 0 1024x768x24" "$out/wm" >"$out/wm.out" 2>&1 && cmp -s "$out/wm.out" tests/gui/wm_x11.out; then
      ok "tests/gui/wm_x11.bi under Xvfb"
    else
      bad "tests/gui/wm_x11.bi under Xvfb"
      diff tests/gui/wm_x11.out "$out/wm.out"
    fi
    if ! command -v xvfb-run >/dev/null || ! ldconfig -p 2>/dev/null | grep -q 'libXtst.so.6'; then
      echo "skip  tests/gui/pointer_x11.bi: needs xvfb-run and libXtst"
    elif ! "$bic" build --no-lint -o "$out/pointer" tests/gui/pointer_x11.bi; then
      bad "tests/gui/pointer_x11.bi does not build"
    elif BISMUTH_WINDOW=x11 xvfb-run -a -s "-screen 0 1024x768x24" "$out/pointer" >"$out/pointer.out" 2>&1 && cmp -s "$out/pointer.out" tests/gui/pointer_x11.out; then
      ok "tests/gui/pointer_x11.bi under Xvfb"
    else
      bad "tests/gui/pointer_x11.bi under Xvfb"
      diff tests/gui/pointer_x11.out "$out/pointer.out"
    fi
    if ! command -v xvfb-run >/dev/null; then
      echo "skip  tests/gui/clipboard_x11.bi: needs xvfb-run"
    elif ! "$bic" build --no-lint -o "$out/clipboard" tests/gui/clipboard_x11.bi; then
      bad "tests/gui/clipboard_x11.bi does not build"
    elif BISMUTH_WINDOW=x11 xvfb-run -a "$out/clipboard" >"$out/clipboard.out" 2>&1 && cmp -s "$out/clipboard.out" tests/gui/clipboard_x11.out; then
      ok "tests/gui/clipboard_x11.bi under Xvfb"
    else
      bad "tests/gui/clipboard_x11.bi under Xvfb"
      diff tests/gui/clipboard_x11.out "$out/clipboard.out"
    fi
    if ! command -v xvfb-run >/dev/null || ! command -v dbus-run-session >/dev/null; then
      echo "skip  tests/gui/access_linux.bi: needs xvfb-run and dbus-run-session"
    elif ! "$bic" build --no-lint -o "$out/access" tests/gui/access_linux.bi; then
      bad "tests/gui/access_linux.bi does not build"
    elif BISMUTH_WINDOW=x11 xvfb-run -a dbus-run-session -- "$out/access" 2>/dev/null | grep -v '^dbus-daemon\[' >"$out/access.out" && cmp -s "$out/access.out" tests/gui/access_linux.out; then
      ok "tests/gui/access_linux.bi (AT-SPI over D-Bus) under Xvfb"
    else
      bad "tests/gui/access_linux.bi under Xvfb"
      diff tests/gui/access_linux.out "$out/access.out"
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
      sc=tests/gui/scale_wayland
      if ! "$bic" build --no-lint -o "$out/scale-wl" "$sc.bi"; then
        bad "$sc.bi does not build"
      else
        for decor in 1 0; do
          if BISMUTH_LIBDECOR=$decor $weston --backend=headless --scale=2 -- "$out/scale-wl" >"$out/scale-wl.out" 2>/dev/null && cmp -s "$out/scale-wl.out" "$sc.out"; then
            ok "$sc.bi (weston --scale=2, libdecor $decor)"
          else
            bad "$sc.bi (weston --scale=2, libdecor $decor)"
            diff "$sc.out" "$out/scale-wl.out"
          fi
        done
      fi
      dp=tests/gui/display_wayland
      if ! "$bic" build --no-lint -o "$out/display-wl" "$dp.bi"; then
        bad "$dp.bi does not build"
      else
        for decor in 1 0; do
          if BISMUTH_LIBDECOR=$decor $weston --backend=headless -- "$out/display-wl" >"$out/display-wl.out" 2>/dev/null && cmp -s "$out/display-wl.out" "$dp.out"; then
            ok "$dp.bi (libdecor $decor)"
          else
            bad "$dp.bi (libdecor $decor)"
            diff "$dp.out" "$out/display-wl.out"
          fi
        done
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
      pt=tests/gui/pointer_wayland
      if ! command -v xvfb-run >/dev/null || ! ldconfig -p 2>/dev/null | grep -q 'libXtst.so.6'; then
        echo "skip  $pt.bi: needs xvfb-run and libXtst (to drive weston's X11 backend)"
      elif ! "$bic" build --no-lint -o "$out/pointer-wl" "$pt.bi"; then
        bad "$pt.bi does not build"
      else
        for decor in 1 0; do
          rm -f "$out/pointer-wl.out"
          BISMUTH_LIBDECOR=$decor xvfb-run -a -s "-screen 0 1024x768x24" \
            $weston --backend=x11 --renderer=pixman --shell=kiosk --width=640 --height=480 -- \
            sh -c "'$out/pointer-wl' >'$out/pointer-wl.out'" >"$out/log" 2>&1
          rc=$?
          if [ $rc = 77 ] || grep -q 'did not start' "$out/log"; then
            echo "skip  $pt.bi: weston's X11 backend does not start here"
            break
          elif [ $rc = 0 ] && cmp -s "$out/pointer-wl.out" "$pt.out"; then
            ok "$pt.bi (libdecor $decor)"
          else
            bad "$pt.bi (libdecor $decor): exit $rc, output differs"
            diff "$pt.out" "$out/pointer-wl.out"
            cat "$out/log"
          fi
        done
      fi
      cb=tests/gui/clipboard_wayland
      if ! command -v xvfb-run >/dev/null; then
        echo "skip  $cb.bi: needs xvfb-run (for weston's X11 backend, which has a seat)"
      elif ! "$bic" build --no-lint -o "$out/clipboard-wl" "$cb.bi"; then
        bad "$cb.bi does not build"
      else
        rm -f "$out/clipboard-wl.out"
        xvfb-run -a -s "-screen 0 1024x768x24" \
          $weston --backend=x11 --renderer=pixman --shell=kiosk --width=640 --height=480 -- \
          sh -c "'$out/clipboard-wl' >'$out/clipboard-wl.out'" >"$out/log" 2>&1
        rc=$?
        if [ $rc = 77 ] || grep -q 'did not start' "$out/log"; then
          echo "skip  $cb.bi: weston's X11 backend does not start here"
        elif [ $rc = 0 ] && cmp -s "$out/clipboard-wl.out" "$cb.out"; then
          ok "$cb.bi"
        else
          bad "$cb.bi: exit $rc, output differs"
          diff "$cb.out" "$out/clipboard-wl.out"
          cat "$out/log"
        fi
      fi
    fi
    ;;
  Darwin)
    gfxdraw metal
    gfxmore metal
    gfxengine metal
    hostmem metal
    "$bic" build --no-lint -o "$out/window" examples/window/main.bi
    frames "examples/window, Metal" "$out/window" --backend metal
    for ex in triangle sprites ui; do
      "$bic" build --no-lint -o "$out/$ex" "examples/$ex/main.bi"
      frames "examples/$ex, Metal" "$out/$ex" --backend metal
    done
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
