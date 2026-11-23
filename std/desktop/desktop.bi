// desktop: the shell services a desktop app needs beside its window
// (what Tauri's plugins give a Tauri app), in submodules:
//
//   std.desktop.dialog       file and folder pickers, message boxes
//   std.desktop.single       one instance per user: a second launch hands its
//                            arguments to the first and exits
//   std.desktop.windowstate  a window's size, position and maximized state,
//                            saved and restored (Tauri's .window-state.json)
//   std.desktop.opener       URLs and files in their default applications
//   std.desktop.updater      Tauri updater manifests: check, download, verify
//                            (minisign), install, restart
//
// This file has what they share: the app's config folder, this program's
// executable and working folder, and the platform names Tauri uses.
// The OS halves are desktop_linux.bi, desktop_darwin.bi, desktop_unix.bi
// and desktop_windows.bi.

import std.os;

// validAppId reports whether id can name an app's files, socket, pipe and
// mutex: 1 to 128 ASCII letters, digits, '.', '-' and '_', not starting
// with '.' or '-' ("dev.phosphorus.sulfur", the bundle identifier).
fn validAppId(view str id) : bool {
    if id.isEmpty() || id.len() > 128 { return false; }
    for i in 0..id.len() {
        let c = id.byteAt(i);
        let ok = (c >= 97 && c <= 122) || (c >= 65 && c <= 90) || (c >= 48 && c <= 57) || c == 95 || ((c == 46 || c == 45) && i > 0);
        if !ok { return false; }
    }
    true
}

// configBase is the folder apps keep their settings under:
// $XDG_CONFIG_HOME or ~/.config on Linux, %APPDATA% on Windows,
// ~/Library/Application Support on macOS.
fn configBase() : str { sysConfigBase() }

// configDir is appId's own settings folder under configBase (not
// created), as Tauri's app_config_dir is.
fn configDir(view str appId) : str { "{configBase()}{SEP}{appId}" }

// exePath is this program's executable, as an absolute path ("" when the
// OS does not say). Inside an AppImage it is the file inside the mounted
// image; $APPIMAGE names the image itself.
fn exePath() : str { sysExePath() }

// currentDir is the working folder ("" when it cannot be read).
fn currentDir() : str { sysCurrentDir() }

// tauriOs is the OS as Tauri's updater names it: "linux", "windows" or
// "darwin".
fn tauriOs() : str { os.OS == "macos" ? "darwin" : os.OS }

// tauriArch is the CPU as Tauri's updater names it: "x86_64" or "aarch64".
fn tauriArch() : str { os.ARCH }

// parentDir is the folder holding path ("" for a bare name); both / and,
// on Windows, \ separate.
fn parentDir(view str path) : str {
    var i = path.len() - 1;
    while i >= 0 {
        let c = path.byteAt(i);
        if c == 47 || (os.IS_WINDOWS && c == 92) {
            return i == 0 ? path.sub(0, 1) : path.sub(0, i);
        }
        i -= 1;
    }
    ""
}

// baseName is the last part of path.
fn baseName(view str path) : str {
    var i = path.len() - 1;
    while i >= 0 {
        let c = path.byteAt(i);
        if c == 47 || (os.IS_WINDOWS && c == 92) { return path.sub(i + 1, path.len()); }
        i -= 1;
    }
    path
}

// findProgram looks name up in PATH, as a shell would: its full path, or
// null.
fn findProgram(view str name) : str? {
    let path = os.env("PATH") ?? "";
    let sep = os.IS_WINDOWS ? ";" : ":";
    for d in path.split(sep) {
        if d.isEmpty() { continue; }
        let p = "{d}{SEP}{name}";
        if sysIsFile(p) { return p; }
        if os.IS_WINDOWS && sysIsFile("{p}.exe") { return "{p}.exe"; }
    }
    null
}
