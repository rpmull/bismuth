// Wintun (https://www.wintun.net): the TUN driver WireGuard uses on
// Windows. wintun.dll is loaded at run time, from the program's directory
// or System32 only (no DLL search path, against planted DLLs), and its
// functions bound by name. Creating an adapter needs administrator rights.
//
//   let wt = windows.loadWintun()?;
//   let ad = wt.createAdapter("phosphorus", "Phosphorus", "{6b2f1a52-0b5d-4c33-9e37-2d1c4b9f7a10}")?;
//   defer ad.close();
//   let s = ad.startSession(4194304)?;      // a 4 MiB ring
//   defer s.end();
//   var pkt = List<u8>();
//   while s.read(ref pkt, 1000)? { ... }   // one IP packet each time

@link("kernel32") extern c fn LoadLibraryExW(*u16 name, int file, u32 flags) : *u8;
@link("kernel32") extern c fn GetProcAddress(*u8 module, *u8 name) : *u8;
@link("kernel32") extern c fn FreeLibrary(*u8 module) : i32;

type WintunCreateAdapterFn = extern c fn(*u16, *u16, *u8) : *u8;
type WintunOpenAdapterFn = extern c fn(*u16) : *u8;
type WintunCloseAdapterFn = extern c fn(*u8);
type WintunDeleteDriverFn = extern c fn() : i32;
type WintunGetAdapterLuidFn = extern c fn(*u8, *u64);
type WintunGetRunningDriverVersionFn = extern c fn() : u32;
type WintunSetLoggerFn = extern c fn(*u8);
type WintunStartSessionFn = extern c fn(*u8, u32) : *u8;
type WintunEndSessionFn = extern c fn(*u8);
type WintunGetReadWaitEventFn = extern c fn(*u8) : int;
type WintunReceivePacketFn = extern c fn(*u8, *u32) : *u8;
type WintunReleaseReceivePacketFn = extern c fn(*u8, *u8);
type WintunAllocateSendPacketFn = extern c fn(*u8, u32) : *u8;
type WintunSendPacketFn = extern c fn(*u8, *u8);

// The ring capacity startSession takes: a power of two in this range.
const WINTUN_MIN_RING_CAPACITY = 131072;
const WINTUN_MAX_RING_CAPACITY = 67108864;
const WINTUN_MAX_PACKET = 65535;

// WintunFns: the library and its functions, shared by every handle.
struct WintunFns {
    *u8                              lib;
    WintunCreateAdapterFn            createAdapter;
    WintunOpenAdapterFn              openAdapter;
    WintunCloseAdapterFn             closeAdapter;
    WintunDeleteDriverFn             deleteDriver;
    WintunGetAdapterLuidFn           getAdapterLuid;
    WintunGetRunningDriverVersionFn  getRunningDriverVersion;
    WintunSetLoggerFn                setLogger;
    WintunStartSessionFn             startSession;
    WintunEndSessionFn               endSession;
    WintunGetReadWaitEventFn         getReadWaitEvent;
    WintunReceivePacketFn            receivePacket;
    WintunReleaseReceivePacketFn     releaseReceivePacket;
    WintunAllocateSendPacketFn       allocateSendPacket;
    WintunSendPacketFn               sendPacket;
}

// Wintun is the loaded wintun.dll. It stays loaded for the life of the
// program.
struct Wintun {
    priv *WintunFns f;
}

fn wintunSym(*u8 lib, str name, ref str missing) : *u8 unsafe {
    let p = GetProcAddress(lib, name.cstr());
    if mem.isNull(p) && missing.isEmpty() { missing = name; }
    p
}

