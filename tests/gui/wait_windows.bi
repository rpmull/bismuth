// Windows: w.waitEvents rests until a message arrives for the thread
// (MsgWaitForMultipleObjectsEx), not for the whole timeout, and returns at
// once while events are waiting to be read. Run by tools/ci/check-gui.sh;
// output in wait_windows.out. (bic warns about the Win32 name below: it is
// the C name.)
import std.window;
import std.time;

@link("user32") extern c fn PostMessageW(*u8 hwnd, u32 msg, u64 wp, i64 lp) : i32;

fn main() unsafe {
    let w = window.open({ title: "bismuth wait", width: 300, height: 200 }).expect("open");
    for e in w {}
    // a message posted to the window ends a 5-second wait early
    PostMessageW(w.native().window, 0x0400, 0, 0);
    let t0 = time.now();
    w.waitEvents(5.s);
    print("posted message wakes the wait: {t0.elapsed().secs() < 2.0}");
    // a resize queues a Resize event: nothing to wait for
    w.setSize(320, 220);
    var queued = false;
    let t1 = time.now();
    w.waitEvents(5.s);
    for e in w { queued = true; }
    print("events arrive: {queued && t1.elapsed().secs() < 2.0}");
    w.close();
}
