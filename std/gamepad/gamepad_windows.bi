// gamepad on Windows: XInput, loaded at run time (xinput1_4.dll, Windows 8
// and later, else xinput9_1_0.dll). XInput has four user slots and no
// device notifications, so each pump reads the connected slots, and the
// empty ones once a second: reading an empty slot is slow, the reason
// Microsoft advises against it every frame. XInputGetStateEx (ordinal 100
// of xinput1_4) is used where present, as it also reports the Guide
// button. Rumble has no duration in XInput, so pumps stop the motors when
// it runs out.

import std.interop.dl;

@link("kernel32") @cname("GetProcAddress") extern c fn xiProcAddress(*u8 module, *u8 name) : *u8;

// XINPUT_STATE, with the reserved word XInputGetStateEx also writes
struct XInputStateEx {
    XInputState s;
    u32 reserved;
}

// XINPUT_VIBRATION
struct Vibration {
    u16 low;
    u16 high;
}

type XInputGetState = extern c fn(u32, *XInputStateEx) : u32;
type XInputSetState = extern c fn(u32, *Vibration) : u32;

const PLATFORM = "Windows";
const XUSER_MAX_COUNT = 4;
const PROBE_NS = 1000000000;

struct Sys {
    *u8 lib;
    XInputGetState getState;
    XInputSetState setState;
    bool ex;              // getState is XInputGetStateEx
    [4]int pad;           // the pad number in each user slot, -1 when empty
    [4]u32 packet;        // the last packet number read from each slot
    int nextProbe;        // core.nowNanos() of the next read of the empty slots
}

fn sysZero() : Sys unsafe {
    let n = mem.null<u8>();
    Sys {
        lib: n,
        getState: core.bitcast<XInputGetState>(n),
        setState: core.bitcast<XInputSetState>(n),
        ex: false,
        pad: [-1, -1, -1, -1],
        packet: [0, 0, 0, 0],
        nextProbe: 0,
    }
}

fn sysOpen(*Hub s) : void ! GamepadError unsafe {
    var lib = dl.open("xinput1_4.dll");
    if lib == null { lib = dl.open("xinput9_1_0.dll"); }
    if lib == null { return GamepadError.Unsupported("XInput is not installed (xinput1_4.dll, xinput9_1_0.dll)"); }
    let l = lib;
    let get = l.sym("XInputGetState");
    let set = l.sym("XInputSetState");
    if mem.isNull(get) || mem.isNull(set) {
        l.close();
        return GamepadError.Failed("XInput lacks XInputGetState");
    }
    s[0].sys.lib = l.handle;
    s[0].sys.getState = core.bitcast<XInputGetState>(get);
    s[0].sys.setState = core.bitcast<XInputSetState>(set);
    let ex = xiProcAddress(l.handle, core.bitcast<*u8>(100));   // MAKEINTRESOURCE(100)
    if !mem.isNull(ex) {
        s[0].sys.getState = core.bitcast<XInputGetState>(ex);
        s[0].sys.ex = true;
    }
    sysPump(s);
}

fn sysBackend(*Hub s) : str { "xinput" }

fn sysPump(*Hub s) unsafe {
    let now = core.nowNanos();
    let probe = now >= s[0].sys.nextProbe;
    if probe { s[0].sys.nextProbe = now + PROBE_NS; }
    var st = XInputStateEx { s: xinputZero(), reserved: 0 };
    for i in 0..XUSER_MAX_COUNT {
        let pad = s[0].sys.pad[i];
        if pad < 0 && !probe { continue; }
        let r = s[0].sys.getState(u32(i), mem.addr(st));
        if r != 0 {
            // ERROR_DEVICE_NOT_CONNECTED
            if pad >= 0 {
                disconnect(s, pad);
                s[0].sys.pad[i] = -1;
            }
            continue;
        }
        if pad < 0 {
            let slot = claim(s);
            if slot < 0 { continue; }
            s[0].sys.pad[i] = slot;
            s[0].sys.packet[i] = st.s.packet;
            connect(s, slot, "XInput Controller #{i + 1}", "xinput", true, fromXInput(st.s));
            continue;
        }
        if st.s.packet != s[0].sys.packet[i] {
            s[0].sys.packet[i] = st.s.packet;
            report(s, pad, fromXInput(st.s));
        }
        let until = s[0].pads[pad].rumbleUntil;
        if until != 0 && now >= until {
            var v = Vibration { low: 0, high: 0 };
            s[0].sys.setState(u32(i), mem.addr(v));
            s[0].pads[pad].rumbleUntil = 0;
        }
    }
}

fn userOf(*Hub s, int pad) : int unsafe {
    for i in 0..XUSER_MAX_COUNT { if s[0].sys.pad[i] == pad { return i; } }
    -1
}

fn sysRumble(*Hub s, int pad, int low, int high, int nanos) : bool unsafe {
    let i = userOf(s, pad);
    if i < 0 { return false; }
    let stop = (low == 0 && high == 0) || nanos <= 0;
    var v = Vibration { low: stop ? 0 : u16.wrap(low), high: stop ? 0 : u16.wrap(high) };
    if s[0].sys.setState(u32(i), mem.addr(v)) != 0 { return false; }
    s[0].pads[pad].rumbleUntil = stop ? 0 : core.nowNanos() + nanos;
    true
}

fn sysClose(*Hub s) unsafe {
    if mem.isNull(s[0].sys.lib) { return; }
    for i in 0..XUSER_MAX_COUNT {
        if s[0].sys.pad[i] >= 0 {
            var v = Vibration { low: 0, high: 0 };
            s[0].sys.setState(u32(i), mem.addr(v));
        }
    }
    dl.Lib { handle: s[0].sys.lib }.close();
}
