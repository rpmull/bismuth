// evdev translation: raw Linux input events (linux/input.h) to the
// standard layout. Pure code, shared by every OS so it is tested
// everywhere; gamepad_linux.bi feeds it from /dev/input/event*.
//
// Devices number their buttons, axes and hats as SDL does, so
// GameControllerDB lines apply: buttons are the device's key codes in
// order from BTN_JOYSTICK (0x120) up to KEY_MAX and then from 0, axes its
// absolute axes in code order without the hats, hats the ABS_HAT0X/Y ..
// ABS_HAT3X/Y pairs it has.

const EV_SYN = 0;
const EV_KEY = 1;
const EV_ABS = 3;
const EV_FF = 21;
const SYN_REPORT = 0;
const SYN_DROPPED = 3;
const KEY_CNT = 768;
const ABS_CNT = 64;
const BTN_JOYSTICK = 288;     // 0x120
const ABS_HAT0X = 16;
const MAX_DEV_BUTTONS = 128;

// RawEvent is a struct input_event without its time stamp.
struct RawEvent {
    int kind;
    int code;
    int value;
}

// AbsInfo is one absolute axis of a device: its code and range
// (EVIOCGABS), and its value when the device was opened.
struct AbsInfo {
    int code;
    int min;
    int max;
    int value = 0;
}

// DeviceInfo is what the kernel says about a device (EVIOCGNAME, EVIOCGID,
// EVIOCGBIT): enough to number its inputs and find its mapping.
struct DeviceInfo {
    str name;
    int bus;
    int vendor;
    int product;
    int version;
    List<int> keys;           // its EV_KEY codes
    List<AbsInfo> abs;        // its EV_ABS axes
}

fn hexByte(int b) : str {
    let d = "0123456789abcdef";
    "{d.sub((b >> 4) & 15, ((b >> 4) & 15) + 1)}{d.sub(b & 15, (b & 15) + 1)}"
}

// le16 writes a 16-bit number as SDL's GUIDs hold it: little-endian hex,
// then two zero bytes.
fn le16(int v) : str { "{hexByte(v & 255)}{hexByte((v >> 8) & 255)}0000" }

// guidOf is SDL's GUID for a Linux device: bus, vendor, product and
// version, each a little-endian 16-bit number padded to 32 bits.
fn guidOf(view DeviceInfo d) : str { "{le16(d.bus)}{le16(d.vendor)}{le16(d.product)}{le16(d.version)}" }

// isGamepad: a device with joystick or gamepad buttons (BTN_JOYSTICK ..
// BTN_THUMBR); keyboards, mice, touchpads and motion sensors have none.
fn isGamepad(view DeviceInfo d) : bool {
    for k in d.keys { if k >= 288 && k <= 319 { return true; } }
    false
}

fn noKeys() : [768]u8 {
    var [768]u8 a;
    for i in 0..768 { a[i] = 255; }
    a
}

fn fillAbs() : [64]u8 {
    var [64]u8 a;
    for i in 0..64 { a[i] = 255; }
    a
}

fn zeroI32() : [64]i32 {
    var [64]i32 a;
    for i in 0..64 { a[i] = 0; }
    a
}

fn zeroF32() : [64]f32 {
    var [64]f32 a;
    for i in 0..64 { a[i] = 0.0; }
    a
}

// Evdev turns one device's events into Frames.
struct Evdev {
    priv [768]u8 keyIndex;   // button number per key code; 255: none
    priv [64]u8 absIndex;    // axis number per abs code; 255: none (or a hat)
    priv [64]i32 absMin;     // by abs code
    priv [64]i32 absMax;
    priv [4]u8 hatPair;      // hat number -> its pair (0 for HAT0X/Y, ...)
    priv [4]i32 hatX;        // by pair: -1, 0, 1
    priv [4]i32 hatY;
    priv [2]u64 btn;         // by button number: down
    priv [64]f32 axis;       // by axis number: -1..1
    priv int hats;
    priv bool dropping;      // after SYN_DROPPED, until the next SYN_REPORT
    priv Frame out;
    Mapping map;             // what makes the standard layout
    bool fromDatabase;       // map came from a database line, not from the key codes
    bool resync;             // events were lost: read the device's state and setKey/setAbs it

