// X11: the clipboard through the X server. The test's window sets the
// CLIPBOARD selection, a second process (this program again, with "read")
// reads it, so the window must answer its SelectionRequest; then a third
// ("serve") takes the selection with text of its own, which this window
// must read back through ConvertSelection and SelectionNotify, after its
// SelectionClear. std.ui bound to the window copies through it too. Needs
// an X server: tools/ci/check-gui.sh runs it under Xvfb (xvfb-run -a
// ./clipboard_x11). Output in clipboard_x11.out.
import std.window;
import std.os;
import std.os.process;
import std.ui;

const TEXT = "héllo, clipboard ✓ \{braces\} 世界\nline two";
const SERVED = "from the other process";

fn openWindow(str title) : window.Window {
    let w = window.open({ title: title, width: 64, height: 64 }).expect("open");
    for e in w {}
    w
}

// pump answers the window's events (selection requests) for ms milliseconds.
fn pump(window.Window w, int ms) {
    let end = core.nowNanos() + ms * 1000000;
    while core.nowNanos() < end {
        for e in w {}
        sleep(5.ms);
    }
}

fn main() : void ! process.ProcessError {
    let args = os.args();
    let mode = args.len() > 1 ? args[1] : "";
    if mode == "read" {
        let w = openWindow("reader");
        print(w.clipboard() ?? "<none>");
        w.close();
        return;
    }
    if mode == "serve" {
        let w = openWindow("server");
        w.setClipboard(SERVED);
        print("set");
        unsafe { core.flushStdout(); }
        pump(w, 3000);
        w.close();
        return;
    }

    var w = openWindow("clipboard");
    print("before: {w.clipboard() ?? "<none>"}");
    w.setClipboard(TEXT);
    print("own: {(w.clipboard() ?? "") == TEXT}");

    // another client reads it while this window pumps its events
    let reader = process.start([args[0], "read"], { stdout: .pipe })?;
    var n = 0;
    while (reader.tryWait()?) == null && n < 400 {
        pump(w, 10);
        n += 1;
    }
    let got = (reader.readStdoutText()?).trimEnd();
    print("read by another client: {got == TEXT}");
    if got != TEXT { print("  got {got:?}"); }

    // std.ui bound to the window copies through it
    let gui = ui.new();
    gui.bindWindow(w);
    gui.setClipboard("through std.ui");
    print("std.ui: {w.clipboard() ?? "<none>"}, {gui.clipboard()}");

    // another client takes the selection: this window reads it from there
    let server = process.start([args[0], "serve"], { stdout: .pipe })?;
    if !server.pollStdout(5000)? { print("the server did not start"); }
    var line = List<u8>();
    server.readStdout(ref line, 16)?;
    let other = w.clipboard();
    print("read from another client: {other ?? "<none>"}");
    server.wait()?;
    print("after its owner left: {w.clipboard() ?? "<none>"}");
    w.close();
}
