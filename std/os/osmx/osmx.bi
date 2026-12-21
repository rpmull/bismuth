// std.os.osmx: OSMX primitives that std's osmx backends share: the kernel
// call, the IPC buffer, service lookup, shared memory, sleeping, the
// screen's facts, and a client for the desktop's window protocol (OSMX's
// abi/wm.bi). Import it only from code built with --target osmx; a
// portable program uses std.window, whose osmx backend is built on it.

@cname("__bi_cpu_syscall") unsafe extern c fn osmSyscall(*u64 regs);

const SYS_CALL = 2;
const SLOT_PROC = 2;
const PROC_LOOKUP = 14;      // name in the IPC buffer -> the service's endpoint
const PROC_BOOTINFO = 15;    // -> 0, fbAddr, fbSize, fbWidth, fbHeight, fbStride, fbBgr
const PROC_SLEEP = 16;       // nanoseconds
const PROC_SHM_CREATE = 19;  // bytes -> 0, shmId, vaddr, actualBytes
const PROC_SHM_FREE = 21;    // shmId -> 0
const PROC_SHM_GRANT = 44;   // shmId, 0; a service's name in the IPC buffer -> 0
const BYTES_AT = 64;         // a message's bytes start here in the IPC buffer
const BYTES_MAX = 3776;
const RECV_SLOT_OFF = 3992;  // where a call names the slot a received capability lands in
const ENOSYS = -38;

// the capability slot the desktop's endpoint is kept in (std.webview's
// own copy uses 14410)
const DESKTOP_SLOT = 14411;

// forgetFd: descriptor fd was closed, or made another, outside std (a
// VFS_CLOSE or VFS_DUP of the program's own): std forgets what it kept
// of the number (a socket's mapped rings), and asks afresh at its next use
fn forgetFd(int fd) { unsafe { core.osmFdTurned(fd); } }

// the thread's IPC buffer, which std's runtime keeps (no system call)
fn ipcBuf() : int unsafe { core.osmIpcBufAddr() }

// putBytes copies n bytes (at most BYTES_MAX) into the IPC buffer as a
// message's byte payload, and returns the message length that carries it
fn putBytes(*u8 src, int n) : int unsafe {
    let k = min(max(n, 0), BYTES_MAX);
    let dst = core.bitcast<*u8>(ipcBuf() + BYTES_AT);
    if k > 0 { core.memcpy(dst, src, k); }
    let words = (k + 7) / 8;
    var i = k;
    while i < words * 8 { dst[i] = u8(0); i += 1; }
    8 + words
}

// call sends label with nWords message words (w) to the endpoint in slot
// and waits for the answer, whose words land in mr. It returns mr[0] (the
// answer's status word: negative is an errno), or ENOSYS when the kernel
// refused the call.
fn call(int slot, int label, view [8]int w, int nWords, ref [8]int mr) : int unsafe {
    var [11]u64 r = [u64(0); 11];
    r[0] = u64(SYS_CALL);
    r[1] = u64.wrap(slot);
    r[2] = u64.wrap((label << 16) | (nWords & 4095));
    for i in 0..8 { r[3 + i] = u64.wrap(w[i]); }
    osmSyscall(mem.addr(r[0]));
    for i in 0..8 { mr[i] = core.bitcast<int>(r[3 + i]); }
    core.bitcast<int>(r[0]) != 0 ? ENOSYS : mr[0]
}

// callN is call with up to five argument words
fn callN(ref [8]int mr, int slot, int label, int n, int a0, int a1 = 0, int a2 = 0, int a3 = 0, int a4 = 0) : int unsafe {
    var [8]int w = [0; 8];
    w[0] = a0;
    w[1] = a1;
    w[2] = a2;
    w[3] = a3;
    w[4] = a4;
    call(slot, label, w, n, ref mr)
}

// sleep rests the calling thread for ns nanoseconds
fn sleep(int ns) unsafe {
    var [8]int mr = [0; 8];
    let _ = callN(ref mr, SLOT_PROC, PROC_SLEEP, 1, max(ns, 0));
}

// lookup asks the process server for the service called name and puts its
// endpoint in slot; false when no such service is running
fn lookup(str name, int slot) : bool unsafe {
    let buf = ipcBuf();
    let recv = mem.cast<int>(core.bitcast<*u8>(buf + RECV_SLOT_OFF));
    recv[0] = slot;
    let len = putBytes(name.cstr(), name.len());
    var [8]int w = [0; 8];
    var [8]int mr = [0; 8];
    let rc = call(SLOT_PROC, PROC_LOOKUP, w, len, ref mr);
    recv[0] = 0;
    rc == 0
}