    fn new(view DeviceInfo d, view Mapping? m) : Evdev {
        var e = Evdev {
            keyIndex: noKeys(), absIndex: fillAbs(), absMin: zeroI32(), absMax: zeroI32(),
            hatPair: [0, 0, 0, 0], hatX: [0, 0, 0, 0], hatY: [0, 0, 0, 0], btn: [0, 0],
            axis: zeroF32(), hats: 0, dropping: false, out: emptyFrame(),
            map: Mapping { guid: guidOf(d), name: d.name, platform: "", binds: List<Binding>() },
            fromDatabase: false, resync: false,
        };
        // SDL's numbering: keys from BTN_JOYSTICK up, then the ones below
        var [768]bool has;
        for i in 0..KEY_CNT { has[i] = false; }
        for k in d.keys { if k >= 0 && k < KEY_CNT { has[k] = true; } }
        var nb = 0;
        for i in 0..KEY_CNT {
            let code = (i + BTN_JOYSTICK) % KEY_CNT;
            if has[code] && nb < MAX_DEV_BUTTONS {
                e.keyIndex[code] = u8.wrap(nb);
                nb += 1;
            }
        }
        var [64]bool hasAbs;
        for i in 0..ABS_CNT { hasAbs[i] = false; }
        for a in d.abs {
            if a.code >= 0 && a.code < ABS_CNT {
                hasAbs[a.code] = true;
                e.absMin[a.code] = i32.wrap(a.min);
                e.absMax[a.code] = i32.wrap(a.max);
            }
        }
        var na = 0;
        for c in 0..ABS_CNT {
            if c >= ABS_HAT0X && c < ABS_HAT0X + 8 { continue; }
            if hasAbs[c] {
                e.absIndex[c] = u8.wrap(na);
                na += 1;
            }
        }
        for p in 0..4 {
            if hasAbs[ABS_HAT0X + 2 * p] || hasAbs[ABS_HAT0X + 2 * p + 1] {
                e.hatPair[e.hats] = u8.wrap(p);
                e.hats += 1;
            }
        }
        if m != null {
            e.map.binds = m.binds;
            e.map.name = m.name;
            e.fromDatabase = true;
        } else {
            e.map.binds = defaultBinds(e, has, hasAbs);
        }
        for a in d.abs { ref e.setAbs(a.code, a.value); }
        ref e.commit();
        e
    }

    // feed takes one event; true when it completed a frame (SYN_REPORT),
    // which frame() then gives.
    fn feed(ref self, RawEvent ev) : bool {
        if ev.kind == EV_SYN {
            if ev.code == SYN_DROPPED {
                self.dropping = true;
                return false;
            }
            if ev.code != SYN_REPORT { return false; }
            if self.dropping {
                self.dropping = false;
                self.resync = true;
                return false;
            }
            ref self.commit();
            return true;
        }
        if self.dropping { return false; }
        if ev.kind == EV_KEY {
            ref self.setKey(ev.code, ev.value != 0);
        } else if ev.kind == EV_ABS {
            ref self.setAbs(ev.code, ev.value);
        }
        false
    }

    // setKey and setAbs change the raw state without completing a frame;
    // commit() does that.
    fn setKey(ref self, int code, bool down) {
        if code < 0 || code >= KEY_CNT { return; }
        let n = int(self.keyIndex[code]);
        if n == 255 { return; }
        let bit = u64(1) << u64(n % 64);
        if down {
            self.btn[n / 64] = self.btn[n / 64] | bit;
        } else {
            self.btn[n / 64] = self.btn[n / 64] & ~bit;
        }
    }

    fn setAbs(ref self, int code, int value) {
        if code < 0 || code >= ABS_CNT { return; }
        if code >= ABS_HAT0X && code < ABS_HAT0X + 8 {
            let p = (code - ABS_HAT0X) / 2;
            let v = value < 0 ? -1 : (value > 0 ? 1 : 0);
            if (code - ABS_HAT0X) % 2 == 0 { self.hatX[p] = i32(v); } else { self.hatY[p] = i32(v); }
            return;
        }
        let n = int(self.absIndex[code]);
        if n == 255 { return; }
        let lo = int(self.absMin[code]);
        let hi = int(self.absMax[code]);
        var x = hi > lo ? f32(value - lo) / f32(hi - lo) * 2.0 - 1.0 : 0.0;
        if x < -1.0 { x = -1.0; }
        if x > 1.0 { x = 1.0; }
        self.axis[n] = x;
    }

    // frame is the state as of the last complete frame.
    fn frame(view self) : Frame { self.out }

    fn buttonDown(view self, int n) : bool {
        n >= 0 && n < MAX_DEV_BUTTONS && (self.btn[n / 64] & (u64(1) << u64(n % 64))) != 0
    }

    fn hatMask(view self, int h) : int {
        if h < 0 || h >= self.hats { return 0; }
        let p = int(self.hatPair[h]);
        var m = 0;
        if self.hatY[p] < 0 { m = m | 1; }
        if self.hatX[p] > 0 { m = m | 2; }
        if self.hatY[p] > 0 { m = m | 4; }
        if self.hatX[p] < 0 { m = m | 8; }
        m
    }

