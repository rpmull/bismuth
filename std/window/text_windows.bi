// window on Windows: typed text and the input method (IME). WM_CHAR gives
// Text (UTF-16, surrogate pairs joined). The IME context is the window's
// only while w.textInput is on (ImmAssociateContextEx), so games get no
// IME; while on, the window shows the composition itself: WM_IME_COMPOSITION
// gives Preedit (GCS_COMPSTR, GCS_CURSORPOS) and Text (GCS_RESULTSTR), the
// system's own composition window is turned off (WM_IME_SETCONTEXT), and
// the candidate list is placed by w.setTextInputRect. Keys the IME takes
// (VK_PROCESSKEY) are not reported as KeyDown. imm32.dll is loaded on
// first use.

import std.interop.dl;

type ImmGetContextFn = extern c fn(*u8) : *u8;
type ImmReleaseContextFn = extern c fn(*u8, *u8) : i32;
type ImmGetCompositionStringFn = extern c fn(*u8, u32, *u8, u32) : i32;
type ImmSetWindowFn = extern c fn(*u8, *u8) : i32;
type ImmAssociateContextExFn = extern c fn(*u8, *u8, u32) : i32;

struct Imm {
    int state;                         // 0 not loaded, 1 loaded, 2 missing
    ImmGetContextFn getContext;
    ImmReleaseContextFn releaseContext;
    ImmGetCompositionStringFn getString;
    ImmSetWindowFn setCompositionWindow;
    ImmSetWindowFn setCandidateWindow;
    ImmAssociateContextExFn associate;
}

const GCS_COMPSTR = 8;
const GCS_CURSORPOS = 128;
const GCS_RESULTSTR = 2048;
const IACE_DEFAULT = 16;
const ISC_SHOWUICOMPOSITIONWINDOW = 2147483648;
const VK_PROCESSKEY = 229;

fn imm() : *Imm unsafe {
    let p = core.static<Imm>("window.imm");
    if p[0].state != 0 { return p; }
    p[0].state = 2;
    let maybe = dl.open("imm32.dll");
    if maybe == null { return p; }
    let lib = maybe;
    let names = ["ImmGetContext", "ImmReleaseContext", "ImmGetCompositionStringW", "ImmSetCompositionWindow",
        "ImmSetCandidateWindow", "ImmAssociateContextEx"];
    for n in names {
        if !lib.has(n) { return p; }
    }
    p[0].getContext = core.bitcast<ImmGetContextFn>(lib.sym("ImmGetContext"));
    p[0].releaseContext = core.bitcast<ImmReleaseContextFn>(lib.sym("ImmReleaseContext"));
    p[0].getString = core.bitcast<ImmGetCompositionStringFn>(lib.sym("ImmGetCompositionStringW"));
    p[0].setCompositionWindow = core.bitcast<ImmSetWindowFn>(lib.sym("ImmSetCompositionWindow"));
    p[0].setCandidateWindow = core.bitcast<ImmSetWindowFn>(lib.sym("ImmSetCandidateWindow"));
    p[0].associate = core.bitcast<ImmAssociateContextExFn>(lib.sym("ImmAssociateContextEx"));
    p[0].state = 1;
    p
}

// utf8Of converts n UTF-16 units to UTF-8.
fn utf8Of(*u16 w, int n) : str unsafe {
    if n <= 0 { return ""; }
    let k = int(winWideToUtf8(65001, 0, w, i32.wrap(n), mem.null<u8>(), 0, mem.null<u8>(), mem.null<i32>()));
    if k <= 0 { return ""; }
    let tmp = calloc(k + 1, 1);
    winWideToUtf8(65001, 0, w, i32.wrap(n), tmp, i32.wrap(k), mem.null<u8>(), mem.null<i32>());
    let t = core.strFromBytes(tmp, k);
    free(tmp);
    t
}

// sysTextInput gives the window an IME context while text input is on,
// and takes it away otherwise.
fn sysTextInput(*State s, bool on) unsafe {
    let m = imm();
    if m[0].state != 1 || mem.isNull(s[0].sys.hwnd) { return; }
    m[0].associate(s[0].sys.hwnd, mem.null<u8>(), on ? u32(IACE_DEFAULT) : 0);
    if on { sysTextRect(s); }
}

