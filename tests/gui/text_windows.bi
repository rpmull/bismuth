// Windows: Text from WM_CHAR (surrogate pairs joined, control characters
// left to the keys), only with text input on; the window has an IME
// context only then; keys the IME takes (VK_PROCESSKEY) are no KeyDown.
// Run by tools/ci/check-gui.sh; output in text_windows.out. (bic warns
// about the Win32 names below: they are the C names.)
import std.window;
import std.interop.dl;

@link("user32") extern c fn PostMessageW(*u8 hwnd, u32 msg, u64 wp, i64 lp) : i32;

fn pump(window.Window w) {
    var n = 0;
    while n < 20 {
        for e in w {
            match e {
                Text(t) => print("{e}"),
                Preedit(t, c) => print("{e}"),
                KeyDown(k, r) => print("{e}"),
                _ => {},
            }
        }
        n += 1;
    }
}

fn hasImeContext(*u8 h) : bool unsafe {
    let imm = dl.open("imm32.dll") ?? panic("no imm32.dll");
    let get = core.bitcast<extern c fn(*u8) : *u8>(imm.sym("ImmGetContext"));
    let release = core.bitcast<extern c fn(*u8, *u8) : i32>(imm.sym("ImmReleaseContext"));
    let c = get(h);
    if mem.isNull(c) { return false; }
    release(h, c);
    true
}

fn main() unsafe {
    let w = window.open({ title: "bismuth text", width: 300, height: 200 }).expect("open");
    pump(w);
    let h = w.native().window;
    print("IME context with text input off: {hasImeContext(h)}");
    PostMessageW(h, 258, 97, 1);                // WM_CHAR 'a': text input is off
    pump(w);
    w.textInput(true);
    print("IME context with text input on: {hasImeContext(h)}");
    PostMessageW(h, 258, 104, 1);               // h
    PostMessageW(h, 258, 233, 1);               // é
    PostMessageW(h, 258, 55357, 1);             // U+1F600 as a surrogate pair
    PostMessageW(h, 258, 56832, 1);
    PostMessageW(h, 258, 13, 1);                // Enter: a key, not text
    PostMessageW(h, 258, 8, 1);                 // Backspace
    PostMessageW(h, 258, 19990, 1);             // 世
    PostMessageW(h, 256, 229, 1 | (30 << 16));  // WM_KEYDOWN VK_PROCESSKEY: the IME's
    PostMessageW(h, 256, 65, 1 | (30 << 16));   // WM_KEYDOWN A
    pump(w);
    w.textInput(false);
    print("IME context with text input off again: {hasImeContext(h)}");
    w.close();
}
