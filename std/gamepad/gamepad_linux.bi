// gamepad on Linux: evdev. Every /dev/input/event* node with joystick or
// gamepad buttons is a pad; its capabilities come from the EVIOCG* ioctls,
// its mapping from the GameControllerDB lines (mapping.bi) or, failing
// that, its key codes (evdev.bi). New nodes are noticed with inotify on
// /dev/input, or by listing it once a second where inotify can't watch
// it; a pad whose node goes away (ENODEV) disconnects. Rumble is an
// FF_RUMBLE effect, where the driver has one.
//
// Reading the nodes needs the permissions that logind (the uaccess tag)
// gives the seat's user for joysticks, or membership of the input group.

import std.io.fs;

@cname("open") extern c fn gpOpen(*u8 path, i32 flags, i32 mode) : i32;
@cname("close") extern c fn gpClose(i32 fd) : i32;
@cname("read") extern c fn gpRead(i32 fd, *u8 buf, int n) : int;
@cname("write") extern c fn gpWrite(i32 fd, *u8 buf, int n) : int;
@cname("ioctl") extern c fn gpIoctl(i32 fd, u64 req, ...) : i32;
@cname("inotify_init1") extern c fn gpInotifyInit(i32 flags) : i32;
@cname("inotify_add_watch") extern c fn gpInotifyAddWatch(i32 fd, *u8 path, u32 mask) : i32;

const PLATFORM = "Linux";

const O_RDONLY = 0;
const O_RDWR = 2;
const O_NONBLOCK = 2048;
const O_CLOEXEC = 524288;
const EAGAIN = 11;
const IN_ATTRIB = 4;
const IN_MOVED_TO = 128;
const IN_CREATE = 256;
const IN_DELETE = 512;
const FF_RUMBLE = 80;          // 0x50
const RESCAN_NS = 1000000000;

// struct input_event on 64-bit Linux
struct InputEvent {
    i64 sec;
    i64 usec;
    u16 kind;
    u16 code;
    i32 value;
}

comptime assert sizeof(InputEvent) == 24;

// struct input_id
struct InputId {
    u16 bus;
    u16 vendor;
    u16 product;
    u16 version;
}

// struct input_absinfo
struct AbsInfoC {
    i32 value;
    i32 min;
    i32 max;
    i32 fuzz;
    i32 flat;
    i32 resolution;
}

// struct ff_effect with the ff_rumble_effect member of its union (which
// starts at 16, the union holding a pointer)
struct FfEffect {
    u16 kind;
    i16 id;
    u16 direction;
    u16 triggerButton;
    u16 triggerInterval;
    u16 length;          // ms
    u16 delay;
    u16 pad;
    u16 strong;
    u16 weak;
    [28]u8 rest;
}

comptime assert sizeof(FfEffect) == 48;

struct Dev {
    i32 fd;
    str node;            // "event5"
    int pad;             // its pad number
    int effect;          // the uploaded rumble effect's id, -1 before one
    Evdev ev;
}

struct Sys {
    i32 inotify;         // -1: list /dev/input every RESCAN_NS instead
    int nextScan;
    List<*Dev> devs;
    List<str> skip;      // nodes that are not gamepads
}

fn sysZero() : Sys { Sys { inotify: -1, nextScan: 0, devs: List<*Dev>(), skip: List<str>() } }

// ioc is _IOC(dir, 'E', nr, size) from asm-generic/ioctl.h (x86-64 and arm64).
fn ioc(int dir, int nr, int size) : u64 { u64.wrap((dir << 30) | (size << 16) | (69 << 8) | nr) }

fn evRead(int nr, int size) : u64 { ioc(2, nr, size) }

fn errno() : int unsafe { int(core.errnoPtr()[0]) }

fn sysOpen(*Hub s) : void ! GamepadError unsafe {
    let fd = gpInotifyInit(i32(O_NONBLOCK | O_CLOEXEC));
    if fd >= 0 {
        if gpInotifyAddWatch(fd, "/dev/input".cstr(), u32(IN_CREATE | IN_ATTRIB | IN_DELETE | IN_MOVED_TO)) >= 0 {
            s[0].sys.inotify = fd;
        } else {
            gpClose(fd);
        }
    }
    scan(s);
    s[0].sys.nextScan = core.nowNanos() + RESCAN_NS;
}

fn sysBackend(*Hub s) : str { "evdev" }

fn isOpen(*Hub s, str node) : bool unsafe {
    for d in s[0].sys.devs { if d[0].node == node { return true; } }
    false
}

// scan probes the event nodes that are not open or known to be something
// else, and forgets skipped nodes that are gone.
fn scan(*Hub s) unsafe {
    let names = fs.listDir("/dev/input").or(List<str>());
    var List<str> keep = [];
    for n in s[0].sys.skip { if names.contains(n) { ref keep.push(n); } }
    s[0].sys.skip = keep;
    for n in names {
        if n.startsWith("event") && !isOpen(s, n) && !s[0].sys.skip.contains(n) { probe(s, n); }
    }
}