// loadWintun loads wintun.dll ("wintun.dll": beside the program, else in
// System32; or a full path) and binds its functions.
fn loadWintun(str path = "wintun.dll") : Wintun ! WinError unsafe {
    let w = wide(path);
    // LOAD_LIBRARY_SEARCH_APPLICATION_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32
    let lib = LoadLibraryExW(w.asSlice().data(), 0, 2560);
    if mem.isNull(lib) { return lastError("LoadLibraryExW {path}"); }
    var missing = "";
    let fns = WintunFns {
        lib: lib,
        createAdapter: core.bitcast<WintunCreateAdapterFn>(wintunSym(lib, "WintunCreateAdapter", ref missing)),
        openAdapter: core.bitcast<WintunOpenAdapterFn>(wintunSym(lib, "WintunOpenAdapter", ref missing)),
        closeAdapter: core.bitcast<WintunCloseAdapterFn>(wintunSym(lib, "WintunCloseAdapter", ref missing)),
        deleteDriver: core.bitcast<WintunDeleteDriverFn>(wintunSym(lib, "WintunDeleteDriver", ref missing)),
        getAdapterLuid: core.bitcast<WintunGetAdapterLuidFn>(wintunSym(lib, "WintunGetAdapterLUID", ref missing)),
        getRunningDriverVersion: core.bitcast<WintunGetRunningDriverVersionFn>(wintunSym(lib, "WintunGetRunningDriverVersion", ref missing)),
        setLogger: core.bitcast<WintunSetLoggerFn>(wintunSym(lib, "WintunSetLogger", ref missing)),
        startSession: core.bitcast<WintunStartSessionFn>(wintunSym(lib, "WintunStartSession", ref missing)),
        endSession: core.bitcast<WintunEndSessionFn>(wintunSym(lib, "WintunEndSession", ref missing)),
        getReadWaitEvent: core.bitcast<WintunGetReadWaitEventFn>(wintunSym(lib, "WintunGetReadWaitEvent", ref missing)),
        receivePacket: core.bitcast<WintunReceivePacketFn>(wintunSym(lib, "WintunReceivePacket", ref missing)),
        releaseReceivePacket: core.bitcast<WintunReleaseReceivePacketFn>(wintunSym(lib, "WintunReleaseReceivePacket", ref missing)),
        allocateSendPacket: core.bitcast<WintunAllocateSendPacketFn>(wintunSym(lib, "WintunAllocateSendPacket", ref missing)),
        sendPacket: core.bitcast<WintunSendPacketFn>(wintunSym(lib, "WintunSendPacket", ref missing)),
    };
    if !missing.isEmpty() {
        FreeLibrary(lib);
        return winErr("GetProcAddress {missing} in {path}", ERROR_PROC_NOT_FOUND);
    }
    let f = mem.alloc<WintunFns>(1);
    mem.write(f, 0, fns);
    Wintun { f: f }
}

// parseGuid reads "{xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx}" (braces
// optional) into the 16 bytes of a Windows GUID: Data1, Data2 and Data3
// little-endian, Data4 as written.
fn parseGuid(view str s) : List<u8> ! WinError {
    var t = s;
    if t.startsWith("\{") && t.endsWith("}") { t = t.sub(1, t.len() - 1); }
    let bad = winErr("bad GUID \"{s}\"", ERROR_INVALID_PARAMETER);
    if t.len() != 36 { return bad; }
    var hex = List<int>();
    var i = 0;
    while i < 36 {
        let c = int(t.byteAt(i));
        if i == 8 || i == 13 || i == 18 || i == 23 {
            if c != 45 { return bad; }
        } else if c >= 48 && c <= 57 {
            ref hex.push(c - 48);
        } else if c >= 97 && c <= 102 {
            ref hex.push(c - 87);
        } else if c >= 65 && c <= 70 {
            ref hex.push(c - 55);
        } else {
            return bad;
        }
        i += 1;
    }
    var bytes = List<u8>();
    for k in 0..16 { ref bytes.push(u8(hex[k * 2] * 16 + hex[k * 2 + 1])); }
    // Data1 (4 bytes), Data2 and Data3 (2 each) are stored little-endian
    var out = List<u8>();
    for k in [3, 2, 1, 0, 5, 4, 7, 6] { ref out.push(bytes[k]); }
    for k in 8..16 { ref out.push(bytes[k]); }
    out
}

// The logger callback wintun.dll calls: its messages go to stderr.
export c fn bicWintunLog(i32 level, u64 timestamp, *u16 message) unsafe {
    let what = level == 0 ? "info" : (level == 1 ? "warning" : "error");
    eprint("wintun {what}: {fromWideZ(message)}");
}

impl Wintun {
    // createAdapter creates an adapter (and installs the driver if it is
    // not). guid "" lets Wintun pick one; a fixed GUID per adapter keeps
    // Windows from treating each run as a new network.
    fn createAdapter(view self, str name, str tunnelType = "Bismuth", str guid = "") : WintunAdapter ! WinError unsafe {
        let wn = wide(name);
        let wt = wide(tunnelType);
        var g = List<u8>();
        if !guid.isEmpty() { g = parseGuid(guid)?; }
        let h = self.f[0].createAdapter(wn.asSlice().data(), wt.asSlice().data(), guid.isEmpty() ? mem.null<u8>() : g.asSlice().data());
        if mem.isNull(h) { return lastError("WintunCreateAdapter {name}"); }
        WintunAdapter { f: self.f, h: h, name: name }
    }

    // openAdapter opens an adapter created before, by name.
    fn openAdapter(view self, str name) : WintunAdapter ! WinError unsafe {
        let wn = wide(name);
        let h = self.f[0].openAdapter(wn.asSlice().data());
        if mem.isNull(h) { return lastError("WintunOpenAdapter {name}"); }
        WintunAdapter { f: self.f, h: h, name: name }
    }

    // driverVersion is the loaded driver's version (major << 16 | minor),
    // or 0 when none is loaded.
    fn driverVersion(view self) : int unsafe { int(self.f[0].getRunningDriverVersion()) }

