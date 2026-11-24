// window on Windows: the clipboard as CF_UNICODETEXT. Line ends become
// CRLF on the clipboard, as Windows programs expect, and LF again when
// read back.

@link("user32") extern c fn OpenClipboard(*u8 hwnd) : i32;
@link("user32") extern c fn CloseClipboard() : i32;
@link("user32") extern c fn EmptyClipboard() : i32;
@link("user32") extern c fn SetClipboardData(u32 format, *u8 mem) : *u8;
@link("user32") extern c fn GetClipboardData(u32 format) : *u8;
@link("kernel32") extern c fn GlobalAlloc(u32 flags, u64 bytes) : *u8;
@link("kernel32") extern c fn GlobalFree(*u8 mem) : *u8;
@link("kernel32") extern c fn GlobalLock(*u8 mem) : *u8;
@link("kernel32") extern c fn GlobalUnlock(*u8 mem) : i32;
@link("kernel32") extern c fn Sleep(u32 ms);
@link("kernel32") @cname("WideCharToMultiByte") extern c fn winWideToUtf8(u32 cp, u32 flags, *u16 src, i32 n, *u8 dst, i32 cap, *u8 deflt, *i32 used) : i32;

const CF_UNICODETEXT = 13;
const GMEM_MOVEABLE = 2;

// openClipboard opens the clipboard for the window, trying for a while
// when another program has it open.
fn openClipboard(*State s) : bool unsafe {
    var tries = 0;
    while tries < 20 {
        if OpenClipboard(s[0].sys.hwnd) != 0 { return true; }
        Sleep(5);
        tries += 1;
    }
    false
}

fn sysSetClipboard(*State s, str text) unsafe {
    let crlf = text.replace("\r\n", "\n").replace("\n", "\r\n");
    let w = utf16z(crlf);
    var n = 0;
    while w[n] != 0 { n += 1; }
    let h = GlobalAlloc(u32(GMEM_MOVEABLE), u64((n + 1) * 2));
    if mem.isNull(h) {
        free(mem.cast<u8>(w));
        return;
    }
    let dst = GlobalLock(h);
    memcpy(dst, mem.cast<u8>(w), (n + 1) * 2);
    GlobalUnlock(h);
    free(mem.cast<u8>(w));
    if !openClipboard(s) {
        GlobalFree(h);
        return;
    }
    EmptyClipboard();
    // the clipboard owns the memory once SetClipboardData takes it
    if mem.isNull(SetClipboardData(u32(CF_UNICODETEXT), h)) { GlobalFree(h); }
    CloseClipboard();
}

fn sysClipboard(*State s) : str? unsafe {
    if !openClipboard(s) { return null; }
    let h = GetClipboardData(u32(CF_UNICODETEXT));
    if mem.isNull(h) {
        CloseClipboard();
        return null;
    }
    let w = mem.cast<u16>(GlobalLock(h));
    if mem.isNull(mem.cast<u8>(w)) {
        CloseClipboard();
        return null;
    }
    var n = 0;
    while w[n] != 0 { n += 1; }
    var text = "";
    if n > 0 {
        let k = int(winWideToUtf8(65001, 0, w, i32.wrap(n), mem.null<u8>(), 0, mem.null<u8>(), mem.null<i32>()));
        let tmp = calloc(k + 1, 1);
        winWideToUtf8(65001, 0, w, i32.wrap(n), tmp, i32.wrap(k), mem.null<u8>(), mem.null<i32>());
        text = core.strFromBytes(tmp, k);
        free(tmp);
    }
    GlobalUnlock(h);
    CloseClipboard();
    text.replace("\r\n", "\n")
}