fn bitSet(*u8 bits, int i) : bool unsafe { (int(bits[i / 8]) & (1 << (i % 8))) != 0 }

// probe opens a node and keeps it when it is a gamepad. A node that can't
// be opened (yet: udev may not have set its permissions) is tried again
// on its next inotify event or rescan.
fn probe(*Hub s, str node) unsafe {
    let path = "/dev/input/{node}";
    var fd = gpOpen(path.cstr(), i32(O_RDWR | O_NONBLOCK | O_CLOEXEC), 0);
    if fd < 0 { fd = gpOpen(path.cstr(), i32(O_RDONLY | O_NONBLOCK | O_CLOEXEC), 0); }
    if fd < 0 { return; }

    var [256]u8 nameBuf;
    let nb = mem.cast<u8>(mem.addr(nameBuf));
    nameBuf[0] = 0;
    gpIoctl(fd, evRead(6, 255), nb);                            // EVIOCGNAME
    nameBuf[255] = 0;
    var id = InputId { bus: 0, vendor: 0, product: 0, version: 0 };
    gpIoctl(fd, evRead(2, 8), mem.cast<u8>(mem.addr(id)));      // EVIOCGID
    var [96]u8 keyBits;
    var [8]u8 absBits;
    var [16]u8 ffBits;
    for i in 0..96 { keyBits[i] = 0; }
    for i in 0..8 { absBits[i] = 0; }
    for i in 0..16 { ffBits[i] = 0; }
    let kb = mem.cast<u8>(mem.addr(keyBits));
    let ab = mem.cast<u8>(mem.addr(absBits));
    let fb = mem.cast<u8>(mem.addr(ffBits));
    gpIoctl(fd, evRead(32 + EV_KEY, 96), kb);                   // EVIOCGBIT(EV_KEY)
    gpIoctl(fd, evRead(32 + EV_ABS, 8), ab);
    gpIoctl(fd, evRead(32 + EV_FF, 16), fb);

    var info = DeviceInfo {
        name: core.strFromBytes(nb, core.strlen(nb)),
        bus: int(id.bus), vendor: int(id.vendor), product: int(id.product), version: int(id.version),
        keys: List<int>(), abs: List<AbsInfo>(),
    };
    for c in 0..KEY_CNT { if bitSet(kb, c) { ref info.keys.push(c); } }
    if !isGamepad(info) {
        gpClose(fd);
        ref s[0].sys.skip.push(node);
        return;
    }
    for c in 0..ABS_CNT {
        if bitSet(ab, c) {
            var a = AbsInfoC { value: 0, min: 0, max: 0, fuzz: 0, flat: 0, resolution: 0 };
            if gpIoctl(fd, evRead(64 + c, 24), mem.cast<u8>(mem.addr(a))) >= 0 {
                ref info.abs.push(AbsInfo { code: c, min: int(a.min), max: int(a.max), value: int(a.value) });
            }
        }
    }
    let slot = claim(s);
    if slot < 0 {
        gpClose(fd);
        return;
    }
    let guid = guidOf(info);
    let p = mem.alloc<Dev>(1);
    mem.write(p, 0, Dev { fd: fd, node: node, pad: slot, effect: -1, ev: Evdev.new(info, findMapping(s[0].mappings, guid)) });
    readKeys(p);
    ref p[0].ev.commit();
    ref s[0].sys.devs.push(p);
    connect(s, slot, info.name, guid, bitSet(fb, FF_RUMBLE), p[0].ev.frame());
}

// readKeys sets the buttons held now (EVIOCGKEY).
fn readKeys(*Dev d) unsafe {
    var [96]u8 bits;
    for i in 0..96 { bits[i] = 0; }
    let b = mem.cast<u8>(mem.addr(bits));
    if gpIoctl(d[0].fd, evRead(24, 96), b) < 0 { return; }
    for c in 0..KEY_CNT { ref d[0].ev.setKey(c, bitSet(b, c)); }
}

// resync re-reads a device's whole state after the kernel dropped events.
fn resync(*Dev d) unsafe {
    readKeys(d);
    for c in 0..ABS_CNT {
        var a = AbsInfoC { value: 0, min: 0, max: 0, fuzz: 0, flat: 0, resolution: 0 };
        if gpIoctl(d[0].fd, evRead(64 + c, 24), mem.cast<u8>(mem.addr(a))) >= 0 { ref d[0].ev.setAbs(c, int(a.value)); }
    }
    ref d[0].ev.commit();
    d[0].ev.resync = false;
}