    // commit evaluates the mapping into the frame.
    fn commit(ref self) {
        var f = emptyFrame();
        for i in 0..self.map.binds.len() {
            let b = self.map.binds[i];
            // x: -1..1 for a whole axis, else 0..1
            var x = 0.0;
            var whole = false;
            if b.src == SRC_BUTTON {
                x = self.buttonDown(b.index) ? 1.0 : 0.0;
            } else if b.src == SRC_AXIS {
                var a = b.index < ABS_CNT ? self.axis[b.index] : 0.0;
                if b.invert { a = -a; }
                if b.half == 0 {
                    x = a;
                    whole = true;
                } else {
                    x = a * f32(b.half);
                    if x < 0.0 { x = 0.0; }
                }
            } else {
                x = (self.hatMask(b.index) & b.half) != 0 ? 1.0 : 0.0;
            }
            if b.dst == DST_BUTTON {
                // a whole axis presses past its middle, a half one past half way
                if (whole && x > 0.0) || (!whole && x >= 0.5) {
                    f.buttons = f.buttons | (u32(1) << u32(b.target));
                }
            } else if b.target >= 4 {
                let v = whole ? (x + 1.0) * 0.5 : x;
                if v > f.axes[b.target] { f.axes[b.target] = v; }
            } else if b.dhalf == 0 {
                f.axes[b.target] = x;
            } else {
                let v = (whole ? (x + 1.0) * 0.5 : x) * f32(b.dhalf);
                if v != 0.0 { f.axes[b.target] = v; }
            }
        }
        self.out = f;
    }
}

// defaultBinds maps a device without a database line by its key and axis
// codes, following the kernel's gamepad layout (Documentation/input/
// gamepad.rst) as xpad and most drivers report it: BTN_SOUTH is A,
// BTN_EAST B, BTN_X (0x133) X and BTN_Y (0x134) Y.
fn defaultBinds(view Evdev e, view [768]bool has, view [64]bool hasAbs) : List<Binding> {
    var List<Binding> out = [];
    let keyTargets = [
        (304, 0), (305, 1), (307, 2), (308, 3),              // BTN_SOUTH, EAST, X, Y
        (314, 4), (316, 5), (315, 6),                        // SELECT, MODE, START
        (317, 7), (318, 8), (310, 9), (311, 10),             // THUMBL, THUMBR, TL, TR
        (544, 11), (545, 12), (546, 13), (547, 14),          // BTN_DPAD_UP, DOWN, LEFT, RIGHT
    ];
    var gamepadKeys = false;
    for kt in keyTargets {
        let (code, target) = kt;
        if has[code] {
            gamepadKeys = true;
            ref out.push(Binding { src: SRC_BUTTON, index: int(e.keyIndex[code]), half: 0, invert: false, dst: DST_BUTTON, target: target, dhalf: 0 });
        }
    }
    if !gamepadKeys {
        // a generic joystick-style pad (BTN_TRIGGER, BTN_THUMB, ...): its
        // first buttons in the order most such pads print on them
        let order = [0, 1, 2, 3, 9, 10, -1, -2, 4, 6, 7, 8];
        for i in 0..12 {
            let t = order[i];
            if !e.buttonExists(i) { break; }
            if t >= 0 {
                ref out.push(Binding { src: SRC_BUTTON, index: i, half: 0, invert: false, dst: DST_BUTTON, target: t, dhalf: 0 });
            } else {
                ref out.push(Binding { src: SRC_BUTTON, index: i, half: 0, invert: false, dst: DST_AXIS, target: t == -1 ? 4 : 5, dhalf: 0 });
            }
        }
    }
    let ax = (int code, int target) => {
        if hasAbs[code] {
            ref out.push(Binding { src: SRC_AXIS, index: int(e.absIndex[code]), half: 0, invert: false, dst: DST_AXIS, target: target, dhalf: 0 });
        }
    };
    ax(0, 0);                         // ABS_X, ABS_Y: the left stick
    ax(1, 1);
    if hasAbs[3] {
        ax(3, 2);                     // ABS_RX, ABS_RY: the right stick
        ax(4, 3);
        ax(2, 4);                     // ABS_Z, ABS_RZ: the triggers
        ax(5, 5);
    } else {
        ax(2, 2);                     // no RX: Z and RZ are the right stick
        ax(5, 3);
    }
    var analogLT = hasAbs[3] && hasAbs[2];
    var analogRT = hasAbs[3] && hasAbs[5];
    if !analogLT && hasAbs[10] { ax(10, 4); analogLT = true; }   // ABS_BRAKE
    if !analogRT && hasAbs[9] { ax(9, 5); analogRT = true; }     // ABS_GAS
    if !analogLT && has[312] {        // BTN_TL2 as a digital trigger
        ref out.push(Binding { src: SRC_BUTTON, index: int(e.keyIndex[312]), half: 0, invert: false, dst: DST_AXIS, target: 4, dhalf: 0 });
    }
    if !analogRT && has[313] {
        ref out.push(Binding { src: SRC_BUTTON, index: int(e.keyIndex[313]), half: 0, invert: false, dst: DST_AXIS, target: 5, dhalf: 0 });
    }
    if e.hats > 0 && !has[544] {
        for d in [(1, 11), (4, 12), (8, 13), (2, 14)] {
            let (mask, target) = d;
            ref out.push(Binding { src: SRC_HAT, index: 0, half: mask, invert: false, dst: DST_BUTTON, target: target, dhalf: 0 });
        }
    }
    out
}

impl Evdev {
    fn buttonExists(view self, int n) : bool {
        for c in 0..KEY_CNT { if int(self.keyIndex[c]) == n { return true; } }
        false
    }
}
