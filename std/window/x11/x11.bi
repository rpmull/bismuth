// x11: the X server's screen and input devices, for screen sharing and
// remote control: capture a rectangle of the root window into RGBA (MIT-
// SHM, one round trip into shared memory), inject key presses, buttons
// and pointer motion (XTEST), and read the cursor image (XFIXES).
//
//   let d = x11.open()?;                         // $DISPLAY, or x11.open(":1")
//   var frame = x11.Frame {};
//   d.capture(0, 0, d.width(), d.height(), ref frame)?;   // frame.pixels: RGBA rows
//   d.moveTo(100, 200)?;
//   d.click(x11.BUTTON_LEFT)?;
//   d.typeKeysym(x11.XK_RETURN)?;
//   let c = d.cursor()?;                         // image, hot spot, position
//
// libxcb and its shm, xtest and xfixes libraries are loaded at run time
// (x11_linux.bi), as std.window loads libxcb, so a program that imports
// this starts anywhere. Without libxcb-shm, or on a server that can't
// share memory with this process (a remote display), capture falls back
// to GetImage, which sends the pixels through the socket. Pixels come as
// RGBA or BGRA bytes from a 24- or 32-bit TrueColor screen; 16-bit
// screens are converted too. Other OSes have no X server: open returns
// X11Error.Unsupported there.
//
// A Display is a handle: copies share the connection, which closes on
// close() or when the last copy goes away. Use it from one task at a time.

enum X11Error {
    NoDisplay(str why),         // no libxcb, or no X server to connect to
    NoExtension(str name),      // the server or the libraries lack MIT-SHM, XTEST or XFIXES
    Request(str what),          // the server refused a request
    BadRect(str why),           // a capture rectangle outside the screen
    Unsupported(str what),      // a pixel format this doesn't convert, another OS
}

// Options for open. Every field has a default.
struct Options {
    str display  = "";       // "" for $DISPLAY
    bool shm     = true;     // capture through MIT-SHM when the server has it
}

enum PixelFormat { Rgba, Bgra }

// Frame is a captured image: width * height pixels of 4 bytes each, rows
// top to bottom. Reusing a Frame for the next capture of the same size
// reuses its memory.
struct Frame {
    int width = 0;
    int height = 0;
    PixelFormat format = .Rgba;
    List<u8> pixels = [];

    // pixel is the pixel at (x, y) as 0xAABBGGRR for RGBA (0xAARRGGBB for
    // BGRA): its four bytes read little-endian.
    fn pixel(view self, int x, int y) : u32 unsafe {
        let i = core.checkIndex(y * self.width + x, self.width * self.height) * 4;
        let p = mem.cast<u8>(self.pixels.asSlice().data());
        u32(p[i]) | (u32(p[i + 1]) << 8) | (u32(p[i + 2]) << 16) | (u32(p[i + 3]) << 24)
    }
}

// Cursor is the pointer's image (XFIXES): RGBA with straight alpha.
struct Cursor {
    int x;              // where the pointer is on the screen
    int y;
    int xhot;           // the image's hot spot, which sits at (x, y)
    int yhot;
    int width;
    int height;
    u32 serial;         // changes when the image does
    List<u8> pixels;
}

// Pointer buttons.
const BUTTON_LEFT = 1;
const BUTTON_MIDDLE = 2;
const BUTTON_RIGHT = 3;
const BUTTON_WHEEL_UP = 4;
const BUTTON_WHEEL_DOWN = 5;
const BUTTON_WHEEL_LEFT = 6;
const BUTTON_WHEEL_RIGHT = 7;