fn dropDev(*Hub s, int i) unsafe {
    let d = s[0].sys.devs[i];
    disconnect(s, d[0].pad);
    gpClose(d[0].fd);
    mem.drop(d, 0);
    mem.free(d);
    ref s[0].sys.devs.remove(i);
}

fn watch(*Hub s) unsafe {
    var [512]u64 buf;
    let p = mem.cast<u8>(mem.addr(buf));
    loop {
        let n = gpRead(s[0].sys.inotify, p, 4096);
        if n <= 0 { break; }
        var off = 0;
        while off + 16 <= n {
            let mask = int(mem.cast<u32>(mem.offset(p, off + 4))[0]);
            let len = int(mem.cast<u32>(mem.offset(p, off + 12))[0]);
            let np = mem.offset(p, off + 16);
            let name = len > 0 ? core.strFromBytes(np, core.strlen(np)) : "";
            off += 16 + len;
            if !name.startsWith("event") { continue; }
            if (mask & IN_DELETE) != 0 {
                let k = s[0].sys.skip.indexOf(name);
                if k != null { ref s[0].sys.skip.remove(k); }
                for i in 0..s[0].sys.devs.len() {
                    if s[0].sys.devs[i][0].node == name {
                        dropDev(s, i);
                        break;
                    }
                }
            } else if !isOpen(s, name) {
                // a new node, or one whose permissions changed
                let k = s[0].sys.skip.indexOf(name);
                if k == null { probe(s, name); }
            }
        }
    }
}

fn sysPump(*Hub s) unsafe {
    if s[0].sys.inotify >= 0 {
        watch(s);
    } else {
        let now = core.nowNanos();
        if now >= s[0].sys.nextScan {
            scan(s);
            s[0].sys.nextScan = now + RESCAN_NS;
        }
    }
    var [64]InputEvent buf;
    let bp = mem.cast<u8>(mem.addr(buf));
    var i = 0;
    while i < s[0].sys.devs.len() {
        let d = s[0].sys.devs[i];
        var gone = false;
        loop {
            let n = gpRead(d[0].fd, bp, 24 * 64);
            if n < 0 {
                gone = errno() != EAGAIN;
                break;
            }
            if n == 0 { break; }
            for k in 0..n / 24 {
                let e = RawEvent { kind: int(buf[k].kind), code: int(buf[k].code), value: int(buf[k].value) };
                if ref d[0].ev.feed(e) { report(s, d[0].pad, d[0].ev.frame()); }
            }
            if d[0].ev.resync {
                resync(d);
                report(s, d[0].pad, d[0].ev.frame());
            }
            if n < 24 * 64 { break; }
        }
        if gone {
            dropDev(s, i);
        } else {
            i += 1;
        }
    }
}

fn devOf(*Hub s, int pad) : *Dev unsafe {
    for d in s[0].sys.devs { if d[0].pad == pad { return d; } }
    mem.null<Dev>()
}

fn playEffect(*Dev d, int value) : bool unsafe {
    var e = InputEvent { sec: 0, usec: 0, kind: u16(EV_FF), code: u16.wrap(d[0].effect), value: i32(value) };
    gpWrite(d[0].fd, mem.cast<u8>(mem.addr(e)), 24) == 24
}

fn sysRumble(*Hub s, int pad, int low, int high, int nanos) : bool unsafe {
    let d = devOf(s, pad);
    if mem.isNull(mem.cast<u8>(d)) { return false; }
    if (low == 0 && high == 0) || nanos <= 0 {
        return d[0].effect < 0 || playEffect(d, 0);
    }
    var ms = nanos / 1000000;
    if ms < 1 { ms = 1; }
    if ms > 65535 { ms = 65535; }
    var [28]u8 rest;
    for i in 0..28 { rest[i] = 0; }
    var eff = FfEffect {
        kind: u16(FF_RUMBLE), id: i16.wrap(d[0].effect), direction: 0, triggerButton: 0, triggerInterval: 0,
        length: u16.wrap(ms), delay: 0, pad: 0, strong: u16.wrap(low), weak: u16.wrap(high), rest: rest,
    };
    // EVIOCSFF uploads the effect, or changes the one already uploaded
    if gpIoctl(d[0].fd, ioc(1, 128, 48), mem.cast<u8>(mem.addr(eff))) < 0 { return false; }
    d[0].effect = int(eff.id);
    playEffect(d, 1)
}

fn sysClose(*Hub s) unsafe {
    for d in s[0].sys.devs {
        if d[0].effect >= 0 {
            playEffect(d, 0);
            gpIoctl(d[0].fd, ioc(1, 129, 4), d[0].effect);           // EVIOCRMFF
        }
        gpClose(d[0].fd);
        mem.drop(d, 0);
        mem.free(d);
    }
    ref s[0].sys.devs.clear();
    if s[0].sys.inotify >= 0 { gpClose(s[0].sys.inotify); }
}
