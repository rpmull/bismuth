// opener: URLs in the default browser (or mail program), and files and
// folders in their default applications, as Tauri's opener plugin does:
// xdg-open (else gio open) on Linux, open on macOS, ShellExecuteW on
// Windows.
//
//     opener.openUrl("https://example.com/")?;      // http, https and mailto only
//     opener.openUrl(link, ["http", "https", "ssh"])?;   // others allowed by name
//     opener.openPath(fs.joinPath(dir, "report.pdf"))?;
//     opener.reveal(saved)?;                         // its folder, with it selected
//
// openUrl only opens the schemes it is given (http, https and mailto by
// default): a URL from a page or a file is never handed to the OS as a
// path, a file:// URL or a scheme that runs something (javascript:,
// ms-settings:, a custom handler), unless the caller names that scheme.
// The calls return once the program is started; they do not wait for it.

import std.io.fs;
import std.os;
import std.os.process;
import std.desktop;

enum OpenError {
    NotAllowed(str url),        // the URL's scheme is not one allowed, or it is malformed
    NotFound(str path),         // openPath and reveal: nothing there
    Failed(str why),            // no opener program, or it failed to start
}

// schemeOf is a URL's scheme in lowercase (RFC 3986: a letter, then
// letters, digits, '+', '-' or '.', before ':'), or null.
fn schemeOf(view str url) : str? {
    let colon = url.find(":");
    if colon == null || colon == 0 { return null; }
    for i in 0..colon {
        let c = url.byteAt(i);
        let alpha = (c >= 97 && c <= 122) || (c >= 65 && c <= 90);
        if i == 0 && !alpha { return null; }
        if !alpha && !(c >= 48 && c <= 57) && c != 43 && c != 45 && c != 46 { return null; }
    }
    url.sub(0, colon).toLower()
}

// urlAllowed reports whether openUrl would open url with these schemes
// allowed: its scheme is one of them (case does not matter), and it has
// no control characters, spaces or quotes. An http or https URL must also
// name a host ("http://" followed by something other than '/').
fn urlAllowed(view str url, view List<str> schemes) : bool {
    if url.len() > 32768 { return false; }
    for i in 0..url.len() {
        let c = url.byteAt(i);
        if c <= 32 || c == 127 || c == 34 { return false; }
    }
    let s = schemeOf(url);
    if s == null { return false; }
    var listed = false;
    for a in schemes {
        if a.toLower() == s { listed = true; }
    }
    if !listed { return false; }
    if s == "http" || s == "https" {
        let rest = url.sub(s.len() + 1, url.len());
        if !rest.startsWith("//") || rest.len() < 3 || rest.byteAt(2) == 47 { return false; }
    }
    true
}

// openUrl opens url in the program the user chose for its scheme (the
// default browser for http and https), when its scheme is one of schemes.
fn openUrl(str url, List<str> schemes = ["http", "https", "mailto"]) : void ! OpenError {
    if !urlAllowed(url, schemes) { return OpenError.NotAllowed(url); }
    sysOpen(url, false)
}

// openPath opens a file in its default application, or a folder in the
// file manager.
fn openPath(str path) : void ! OpenError {
    if path.isEmpty() || !fs.exists(path) { return OpenError.NotFound(path); }
    sysOpen(absolute(path), true)
}

// reveal shows path's folder in the file manager with path selected
// (Explorer, Finder, or a file manager that implements
// org.freedesktop.FileManager1; else just the folder).
fn reveal(str path) : void ! OpenError {
    if path.isEmpty() || !fs.exists(path) { return OpenError.NotFound(path); }
    sysReveal(absolute(path))
}

fn absolute(view str path) : str {
    if path.startsWith("/") || (os.IS_WINDOWS && (path.startsWith("\\") || (path.len() > 1 && path.byteAt(1) == 58))) { return path; }
    fs.realPath(path).or("{os.currentDir().or(".")}{desktop.SEP}{path}")
}

// launch starts argv with no window of its own and nothing inherited,
// and reaps it in the background.
fn launch(List<str> argv) : void ! OpenError {
    match process.start(argv, { stdin: .discard, stdout: .discard, stderr: .discard, newSession: true, creationFlags: process.CREATE_NO_WINDOW }) {
        Ok(c) => {
            let t = spawn reap(c);
            t.detach();
        },
        Err(e) => { return OpenError.Failed("{argv[0]}: {e}"); },
    }
}

async fn reap(process.Child c) {
    let r = c.wait();
}