// A few keysyms (X11/keysymdef.h); printable Latin-1 characters are their
// own code (keysymOf).
const XK_BACKSPACE = 0xff08;
const XK_TAB = 0xff09;
const XK_RETURN = 0xff0d;
const XK_ESCAPE = 0xff1b;
const XK_DELETE = 0xffff;
const XK_HOME = 0xff50;
const XK_LEFT = 0xff51;
const XK_UP = 0xff52;
const XK_RIGHT = 0xff53;
const XK_DOWN = 0xff54;
const XK_PAGE_UP = 0xff55;
const XK_PAGE_DOWN = 0xff56;
const XK_END = 0xff57;
const XK_INSERT = 0xff63;
const XK_F1 = 0xffbe;
const XK_SHIFT_L = 0xffe1;
const XK_SHIFT_R = 0xffe2;
const XK_CONTROL_L = 0xffe3;
const XK_CONTROL_R = 0xffe4;
const XK_CAPS_LOCK = 0xffe5;
const XK_ALT_L = 0xffe9;
const XK_ALT_R = 0xffea;
const XK_SUPER_L = 0xffeb;
const XK_SUPER_R = 0xffec;
const XK_SPACE = 0x20;

// keysymOf is the keysym of a character: Latin-1 as itself, the rest of
// Unicode as 0x01000000 + its code point.
fn keysymOf(char c) : u32 {
    let cp = c.code();
    if (cp >= 0x20 && cp <= 0x7e) || (cp >= 0xa0 && cp <= 0xff) { return u32(cp); }
    if cp == 10 || cp == 13 { return u32(XK_RETURN); }
    if cp == 9 { return u32(XK_TAB); }
    0x01000000 | u32(cp)
}

// Display is a connection to an X server's default screen.
struct Display {
    priv *XState s;
}

// open connects to the X server (opts.display, else $DISPLAY) and loads
// the extensions it has.
fn open(Options opts = {}) : Display ! X11Error {
    let s = sysOpen(opts)?;
    Display { s: s }
}

impl Display {
    // width and height are the screen's size when it was opened, or as
    // refreshSize last read it.
    fn width(view self) : int unsafe { self.s[0].width }
    fn height(view self) : int unsafe { self.s[0].height }
    fn depth(view self) : int unsafe { self.s[0].depth }
    fn root(view self) : u32 unsafe { self.s[0].root }

    // hasShm, hasXtest and hasXfixes say which extensions are in use.
    fn hasShm(view self) : bool unsafe { self.s[0].shmOk }
    fn hasXtest(view self) : bool unsafe { self.s[0].testOk }
    fn hasXfixes(view self) : bool unsafe { self.s[0].fixesOk }

    // connection is the xcb_connection_t*, for calls of your own.
    fn connection(view self) : *u8 unsafe { sysConn(self.s) }

    // refreshSize reads the screen's size again (after a mode change).
    fn refreshSize(view self) : void ! X11Error unsafe { sysRefreshSize(self.s) }

    // capture copies the rectangle at (x, y), w by h, of the root window
    // (what the screen shows) into frame, as format.
    fn capture(view self, int x, int y, int w, int h, ref Frame frame, PixelFormat format = .Rgba) : void ! X11Error unsafe {
        if w <= 0 || h <= 0 || x < 0 || y < 0 || x + w > self.s[0].width || y + h > self.s[0].height {
            return X11Error.BadRect("{w}x{h} at ({x}, {y}) is not inside the {self.s[0].width}x{self.s[0].height} screen");
        }
        let n = w * h * 4;
        if frame.pixels.len != n { frame.pixels = List<u8>.fromRaw(mem.alloc<u8>(n), n, n); }
        frame.width = w;
        frame.height = h;
        frame.format = format;
        sysCapture(self.s, x, y, w, h, mem.cast<u8>(frame.pixels.asSlice().data()), format == .Bgra)
    }

    // captureFrame is capture into a new Frame.
    fn captureFrame(view self, int x, int y, int w, int h, PixelFormat format = .Rgba) : Frame ! X11Error {
        var f = Frame {};
        self.capture(x, y, w, h, ref f, format)?;
        f
    }

    // moveTo moves the pointer to (x, y) on the screen.
    fn moveTo(view self, int x, int y) : void ! X11Error unsafe { sysFake(self.s, FAKE_MOTION, 0, x, y) }

