// Windows: the clipboard (CF_UNICODETEXT) round trip through the OS, with
// text outside the code page and line ends (CRLF on the clipboard, LF
// back). Run by tools/ci/check-gui.sh; output in clipboard_windows.out.
import std.window;
import std.ui;

fn main() {
    let w = window.open({ title: "bismuth clipboard", width: 64, height: 64 }).expect("open");
    for e in w {}
    let text = "héllo, clipboard ✓ \{braces\} 世界 😀\nline two";
    w.setClipboard(text);
    let got = w.clipboard() ?? "<none>";
    print("round trip: {got == text}");
    if got != text { print("  got {got:?}"); }
    w.setClipboard("");
    print("empty: {(w.clipboard() ?? "<none>"):?}");
    let gui = ui.new();
    gui.bindWindow(w);
    gui.setClipboard("through std.ui");
    print("std.ui: {w.clipboard() ?? "<none>"}");
    w.close();
}