    // deleteDriver removes the driver when no adapter uses it any more.
    fn deleteDriver(view self) : void ! WinError unsafe {
        if self.f[0].deleteDriver() == 0 { return lastError("WintunDeleteDriver"); }
    }

    // logToStderr sends Wintun's log messages to stderr (they are
    // dropped otherwise).
    fn logToStderr(view self) unsafe {
        core.markThreaded();     // the driver logs from its own threads
        self.f[0].setLogger(core.fnAddr(bicWintunLog));
    }
}

// WintunAdapter is a Wintun network adapter. Close it with close(): an
// adapter this program created is removed then.
struct WintunAdapter {
    priv *WintunFns f;
    priv *u8        h;
    priv str        name;
}

impl WintunAdapter {
    fn name(view self) : str { self.name }

    // luid is the adapter's NET_LUID, which the IP Helper functions take
    // (Adapter.luid in adapters()).
    fn luid(view self) : u64 unsafe {
        var u64 l = 0;
        self.f[0].getAdapterLuid(self.h, mem.addr(l));
        l
    }

    // startSession starts passing packets, through rings of capacity
    // bytes (a power of two from 128 KiB to 64 MiB).
    fn startSession(view self, int capacity = 4194304) : WintunSession ! WinError unsafe {
        if capacity < WINTUN_MIN_RING_CAPACITY || capacity > WINTUN_MAX_RING_CAPACITY || (capacity & (capacity - 1)) != 0 {
            return winErr("WintunStartSession: capacity {capacity} is not a power of two from 128 KiB to 64 MiB", ERROR_INVALID_PARAMETER);
        }
        let s = self.f[0].startSession(self.h, u32.wrap(capacity));
        if mem.isNull(s) { return lastError("WintunStartSession {self.name}"); }
        WintunSession { f: self.f, s: s, ev: self.f[0].getReadWaitEvent(s) }
    }

    fn close(view self) unsafe {
        if !mem.isNull(self.h) { self.f[0].closeAdapter(self.h); }
    }

    fn format(view self, ref StrBuf b, str spec) { ref b.write("WintunAdapter({self.name})"); }
}

// WintunSession passes packets to and from an adapter. End it with end().
struct WintunSession {
    priv *WintunFns f;
    priv *u8        s;
    priv int        ev;
}

impl WintunSession {
    // readWaitEvent is the event that is signalled when packets wait to be
    // received, for WaitForMultipleObjects.
    fn readWaitEvent(view self) : int { self.ev }

    // receive takes the next packet into buf (replacing its contents)
    // without waiting: false when none is waiting.
    fn receive(view self, ref List<u8> buf) : bool ! WinError unsafe {
        var u32 size = 0;
        let p = self.f[0].receivePacket(self.s, mem.addr(size));
        if mem.isNull(p) {
            let e = int(GetLastError());
            if e == ERROR_NO_MORE_ITEMS { return false; }
            return winErr("WintunReceivePacket", e);   // ERROR_HANDLE_EOF: the session ended
        }
        let n = int(size);
        ref buf.clear();
        ref buf.reserve(n);
        let cap = buf.capacity();
        let d = buf.asSlice().data();
        memcpy(d, p, n);
        self.f[0].releaseReceivePacket(self.s, p);
        mem.write(mem.addr(buf), 0, List<u8>.fromRaw(d, n, cap));
        true
    }

    // read waits up to timeoutMs milliseconds (-1: no limit) for a packet
    // and takes it into buf: false on a timeout.
    fn read(view self, ref List<u8> buf, int timeoutMs = -1) : bool ! WinError unsafe {
        let deadline = timeoutMs < 0 ? 0 : uptimeMs() + timeoutMs;
        loop {
            if self.receive(ref buf)? { return true; }
            var wait = u32.wrap(INFINITE_WAIT);
            if timeoutMs >= 0 {
                let left = deadline - uptimeMs();
                if left <= 0 { return false; }
                wait = u32.wrap(left);
            }
            let r = int(WaitForSingleObject(self.ev, wait));
            if r != WAIT_OBJECT_0 && r != WAIT_TIMEOUT { return lastError("WaitForSingleObject(Wintun read event)"); }
        }
    }

    // send queues one packet to the adapter. It fails with
    // ERROR_BUFFER_OVERFLOW while the ring is full.
    fn send(view self, view List<u8> packet) : void ! WinError unsafe {
        let n = packet.len();
        if n == 0 || n > WINTUN_MAX_PACKET { return winErr("WintunAllocateSendPacket: {n} bytes", ERROR_INVALID_PARAMETER); }
        let p = self.f[0].allocateSendPacket(self.s, u32.wrap(n));
        if mem.isNull(p) { return lastError("WintunAllocateSendPacket"); }
        memcpy(p, packet.asSlice().data(), n);
        self.f[0].sendPacket(self.s, p);
    }

    fn end(view self) unsafe {
        if !mem.isNull(self.s) { self.f[0].endSession(self.s); }
    }
}
