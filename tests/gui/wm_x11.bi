// X11 with a window manager: the window asks it through EWMH
// (_NET_WM_STATE client messages for maximized and fullscreen,
// WM_CHANGE_STATE to minimize, a map to restore) and reads its state back
// from _NET_WM_STATE and WM_STATE. Xvfb has no window manager, so a small
// one runs here in a task, on its own connection (libX11): it sets
// _NET_SUPPORTING_WM_CHECK and a _NET_WORKAREA below a 30-pixel panel,
// maps and configures what is asked, and answers those messages as window
// managers do. Run under Xvfb (-screen 0 1024x768x24) by
// tools/ci/check-gui.sh; output in wm_x11.out.
import std.window;
import std.interop.dl;

type XOpenDisplay = extern c fn(*u8) : *u8;
type XFn1 = extern c fn(*u8) : i32;
type XDefaultRoot = extern c fn(*u8) : u64;
type XSelectInput = extern c fn(*u8, u64, i64) : i32;
type XInternAtom = extern c fn(*u8, *u8, i32) : u64;
type XChangeProperty = extern c fn(*u8, u64, u64, u64, i32, i32, *u8, i32) : i32;
type XCreateSimpleWindow = extern c fn(*u8, u64, i32, i32, u32, u32, u32, u64, u64) : u64;
type XNextEvent = extern c fn(*u8, *u8) : i32;
type XWinFn = extern c fn(*u8, u64) : i32;
type XConfigureWindow = extern c fn(*u8, u64, u32, *u8) : i32;
type XMoveResize = extern c fn(*u8, u64, i32, i32, u32, u32) : i32;

struct Wm {
    *u8 dpy;
    *u8 lib;
    u64 root;
    u64 aState;
    u64 aFull;
    u64 aMaxV;
    u64 aMaxH;
    u64 aWmState;
    u64 aChange;
    // the managed window's _NET_WM_STATE and its geometry before
    u64 win;
    bool full;
    bool maxed;
}

impl Wm {
    fn sym<T>(view self, str name) : T unsafe { core.bitcast<T>(dl.Lib { handle: self.lib }.sym(name)) }
    fn atom(view self, str name) : u64 unsafe { self.sym<XInternAtom>("XInternAtom")(self.dpy, name.cstr(), 0) }
    fn setWords(view self, u64 win, u64 prop, u64 kind, List<u64> v) unsafe {
        // format 32 data is an array of longs in Xlib
        var [8]u64 a = [0, 0, 0, 0, 0, 0, 0, 0];
        for i, x in v { a[i] = x; }
        self.sym<XChangeProperty>("XChangeProperty")(self.dpy, win, prop, kind, 32, 0, mem.cast<u8>(mem.addr(a[0])), i32.wrap(v.len()));
    }
    fn place(view self) unsafe {
        let mr = self.sym<XMoveResize>("XMoveResizeWindow");
        if self.full {
            mr(self.dpy, self.win, 0, 0, 1024, 768);
        } else if self.maxed {
            mr(self.dpy, self.win, 0, 30, 1024, 738);
        } else {
            mr(self.dpy, self.win, 100, 100, 400, 300);
        }
        var List<u64> st = [];
        if self.full { ref st.push(self.aFull); }
        if self.maxed {
            ref st.push(self.aMaxV);
            ref st.push(self.aMaxH);
        }
        self.setWords(self.win, self.aState, 4, st);     // ATOM
    }
}

fn wmOpen() : Wm unsafe {
    let x11 = dl.open("libX11.so.6") ?? panic("no libX11.so.6");
    let dpy = core.bitcast<XOpenDisplay>(x11.sym("XOpenDisplay"))(mem.null<u8>());
    if mem.isNull(dpy) { panic("cannot open the X display"); }
    var m = Wm {
        dpy: dpy, lib: x11.handle, root: 0, aState: 0, aFull: 0, aMaxV: 0, aMaxH: 0, aWmState: 0, aChange: 0,
        win: 0, full: false, maxed: false,
    };
    m.root = m.sym<XDefaultRoot>("XDefaultRootWindow")(dpy);
    m.aState = m.atom("_NET_WM_STATE");
    m.aFull = m.atom("_NET_WM_STATE_FULLSCREEN");
    m.aMaxV = m.atom("_NET_WM_STATE_MAXIMIZED_VERT");
    m.aMaxH = m.atom("_NET_WM_STATE_MAXIMIZED_HORZ");
    m.aWmState = m.atom("WM_STATE");
    m.aChange = m.atom("WM_CHANGE_STATE");
    // SubstructureRedirect | SubstructureNotify on the root: the window manager
    m.sym<XSelectInput>("XSelectInput")(dpy, m.root, 1572864);
    let check = m.sym<XCreateSimpleWindow>("XCreateSimpleWindow")(dpy, m.root, 0, 0, 1, 1, 0, 0, 0);
    m.setWords(m.root, m.atom("_NET_SUPPORTING_WM_CHECK"), 33, [check]);     // WINDOW
    m.setWords(m.root, m.atom("_NET_WORKAREA"), 6, [0, 30, 1024, 738]);      // CARDINAL
    m.sym<XFn1>("XSync")(dpy);
    m
}