// sysTextRect places the composition and candidate windows at
// w.setTextInputRect's box.
fn sysTextRect(*State s) unsafe {
    let m = imm();
    if m[0].state != 1 || !s[0].textInput { return; }
    let h = s[0].sys.hwnd;
    let ctx = m[0].getContext(h);
    if mem.isNull(ctx) { return; }
    let r = s[0].textRect;
    let x = i32.wrap(r[0]);
    let y = i32.wrap(r[1]);
    let right = i32.wrap(r[0] + r[2]);
    let bottom = i32.wrap(r[1] + r[3]);
    // COMPOSITIONFORM { dwStyle CFS_POINT, ptCurrentPos, rcArea }
    var [7]i32 cf = [2, x, y, x, y, right, bottom];
    m[0].setCompositionWindow(ctx, mem.cast<u8>(mem.addr(cf)));
    // CANDIDATEFORM { dwIndex 0, dwStyle CFS_EXCLUDE, ptCurrentPos, rcArea }:
    // below the caret's box, never over it
    var [8]i32 cand = [0, 128, x, bottom, x, y, right, bottom];
    m[0].setCandidateWindow(ctx, mem.cast<u8>(mem.addr(cand)));
    m[0].releaseContext(h, ctx);
}

// compString reads one of the IME context's strings, as UTF-16 units.
fn compString(*Imm m, *u8 ctx, int which) : (*u16, int) unsafe {
    let bytes = int(m[0].getString(ctx, u32(which), mem.null<u8>(), 0));
    if bytes <= 0 { return (mem.null<u16>(), 0); }
    let buf = mem.cast<u16>(calloc(bytes / 2 + 1, 2));
    m[0].getString(ctx, u32(which), mem.cast<u8>(buf), u32(bytes));
    (buf, bytes / 2)
}

// winComposition handles WM_IME_COMPOSITION: the committed result as Text,
// the composition (with its caret) as Preedit.
fn winComposition(*State s, i64 lp) unsafe {
    let m = imm();
    if m[0].state != 1 { return; }
    let h = s[0].sys.hwnd;
    let ctx = m[0].getContext(h);
    if mem.isNull(ctx) { return; }
    let flags = int(lp);
    if (flags & GCS_RESULTSTR) != 0 {
        let (w, n) = compString(m, ctx, GCS_RESULTSTR);
        if n > 0 {
            pushPreedit(s, "", 0);
            pushText(s, utf8Of(w, n));
            free(mem.cast<u8>(w));
        }
    }
    if (flags & GCS_COMPSTR) != 0 {
        let (w, n) = compString(m, ctx, GCS_COMPSTR);
        var caret = n;
        if (flags & GCS_CURSORPOS) != 0 {
            caret = min(max(int(m[0].getString(ctx, u32(GCS_CURSORPOS), mem.null<u8>(), 0)), 0), n);
        }
        let text = utf8Of(w, n);
        pushPreedit(s, text, utf8Of(w, caret).len());
        if n > 0 { free(mem.cast<u8>(w)); }
    }
    m[0].releaseContext(h, ctx);
}

// winChar handles WM_CHAR: one UTF-16 unit, the first half of a pair
// waiting for the second.
fn winChar(*State s, u64 wp) unsafe {
    let u = int(wp) & 65535;
    if u >= 55296 && u <= 56319 {          // a high surrogate
        s[0].sys.highSurrogate = u;
        return;
    }
    var cp = u;
    if u >= 56320 && u <= 57343 {          // a low surrogate
        let hi = s[0].sys.highSurrogate;
        s[0].sys.highSurrogate = 0;
        if hi == 0 { return; }
        cp = 65536 + ((hi - 55296) << 10) + (u - 56320);
    }
    if cp < 32 || cp == 127 { return; }    // control characters come as keys
    var b = StrBuf.new();
    ref b.writeChar(char(u32(cp)));
    pushText(s, ref b.take());
}

// winTextMessage handles the text and IME messages; null leaves one to
// the default handling.
fn winTextMessage(*State s, *u8 hwnd, u32 msg, u64 wp, i64 lp) : i64? unsafe {
    match int(msg) {
        258 => {                               // WM_CHAR
            winChar(s, wp);
            return 0;
        },
        641 => {                               // WM_IME_SETCONTEXT: no system composition window
            if s[0].textInput && wp != 0 {
                return DefWindowProcW(hwnd, msg, wp, lp & ~i64(ISC_SHOWUICOMPOSITIONWINDOW));
            }
        },
        269 => {                               // WM_IME_STARTCOMPOSITION
            if s[0].textInput {
                sysTextRect(s);
                return 0;
            }
        },
        271 => {                               // WM_IME_COMPOSITION
            if s[0].textInput {
                winComposition(s, lp);
                return 0;
            }
        },
        270 => {                               // WM_IME_ENDCOMPOSITION
            if s[0].textInput {
                pushPreedit(s, "", 0);
                return 0;
            }
        },
        _ => {},
    }
    null
}
