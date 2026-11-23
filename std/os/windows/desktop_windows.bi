// The interactive desktop (user32): desktops and which one a thread is on,
// synthesized input (SendInput), window placement and DPI awareness. A
// service reaching the user's screen opens the input desktop and puts an
// OS thread of its own on it (windows.thread), since a thread's desktop,
// like its DPI awareness, belongs to that OS thread.

@link("user32") extern c fn OpenInputDesktop(u32 flags, i32 inherit, u32 access) : int;
@link("user32") extern c fn OpenDesktopW(*u16 name, u32 flags, i32 inherit, u32 access) : int;
@link("user32") extern c fn SetThreadDesktop(int desk) : i32;
@link("user32") extern c fn GetThreadDesktop(u32 tid) : int;
@link("user32") extern c fn CloseDesktop(int desk) : i32;
@link("user32") extern c fn GetUserObjectInformationW(int obj, i32 index, *u8 info, u32 size, *u32 need) : i32;
@link("user32") extern c fn SendInput(u32 n, *u8 inputs, i32 size) : u32;
@link("user32") extern c fn GetWindowPlacement(int hwnd, *RawPlacement wp) : i32;
@link("user32") extern c fn SetWindowPlacement(int hwnd, *RawPlacement wp) : i32;
@link("user32") extern c fn SetProcessDpiAwarenessContext(int ctx) : i32;
@link("user32") extern c fn SetThreadDpiAwarenessContext(int ctx) : int;
@link("user32") extern c fn GetDpiForWindow(int hwnd) : u32;
@link("user32") extern c fn GetDpiForSystem() : u32;
@link("kernel32") extern c fn GetCurrentThreadId() : u32;

// Desktop access rights (winuser.h)
const DESKTOP_READOBJECTS = 1;
const DESKTOP_CREATEWINDOW = 2;
const DESKTOP_HOOKCONTROL = 8;
const DESKTOP_JOURNALPLAYBACK = 32;
const DESKTOP_ENUMERATE = 64;
const DESKTOP_WRITEOBJECTS = 128;
const DESKTOP_SWITCHDESKTOP = 256;
const GENERIC_ALL = 268435456;      // 0x10000000
const DF_ALLOWOTHERACCOUNTHOOK = 1;

// Desktop is an open desktop. Close it with close() (not the thread's
// own, from threadDesktop).
struct Desktop {
    priv int h;
    priv bool owned;
}

// openInputDesktop opens the desktop that receives input now: Default, or
// Winlogon while the lock or UAC screen shows (which needs SYSTEM).
fn openInputDesktop(int access = GENERIC_ALL) : Desktop ! WinError unsafe {
    let h = OpenInputDesktop(u32(DF_ALLOWOTHERACCOUNTHOOK), 0, u32.wrap(access));
    if h == 0 { return lastError("OpenInputDesktop"); }
    Desktop { h: h, owned: true }
}

// openDesktop opens a desktop of this window station by name ("Default",
// "Winlogon").
fn openDesktop(view str name, int access = GENERIC_ALL) : Desktop ! WinError unsafe {
    let w = wide(name);
    let h = OpenDesktopW(w.asSlice().data(), u32(DF_ALLOWOTHERACCOUNTHOOK), 0, u32.wrap(access));
    if h == 0 { return lastError("OpenDesktopW {name}"); }
    Desktop { h: h, owned: true }
}

// threadDesktop is the calling OS thread's desktop (not to be closed).
fn threadDesktop() : Desktop ! WinError unsafe {
    let h = GetThreadDesktop(GetCurrentThreadId());
    if h == 0 { return lastError("GetThreadDesktop"); }
    Desktop { h: h, owned: false }
}

impl Desktop {
    fn handle(view self) : int { self.h }

    // name is the desktop's name (UOI_NAME): "Default", "Winlogon", ...
    fn name(view self) : str ! WinError unsafe {
        var [128]u16 buf;
        var u32 need = 0;
        if GetUserObjectInformationW(self.h, 2, mem.cast<u8>(mem.addr(buf)), 256, mem.addr(need)) == 0 { return lastError("GetUserObjectInformationW"); }
        fromWideZ(mem.cast<u16>(mem.addr(buf)))
    }

    // setThread puts the calling OS thread on this desktop
    // (SetThreadDesktop); it fails while the thread has windows or hooks.
    fn setThread(view self) : void ! WinError unsafe {
        if SetThreadDesktop(self.h) == 0 { return lastError("SetThreadDesktop"); }
    }