// Shm is a shared memory region mapped in this process
struct Shm {
    int id;
    int addr;
    int size;
}

fn shmCreate(int bytes) : Shm? unsafe {
    var [8]int mr = [0; 8];
    if callN(ref mr, SLOT_PROC, PROC_SHM_CREATE, 1, bytes) != 0 { return null; }
    Shm { id: mr[1], addr: mr[2], size: mr[3] }
}

fn shmFree(int id) unsafe {
    var [8]int mr = [0; 8];
    let _ = callN(ref mr, SLOT_PROC, PROC_SHM_FREE, 1, id);
}

// shmGrant lets the process that registered the service name map shared
// memory id. Since OSMX #277 a process maps another's memory only once it
// is granted to it. True when it is granted, and on an OSMX older than
// grants (ENOSYS), where any process could map it.
fn shmGrant(int id, str name) : bool unsafe {
    let len = putBytes(name.cstr(), name.len());
    var [8]int w = [0; 8];
    w[0] = id;
    var [8]int mr = [0; 8];
    let rc = call(SLOT_PROC, PROC_SHM_GRANT, w, len, ref mr);
    rc >= 0 || rc == ENOSYS
}

// Screen is the boot framebuffer's facts
struct Screen {
    int width;
    int height;
    // the byte order of its pixels, which a window's surface shares: true
    // for B, G, R, X bytes (0x00RRGGBB words, the usual one), false for R, G, B, X
    bool bgr;
}

fn screen() : Screen? unsafe {
    var [8]int w = [0; 8];
    var [8]int mr = [0; 8];
    if call(SLOT_PROC, PROC_BOOTINFO, w, 0, ref mr) != 0 { return null; }
    Screen { width: mr[3], height: mr[4], bgr: mr[6] != 0 }
}

// ---- the desktop's window protocol (OSMX abi/wm.bi) ----

const WM_SERVICE = "desktop";
const WM_CREATE = 1;         // w, h, shmId, x, y; title bytes -> 0, winId
const WM_PRESENT = 2;        // winId [, x, y, w, h] -> 0
const WM_POLL_EVENT = 3;     // winId -> hasEvent, kind, flags, ch, a, b, c
const WM_CLOSE = 4;          // winId -> 0
const WM_SET_TITLE = 5;      // winId; title bytes -> 0
const WM_WAIT_EVENT = 7;     // as WM_POLL_EVENT, waiting up to the desktop's tick
const WM_SET_RESIZABLE = 8;  // winId -> 0: the window takes WEV_RESIZE
const WM_ATTACH = 9;         // winId, shmId, w, h -> 0: the window's new surface

const WEV_KEY = 1;           // flags: MOD_*, ch: ascii, a: set-1 scancode (0x100: E0), b: 1 down / 0 up
const WEV_MOUSE_MOVE = 2;    // a, b: position in the window, c: buttons
const WEV_MOUSE_BTN = 3;     // a, b: position, c: buttons | (wheel << 8), flags: 1 down / 0 up
const WEV_CLOSE = 4;         // the close button
const WEV_RESIZE = 5;        // a, b: the size the desktop asks for (answer with attach)

const MOD_SHIFT = 1;
const MOD_CTRL = 2;
const MOD_ALT = 4;
const MOD_CAPS = 8;

const BTN_LEFT = 1;
const BTN_RIGHT = 2;
const BTN_MIDDLE = 4;

struct WmEvent {
    int kind;
    int flags;
    int ch;
    int a;
    int b;
    int c;
}

// desktop is the slot holding the desktop's endpoint, looked up once;
// -1 when the desktop isn't running
fn desktop() : int unsafe {
    let cell = mem.cast<int>(core.static<[1]int>("osmx.desktop"));
    if cell[0] == 0 { cell[0] = lookup(WM_SERVICE, DESKTOP_SLOT) ? 1 : 2; }
    cell[0] == 1 ? DESKTOP_SLOT : -1
}

// DesktopWindow is a window on the OSMX desktop: a surface of w x h 32-bit
// pixels (row stride w * 4, in Screen.bgr's byte order) shared with the
// desktop, which shows it on present
struct DesktopWindow {
    int id = -1;
    int shmId = -1;
    int addr = 0;
    int w = 0;
    int h = 0;
    bool canWait = true;
}