fn longAt(*u8 e, int off) : u64 unsafe { mem.cast<u64>(mem.offset(e, off))[0] }

// wmRun answers the window's requests until stop is set.
fn wmRun(Wm m0, Atomic<bool> stop) unsafe {
    var m = m0;
    var [24]u64 ev;
    let e = mem.cast<u8>(mem.addr(ev[0]));
    while !stop.load() {
        while m.sym<XFn1>("XPending")(m.dpy) > 0 {
            m.sym<XNextEvent>("XNextEvent")(m.dpy, e);
            let kind = int(mem.cast<i32>(e)[0]);
            match kind {
                20 => {            // MapRequest: window at 40
                    m.win = longAt(e, 40);
                    m.sym<XWinFn>("XMapWindow")(m.dpy, m.win);
                    m.setWords(m.win, m.aWmState, m.aWmState, [1, 0]);       // NormalState
                },
                23 => {            // ConfigureRequest: window 40, x y w h at 48..60, value_mask at 88
                    let w = longAt(e, 40);
                    let c = mem.cast<i32>(mem.offset(e, 48));
                    // XWindowChanges: x, y, width, height, border_width, sibling, stack_mode
                    var [6]u64 ch = [0, 0, 0, 0, 0, 0];
                    let cp = mem.cast<i32>(mem.cast<u8>(mem.addr(ch[0])));
                    cp[0] = c[0];
                    cp[1] = c[1];
                    cp[2] = c[2];
                    cp[3] = c[3];
                    m.sym<XConfigureWindow>("XConfigureWindow")(m.dpy, w, u32.wrap(int(longAt(e, 88)) & 15), mem.cast<u8>(mem.addr(ch[0])));
                },
                33 => {            // ClientMessage: window 32, message_type 40, data.l at 56
                    let kind2 = longAt(e, 40);
                    let a = longAt(e, 56);
                    let p1 = longAt(e, 64);
                    let p2 = longAt(e, 72);
                    if kind2 == m.aState {
                        for p in [p1, p2] {
                            let on = a == 1 || (a == 2 && !(p == m.aFull ? m.full : m.maxed));
                            if p == m.aFull { m.full = on; }
                            if p == m.aMaxV || p == m.aMaxH { m.maxed = on; }
                        }
                        m.place();
                    } else if kind2 == m.aChange && a == 3 {
                        m.sym<XWinFn>("XUnmapWindow")(m.dpy, m.win);
                        m.setWords(m.win, m.aWmState, m.aWmState, [3, 0]);   // IconicState
                    }
                },
                _ => {},
            }
            m.sym<XFn1>("XFlush")(m.dpy);
        }
        sleep(2.ms);
    }
}

// pump prints the window's State and Resize events for a while.
fn pump(window.Window w) {
    for i in 0..40 {
        for e in w {
            match e {
                State(st) => print("  {e}"),
                Resize(width, height) => print("  {e}"),
                _ => {},
            }
        }
        sleep(5.ms);
    }
}

fn main() unsafe {
    let stop = Atomic<bool>(false);
    let t = spawn wmRun(wmOpen(), stop);
    let w = window.open({ title: "wm", width: 400, height: 300, x: 100, y: 100 }).expect("open");
    pump(w);
    let m = w.monitor() ?? panic("no monitor");
    print("work area {m.workX},{m.workY} {m.workWidth}x{m.workHeight}, {w.state()}");
    print("maximize");
    w.maximize();
    pump(w);
    print("restore");
    w.restore();
    pump(w);
    print("fullscreen: {w.setFullscreen(window.Fullscreen.Borderless)}");
    pump(w);
    print("windowed: {w.setFullscreen(window.Fullscreen.Off)}");
    pump(w);
    print("minimize");
    w.minimize();
    pump(w);
    print("restore");
    w.restore();
    pump(w);
    print("{w.width()}x{w.height()}, {w.state()}");
    w.close();
    stop.store(true);
    await t;
}