    // moveBy moves the pointer by (dx, dy).
    fn moveBy(view self, int dx, int dy) : void ! X11Error unsafe { sysFake(self.s, FAKE_MOTION, 1, dx, dy) }

    // button presses (down) or releases a pointer button (BUTTON_LEFT ...;
    // 4 to 7 are the wheel).
    fn button(view self, int button, bool down) : void ! X11Error unsafe {
        if button < 1 || button > 255 { return X11Error.Request("no button {button}"); }
        sysFake(self.s, down ? FAKE_BUTTON_PRESS : FAKE_BUTTON_RELEASE, button, 0, 0)
    }

    // click presses and releases a button.
    fn click(view self, int button) : void ! X11Error {
        self.button(button, true)?;
        self.button(button, false)
    }

    // scroll turns the wheel by steps: up (dy > 0) or down, left (dx < 0)
    // or right.
    fn scroll(view self, int dx, int dy) : void ! X11Error {
        for i in 0..dy.abs() { self.click(dy > 0 ? BUTTON_WHEEL_UP : BUTTON_WHEEL_DOWN)?; }
        for i in 0..dx.abs() { self.click(dx < 0 ? BUTTON_WHEEL_LEFT : BUTTON_WHEEL_RIGHT)?; }
    }

    // key presses (down) or releases a key by its keycode (8 to 255; on
    // Linux servers the evdev code + 8).
    fn key(view self, int keycode, bool down) : void ! X11Error unsafe {
        if keycode < 8 || keycode > 255 { return X11Error.Request("no keycode {keycode}"); }
        sysFake(self.s, down ? FAKE_KEY_PRESS : FAKE_KEY_RELEASE, keycode, 0, 0)
    }

    // keycodeOf is the keycode the server's keyboard map gives keysym, or
    // null when no key has it. The map is read once; refreshKeymap reads
    // it again (after a layout change).
    fn keycodeOf(view self, u32 keysym) : int? unsafe { sysKeycodeOf(self.s, keysym) }

    fn refreshKeymap(view self) unsafe { sysRefreshKeymap(self.s); }

    // keysym presses or releases the key that has keysym.
    fn keysym(view self, u32 keysym, bool down) : void ! X11Error {
        let k = self.keycodeOf(keysym);
        if k == null { return X11Error.Request("no key has keysym {keysym:x}"); }
        self.key(k, down)
    }

    // typeKeysym presses and releases the key that has keysym.
    fn typeKeysym(view self, u32 keysym) : void ! X11Error {
        self.keysym(keysym, true)?;
        self.keysym(keysym, false)
    }

    // pointer is where the pointer is, and the state of the buttons and
    // modifiers (the core protocol's key-button mask: 0x100 is button 1).
    fn pointer(view self) : (int, int, int) ! X11Error unsafe { sysPointer(self.s) }

    // isKeyDown says whether the server sees keycode as pressed.
    fn isKeyDown(view self, int keycode) : bool ! X11Error unsafe { sysKeyDown(self.s, keycode) }

    // cursor reads the cursor's image (XFIXES).
    fn cursor(view self) : Cursor ! X11Error unsafe { sysCursor(self.s) }

    // sync waits until the server has handled every request sent so far.
    fn sync(view self) : void ! X11Error unsafe { sysSync(self.s) }

    fn close(view self) unsafe { sysClose(self.s); }

    fn clone(view self) : Display unsafe {
        core.atomicAdd(mem.addr(self.s[0].rc), 1);
        Display { s: self.s }
    }

    fn drop(ref self) unsafe {
        if core.atomicAdd(mem.addr(self.s[0].rc), -1) == 1 {
            sysClose(self.s);
            mem.drop(self.s, 0);
            mem.free(self.s);
        }
    }
}

// XTEST FakeInput event types.
const FAKE_KEY_PRESS = 2;
const FAKE_KEY_RELEASE = 3;
const FAKE_BUTTON_PRESS = 4;
const FAKE_BUTTON_RELEASE = 5;
const FAKE_MOTION = 6;

// ---------------------------------------------------------------- pixels