// openWindow creates a w x h window at (x, y) on the desktop
fn openWindow(str title, int w, int h, int x, int y) : DesktopWindow? unsafe {
    let ep = desktop();
    if ep < 0 || w <= 0 || h <= 0 { return null; }
    let shm = shmCreate(w * h * 4);
    if shm == null { return null; }
    // the desktop maps the surface only once it is granted to it
    if !shmGrant(shm.id, WM_SERVICE) {
        shmFree(shm.id);
        return null;
    }
    let len = putBytes(title.cstr(), title.len());
    var [8]int a = [0; 8];
    a[0] = w;
    a[1] = h;
    a[2] = shm.id;
    a[3] = x;
    a[4] = y;
    var [8]int mr = [0; 8];
    if call(ep, WM_CREATE, a, len, ref mr) < 0 {
        shmFree(shm.id);
        return null;
    }
    DesktopWindow { id: mr[1], shmId: shm.id, addr: shm.addr, w: w, h: h }
}

fn decodeEvent(int rc, view [8]int mr) : WmEvent? {
    if rc <= 0 { return null; }
    WmEvent { kind: mr[1], flags: mr[2], ch: mr[3], a: mr[4], b: mr[5], c: mr[6] }
}

impl DesktopWindow {
    fn pixels(view self) : *u32 unsafe { core.bitcast<*u32>(self.addr) }

    fn present(view self) unsafe {
        var [8]int mr = [0; 8];
        let _ = callN(ref mr, desktop(), WM_PRESENT, 1, self.id);
    }

    // presentRect shows only the part that changed
    fn presentRect(view self, int x, int y, int w, int h) unsafe {
        var [8]int mr = [0; 8];
        let _ = callN(ref mr, desktop(), WM_PRESENT, 5, self.id, x, y, w, h);
    }

    fn setTitle(view self, str title) unsafe {
        let len = putBytes(title.cstr(), title.len());
        var [8]int a = [0; 8];
        a[0] = self.id;
        var [8]int mr = [0; 8];
        let _ = call(desktop(), WM_SET_TITLE, a, len, ref mr);
    }

    // setResizable lets the desktop maximize, snap and tile the window,
    // asking for sizes with WEV_RESIZE; false on a desktop too old for it
    fn setResizable(view self) : bool unsafe {
        var [8]int mr = [0; 8];
        callN(ref mr, desktop(), WM_SET_RESIZABLE, 1, self.id) >= 0
    }

    // attach gives the window a new w x h surface (the answer to a
    // WEV_RESIZE); the old one goes. It must be drawn and presented again.
    // On failure the window keeps its surface and size.
    fn attach(ref self, int w, int h) : bool unsafe {
        if w <= 0 || h <= 0 { return false; }
        if w == self.w && h == self.h { return true; }
        let shm = shmCreate(w * h * 4);
        if shm == null { return false; }
        if !shmGrant(shm.id, WM_SERVICE) {
            shmFree(shm.id);
            return false;
        }
        var [8]int mr = [0; 8];
        if callN(ref mr, desktop(), WM_ATTACH, 4, self.id, shm.id, w, h) < 0 {
            shmFree(shm.id);
            return false;
        }
        shmFree(self.shmId);
        self.shmId = shm.id;
        self.addr = shm.addr;
        self.w = w;
        self.h = h;
        true
    }

    // poll returns the next queued event, or null
    fn poll(view self) : WmEvent? unsafe {
        var [8]int mr = [0; 8];
        let rc = callN(ref mr, desktop(), WM_POLL_EVENT, 1, self.id);
        decodeEvent(rc, mr)
    }

    // wait returns the next event, waiting for one up to the desktop's
    // next tick (about a second); null when none came. A desktop without
    // WM_WAIT_EVENT is polled after a 16 ms sleep.
    fn wait(ref self) : WmEvent? unsafe {
        if self.canWait {
            var [8]int mr = [0; 8];
            let rc = callN(ref mr, desktop(), WM_WAIT_EVENT, 1, self.id);
            if rc >= 0 { return decodeEvent(rc, mr); }
            self.canWait = false;
        }
        sleep(16000000);
        self.poll()
    }

    fn close(ref self) unsafe {
        if self.id < 0 { return; }
        var [8]int mr = [0; 8];
        let _ = callN(ref mr, desktop(), WM_CLOSE, 1, self.id);
        shmFree(self.shmId);
        self.id = -1;
        self.shmId = -1;
        self.addr = 0;
    }
}