    fn close(view self) unsafe {
        if self.owned && self.h != 0 { CloseDesktop(self.h); }
    }

    fn format(view self, ref StrBuf b, str spec) { ref b.write("Desktop"); }
}

// ---------------------------------------------------------------- input

// MOUSEINPUT.dwFlags
const MOUSEEVENTF_MOVE = 1;
const MOUSEEVENTF_LEFTDOWN = 2;
const MOUSEEVENTF_LEFTUP = 4;
const MOUSEEVENTF_RIGHTDOWN = 8;
const MOUSEEVENTF_RIGHTUP = 16;
const MOUSEEVENTF_MIDDLEDOWN = 32;
const MOUSEEVENTF_MIDDLEUP = 64;
const MOUSEEVENTF_XDOWN = 128;
const MOUSEEVENTF_XUP = 256;
const MOUSEEVENTF_WHEEL = 2048;
const MOUSEEVENTF_HWHEEL = 4096;
const MOUSEEVENTF_MOVE_NOCOALESCE = 8192;
const MOUSEEVENTF_VIRTUALDESK = 16384;
const MOUSEEVENTF_ABSOLUTE = 32768;
const WHEEL_DELTA = 120;
// KEYBDINPUT.dwFlags
const KEYEVENTF_EXTENDEDKEY = 1;
const KEYEVENTF_KEYUP = 2;
const KEYEVENTF_UNICODE = 4;
const KEYEVENTF_SCANCODE = 8;

// Input is one synthesized event, an INPUT: a mouse event (dx and dy
// relative, or 0..65535 across the screen with MOUSEEVENTF_ABSOLUTE; data
// is the wheel's movement or the X button) or a key (a virtual-key code,
// or a scan code or UTF-16 unit with the flag that says so).
enum Input {
    Mouse(int dx, int dy, int data, int flags),
    Key(int vk, int scan, int flags),
}

// mouseMove moves the pointer by (dx, dy) mickeys.
fn mouseMove(int dx, int dy) : Input { Input.Mouse(dx, dy, 0, MOUSEEVENTF_MOVE) }

// mouseMoveTo moves the pointer to (x, y) in 0..65535 across the virtual
// desktop (all monitors).
fn mouseMoveTo(int x, int y) : Input { Input.Mouse(x, y, 0, MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK) }

// mouseWheel turns the wheel by clicks (WHEEL_DELTA each; up is positive).
fn mouseWheel(int clicks) : Input { Input.Mouse(0, 0, clicks * WHEEL_DELTA, MOUSEEVENTF_WHEEL) }

// keyEvent presses (down) or releases a virtual key.
fn keyEvent(int vk, bool down) : Input { Input.Key(vk, 0, down ? 0 : KEYEVENTF_KEYUP) }

// unicodeKey types one UTF-16 code unit (KEYEVENTF_UNICODE).
fn unicodeKey(int unit, bool down) : Input { Input.Key(0, unit, KEYEVENTF_UNICODE | (down ? 0 : KEYEVENTF_KEYUP)) }

// sendInput synthesizes the events in order (SendInput) into the input
// desktop, which must be the calling thread's. It returns how many went
// in; UIPI blocks input to windows of a higher integrity level.
fn sendInput(view List<Input> inputs) : int ! WinError unsafe {
    if inputs.isEmpty() { return 0; }
    // INPUT: type at 0, the union at 8; 40 bytes on x64
    let n = inputs.len();
    let p = mem.allocZeroed<u8>(n * 40);
    for i, e in inputs {
        let q = mem.offset(p, i * 40);
        match e {
            Mouse(dx, dy, data, flags) => {
                mem.cast<u32>(q)[0] = 0;
                mem.cast<i32>(mem.offset(q, 8))[0] = i32.wrap(dx);
                mem.cast<i32>(mem.offset(q, 12))[0] = i32.wrap(dy);
                mem.cast<u32>(mem.offset(q, 16))[0] = u32.wrap(data);
                mem.cast<u32>(mem.offset(q, 20))[0] = u32.wrap(flags);
            },
            Key(vk, scan, flags) => {
                mem.cast<u32>(q)[0] = 1;
                mem.cast<u16>(mem.offset(q, 8))[0] = u16.wrap(vk);
                mem.cast<u16>(mem.offset(q, 10))[0] = u16.wrap(scan);
                mem.cast<u32>(mem.offset(q, 12))[0] = u32.wrap(flags);
            },
        }
    }
    let got = int(SendInput(u32.wrap(n), p, 40));
    mem.free(p);
    if got == 0 { return lastError("SendInput"); }
    got
}