// Pixels is how the server lays out a pixel: bits per pixel (16 or 32),
// the channel masks, and whether its byte order differs from this
// machine's.
struct Pixels {
    int bpp;
    u32 rmask;
    u32 gmask;
    u32 bmask;
    bool swap;
}

// convertRow turns n server pixels at src into 4-byte RGBA (or BGRA)
// pixels at dst, alpha 255.
fn convertRow(view Pixels px, *u8 src, *u8 dst, int n, bool bgra) unsafe {
    let d = mem.cast<u32>(dst);
    if px.bpp == 32 && px.rmask == 0xff0000 && px.gmask == 0xff00 && px.bmask == 0xff && !px.swap {
        // the usual layout: B, G, R, X in memory
        let s = mem.cast<u32>(src);
        var i = 0;
        if bgra {
            while i < n {
                d[i] = s[i] | 0xff000000;
                i += 1;
            }
        } else {
            while i < n {
                let p = s[i];
                d[i] = 0xff000000 | ((p & 0xff) << 16) | (p & 0xff00) | ((p >> 16) & 0xff);
                i += 1;
            }
        }
        return;
    }
    let (rs, rb) = maskShift(px.rmask);
    let (gs, gb) = maskShift(px.gmask);
    let (bs, bb) = maskShift(px.bmask);
    var i = 0;
    while i < n {
        var p = u32(0);
        if px.bpp == 32 {
            p = mem.cast<u32>(src)[i];
            if px.swap { p = bswap32(p); }
        } else {
            var q = u32(mem.cast<u16>(src)[i]);
            if px.swap { q = ((q & 0xff) << 8) | (q >> 8); }
            p = q;
        }
        let r = scale8((p & px.rmask) >> rs, rb);
        let g = scale8((p & px.gmask) >> gs, gb);
        let b = scale8((p & px.bmask) >> bs, bb);
        d[i] = bgra ? 0xff000000 | (r << 16) | (g << 8) | b : 0xff000000 | (b << 16) | (g << 8) | r;
        i += 1;
    }
}

// maskShift is the position of a mask's lowest set bit and its width.
fn maskShift(u32 m) : (u32, u32) {
    if m == 0 { return (u32(0), u32(0)); }
    var s = u32(0);
    var v = m;
    while (v & 1) == 0 {
        v = v >> 1;
        s += 1;
    }
    var w = u32(0);
    while (v & 1) == 1 {
        v = v >> 1;
        w += 1;
    }
    (s, w)
}

// scale8 widens (or narrows) a channel of bits bits to 8.
fn scale8(u32 v, u32 bits) : u32 {
    if bits == 8 { return v; }
    if bits == 0 { return 0; }
    if bits > 8 { return v >> (bits - 8); }
    (v * 255 + ((u32(1) << bits) - 1) / 2) / ((u32(1) << bits) - 1)
}

fn bswap32(u32 v) : u32 { (v << 24) | ((v & 0xff00) << 8) | ((v >> 8) & 0xff00) | (v >> 24) }

// unpremultiply turns n premultiplied ARGB words (XFIXES cursors) into
// straight-alpha RGBA bytes.
fn unpremultiply(*u32 src, *u8 dst, int n) unsafe {
    var i = 0;
    while i < n {
        let p = src[i];
        let a = (p >> 24) & 0xff;
        var r = (p >> 16) & 0xff;
        var g = (p >> 8) & 0xff;
        var b = p & 0xff;
        if a != 0 && a != 255 {
            r = (r * 255 + a / 2) / a;
            g = (g * 255 + a / 2) / a;
            b = (b * 255 + a / 2) / a;
            if r > 255 { r = 255; }
            if g > 255 { g = 255; }
            if b > 255 { b = 255; }
        }
        dst[i * 4] = u8.wrap(r);
        dst[i * 4 + 1] = u8.wrap(g);
        dst[i * 4 + 2] = u8.wrap(b);
        dst[i * 4 + 3] = u8.wrap(a);
        i += 1;
    }
}
