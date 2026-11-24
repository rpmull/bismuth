// Wayland: the clipboard through the compositor. The test's window sets
// the selection (a wl_data_source, with the serial of its keyboard focus),
// and a second process (this program again, with "read") opens a window,
// which takes the focus and so the selection's wl_data_offer, and reads it
// through a pipe while this window serves the source's send events.
// Headless compositors have no seat, so tools/ci/check-gui.sh runs this in
// weston's X11 backend nested in Xvfb under the kiosk shell. Output in
// clipboard_wayland.out.
import std.window;
import std.os;
import std.os.process;

const TEXT = "héllo, clipboard ✓ \{braces\} 世界";

fn pump(window.Window w, int ms) {
    let end = core.nowNanos() + ms * 1000000;
    while core.nowNanos() < end {
        for e in w {}
        sleep(5.ms);
    }
}

fn main() : void ! process.ProcessError {
    let args = os.args();
    if args.len() > 1 && args[1] == "read" {
        let w = window.open({ title: "reader", width: 64, height: 64 }).expect("open");
        pump(w, 500);
        print(w.clipboard() ?? "<none>");
        w.close();
        return;
    }
    let w = window.open({ title: "clip", width: 64, height: 64 }).expect("open");
    pump(w, 500);
    w.setClipboard(TEXT);
    pump(w, 200);
    print("own: {(w.clipboard() ?? "") == TEXT}");
    let reader = process.start([args[0], "read"], { stdout: .pipe })?;
    var n = 0;
    while (reader.tryWait()?) == null && n < 400 {
        pump(w, 10);
        n += 1;
    }
    print("read by another client: {(reader.readStdoutText()?).trimEnd()}");
    w.close();
}
