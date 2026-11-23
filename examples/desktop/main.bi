// A desktop shell around a web view with std.desktop's services: one
// instance (a second launch hands its arguments to this one, which comes
// to the front), the window's place saved and restored, the native file
// and folder pickers and message boxes, and links opened in the browser.
// Not run in CI (the dialogs wait for a person).
//
//   bic run main.bi                  # the window; launch it again to see single
//   bic run main.bi --no-window      # the dialogs one after another, no web view
//   bic run main.bi --check-update URL KEY VERSION   # ask a Tauri updater endpoint
//
// Each button posts a message; the host answers through w.eval. The
// dialogs are parented to the window (Options.parent, the message boxes'
// last argument): sheets on macOS, owned by its HWND on Windows,
// attached to it on X11.

import std.desktop.dialog;
import std.desktop.opener;
import std.desktop.single;
import std.desktop.updater;
import std.desktop.windowstate;
import std.encoding.json;
import std.os;
import std.webview;

const APP_ID = "dev.bismuth.desktop-example";

const PAGE = r"<!doctype html>
<html>
<head>
<meta charset='utf-8'>
<title>bismuth: desktop</title>
<style>
  body { font: 15px system-ui, sans-serif; margin: 0; padding: 16px 20px; background: #1e1e1e; color: #ddd; }
  button { margin: 4px 6px 4px 0; padding: 6px 12px; }
  #log { white-space: pre-wrap; font: 13px ui-monospace, monospace; color: #9c9; }
</style>
</head>
<body>
<h3>std.desktop</h3>
<div>
  <button data-m='open'>Open files</button>
  <button data-m='folder'>Open folder</button>
  <button data-m='save'>Save as</button>
  <button data-m='message'>Message</button>
  <button data-m='confirm'>Confirm</button>
  <button data-m='ask'>Ask</button>
  <button data-m='link'>Open a link</button>
  <button data-m='bad-link'>Open a file: URL (refused)</button>
</div>
<div id='log'></div>
<script>
  window.log = (s) => { document.getElementById('log').textContent += s + '\n'; };
  document.querySelectorAll('button').forEach((b) => b.addEventListener('click', () => window.ipc.postMessage(b.dataset.m)));
</script>
</body>
</html>";

fn report(webview.Window w, str text) { w.eval("log({json.stringify(json.Value.Str(text))})"); }

// act runs one button's dialog over parent (none: the active window)
// and says what came back.
fn act(str what, webview.Window? parent) : str {
    match run(what, parent) {
        Ok(s) => s,
        Err(e) => "dialog error: {e}",
    }
}

fn run(str what, webview.Window? parent) : str ! dialog.DialogError {
    match what {
        "open" => "opened {dialog.openFile({ title: "Open files", multiple: true, filters: [{ name: "Text", extensions: ["txt", "md"] }, { name: "All files", extensions: ["*"] }], parent: parent })?}",
        "folder" => "folder {dialog.openFolder({ title: "Pick a folder", parent: parent })?}",
        "save" => "save to {dialog.saveFile({ title: "Save as", fileName: "notes.txt", parent: parent })? ?? "(cancelled)"}",
        "message" => {
            dialog.message("Hello", "A message from std.desktop.dialog.", .Info, parent)?;
            "message shown"
        },
        "confirm" => "confirm: {dialog.confirm("Delete", "Delete nothing at all?", .Warning, parent)?}",
        "ask" => "ask: {dialog.ask("Question", "Is this a question?", .Info, parent)?}",
        _ => "",
    }
}

fn link(str what) : str {
    let url = what == "link" ? "https://git.philab.io/ryan/bismuth" : "file:///etc/passwd";
    match opener.openUrl(url) {
        Ok => "opened {url}",
        Err(e) => "not opened: {e}",
    }
}

fn noWindow() {
    for w in ["open", "folder", "save", "message", "confirm", "ask"] { print(act(w, null)); }
}

fn checkUpdate(str url, str key, str version) {
    match await updater.check({ endpoints: [url], pubkey: key, currentVersion: version }) {
        Ok(u) => print(u == null ? "up to date" : "update {u.version} for {u.target}: {u.url}"),
        Err(e) => print("update check failed: {e}"),
    }
}

fn main() {
    let args = os.args();
    if args.len() > 1 && args[1] == "--no-window" { return noWindow(); }
    if args.len() > 4 && args[1] == "--check-update" { return checkUpdate(args[2], args[3], args[4]); }

    let inst = match single.acquire(APP_ID) {
        Ok(i) => i,
        Err(e) => {
            eprint("single instance: {e}");
            os.exit(1);
        },
    };
    let primary = match inst {
        Secondary => {
            print("handed {args} to the running instance");
            os.exit(0);
        },
        Primary(p) => p,
    };
    let app = match webview.app() {
        Ok(a) => a,
        Err(e) => {
            eprint("no web view: {e}");
            os.exit(3);
        },
    };
    primary.forward(app.proxy());
    let w = match app.open({ title: "std.desktop", html: PAGE, visible: false, minWidth: 480, minHeight: 320 }) {
        Ok(w) => w,
        Err(e) => {
            eprint("{e}");
            os.exit(1);
        },
    };
    var place = windowstate.track(w, APP_ID);
    w.show();
    app.run(e => {
        ref place.handle(e);
        match e {
            Message(w, text) => {
                let out = text == "link" || text == "bad-link" ? link(text) : act(text, w);
                if !out.isEmpty() { report(w, out); }
            },
            User(data) => {
                let m = single.decode(data);
                if m != null {
                    w.show();
                    w.focus();
                    report(w, "launched again in {m.cwd} with {m.args}");
                }
            },
            CloseRequested(w) => w.destroy(),
            _ => {},
        }
    });
    primary.release();
}