// ---------------------------------------------------------------- windows

// Rect is a RECT: edges in pixels, right and bottom exclusive.
struct Rect {
    i32 left = 0;
    i32 top = 0;
    i32 right = 0;
    i32 bottom = 0;
}

// ShowWindow commands, as WindowPlacement.showCmd
const SW_HIDE = 0;
const SW_SHOWNORMAL = 1;
const SW_SHOWMINIMIZED = 2;
const SW_SHOWMAXIMIZED = 3;
const SW_SHOWNOACTIVATE = 4;
const SW_SHOW = 5;
const SW_MINIMIZE = 6;
const SW_SHOWMINNOACTIVE = 7;
const SW_SHOWNA = 8;
const SW_RESTORE = 9;

// WindowPlacement is where a window is shown, minimized and maximized, and
// its restored rectangle (WINDOWPLACEMENT), in workspace coordinates.
struct WindowPlacement {
    int flags = 0;          // WPF_*
    int showCmd = SW_SHOWNORMAL;
    int minX = 0;
    int minY = 0;
    int maxX = 0;
    int maxY = 0;
    Rect normal = Rect {};
}

struct RawPlacement {
    u32 length = 44;
    u32 flags = 0;
    u32 showCmd = 0;
    [4]i32 minMax = [0, 0, 0, 0];
    Rect normal = Rect {};
}

comptime assert sizeof(RawPlacement) == 44;
comptime assert sizeof(Rect) == 16;

// windowPlacement reads a window's placement (GetWindowPlacement).
fn windowPlacement(int hwnd) : WindowPlacement ! WinError unsafe {
    var r = RawPlacement {};
    if GetWindowPlacement(hwnd, mem.addr(r)) == 0 { return lastError("GetWindowPlacement"); }
    WindowPlacement { flags: int(r.flags), showCmd: int(r.showCmd), minX: int(r.minMax[0]), minY: int(r.minMax[1]), maxX: int(r.minMax[2]), maxY: int(r.minMax[3]), normal: r.normal }
}

// setWindowPlacement shows, minimizes, maximizes or restores a window and
// sets its restored rectangle (SetWindowPlacement).
fn setWindowPlacement(int hwnd, view WindowPlacement wp) : void ! WinError unsafe {
    var r = RawPlacement { flags: u32.wrap(wp.flags), showCmd: u32.wrap(wp.showCmd), normal: wp.normal };
    r.minMax[0] = i32.wrap(wp.minX);
    r.minMax[1] = i32.wrap(wp.minY);
    r.minMax[2] = i32.wrap(wp.maxX);
    r.minMax[3] = i32.wrap(wp.maxY);
    if SetWindowPlacement(hwnd, mem.addr(r)) == 0 { return lastError("SetWindowPlacement"); }
}

// ---------------------------------------------------------------- DPI

// DpiAwareness is a DPI_AWARENESS_CONTEXT: how Windows scales what a
// process or thread draws.
enum DpiAwareness { Unaware, SystemAware, PerMonitor, PerMonitorV2, UnawareGdiScaled }

fn dpiContext(DpiAwareness a) : int {
    match a {
        Unaware => -1,
        SystemAware => -2,
        PerMonitor => -3,
        PerMonitorV2 => -4,
        UnawareGdiScaled => -5,
    }
}

// setProcessDpiAwareness sets the process's default awareness, before it
// makes windows (SetProcessDpiAwarenessContext); once set, it cannot
// change (error 5).
fn setProcessDpiAwareness(DpiAwareness a) : void ! WinError unsafe {
    if SetProcessDpiAwarenessContext(dpiContext(a)) == 0 { return lastError("SetProcessDpiAwarenessContext"); }
}

// setThreadDpiAwareness sets the calling OS thread's awareness and returns
// the previous context (an opaque value; 0 when the call failed), which
// restoreThreadDpiAwareness puts back.
fn setThreadDpiAwareness(DpiAwareness a) : int unsafe { SetThreadDpiAwarenessContext(dpiContext(a)) }

fn restoreThreadDpiAwareness(int previous) unsafe {
    if previous != 0 { SetThreadDpiAwarenessContext(previous); }
}

// dpiForWindow is a window's DPI (96 is 100%); 0 for a bad window.
fn dpiForWindow(int hwnd) : int unsafe { int(GetDpiForWindow(hwnd)) }

// dpiForSystem is the system DPI, as a system-aware thread sees it.
fn dpiForSystem() : int unsafe { int(GetDpiForSystem()) }
