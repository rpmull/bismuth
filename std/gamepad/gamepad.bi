// gamepad: game controllers in a standard Xbox-style layout, with
// connect and disconnect events, deadzones and rumble. Backends: evdev on
// Linux (gamepad_linux.bi), XInput on Windows (gamepad_windows.bi, loaded
// at run time); macOS reports Unsupported for now.
//
//     let pads = gamepad.open()?;
//     defer pads.close();
//     while running {
//         for e in pads {                       // reads the devices, never blocks
//             match e {
//                 Connected(p) => print("{pads.name(p)} is pad {p}"),
//                 ButtonDown(p, b) => if b == gamepad.Button.A { jump(p); },
//                 _ => {},
//             }
//         }
//         let move = pads.leftStick(0);         // vec2, deadzone applied
//     }
//
// Pads are numbered from 0 in the order they connect; a pad that comes
// back may get another number. Sticks read -1..1 with y positive down, as
// window coordinates are; triggers read 0..1. The pure parts (mappings in
// mapping.bi, evdev and XInput translation in evdev.bi and xinput.bi) are
// shared by every OS, so they are tested everywhere.

import std.os;

enum GamepadError {
    Unsupported(str why),    // no gamepad API on this system (yet)
    Failed(str why),         // the API is there but refused
    BadMapping(str why),     // a mapping string that does not parse
}

// Button and Axis are the standard layout, named after an Xbox pad: A is
// the bottom face button on every pad (cross on a PlayStation pad, B on a
// Nintendo one).
enum Button {
    A, B, X, Y,
    Back, Guide, Start,
    LeftStick, RightStick,
    LeftShoulder, RightShoulder,
    DpadUp, DpadDown, DpadLeft, DpadRight,
}

enum Axis { LeftX, LeftY, RightX, RightY, LeftTrigger, RightTrigger }

const BUTTONS = 15;
const AXES = 6;
const MAX_PADS = 8;

impl Button {
    // index is the button's bit in Frame.buttons.
    fn index(self) : int {
        match self {
            A => 0, B => 1, X => 2, Y => 3, Back => 4, Guide => 5, Start => 6,
            LeftStick => 7, RightStick => 8, LeftShoulder => 9, RightShoulder => 10,
            DpadUp => 11, DpadDown => 12, DpadLeft => 13, DpadRight => 14,
        }
    }
}

impl Axis {
    fn index(self) : int {
        match self {
            LeftX => 0, LeftY => 1, RightX => 2, RightY => 3, LeftTrigger => 4, RightTrigger => 5,
        }
    }
}

fn buttonAt(int i) : Button {
    match i {
        0 => Button.A, 1 => Button.B, 2 => Button.X, 3 => Button.Y,
        4 => Button.Back, 5 => Button.Guide, 6 => Button.Start,
        7 => Button.LeftStick, 8 => Button.RightStick,
        9 => Button.LeftShoulder, 10 => Button.RightShoulder,
        11 => Button.DpadUp, 12 => Button.DpadDown, 13 => Button.DpadLeft,
        _ => Button.DpadRight,
    }
}

fn axisAt(int i) : Axis {
    match i {
        0 => Axis.LeftX, 1 => Axis.LeftY, 2 => Axis.RightX, 3 => Axis.RightY,
        4 => Axis.LeftTrigger, _ => Axis.RightTrigger,
    }
}

// Frame is one pad's state in the standard layout: a bit per Button
// (1 << b.index()) and the six axes, sticks -1..1 (y positive down) and
// triggers 0..1.
struct Frame {
    u32 buttons;
    [6]f32 axes;

    fn down(view self, Button b) : bool { (self.buttons & (u32(1) << u32(b.index()))) != 0 }
    fn axis(view self, Axis a) : f32 { self.axes[a.index()] }
    fn leftStick(view self) : vec2 { vec2(self.axes[0], self.axes[1]) }
    fn rightStick(view self) : vec2 { vec2(self.axes[2], self.axes[3]) }

    fn press(ref self, Button b) { self.buttons = self.buttons | (u32(1) << u32(b.index())); }
    fn release(ref self, Button b) { self.buttons = self.buttons & ~(u32(1) << u32(b.index())); }
    fn set(ref self, Axis a, f32 v) { self.axes[a.index()] = v; }
}

fn emptyFrame() : Frame { Frame { buttons: 0, axes: [0.0, 0.0, 0.0, 0.0, 0.0, 0.0] } }

enum Event {
    Connected(int pad),
    Disconnected(int pad),
    ButtonDown(int pad, Button button),
    ButtonUp(int pad, Button button),
    AxisMove(int pad, Axis axis, f32 value),   // the value after deadzones
}

// Deadzones: a stick inside its radius reads (0, 0), and the rest of its
// travel is rescaled to start from 0, so small moves stay possible. A
// stick or trigger past outer reads as fully pressed. The defaults are
// XInput's recommended ones (7849, 8689 and 30 of 32767, 32767 and 255).
struct Deadzones {
    f32 left = 0.24;
    f32 right = 0.27;
    f32 trigger = 0.12;
    f32 outer = 0.98;
}

// radial applies a radial deadzone to a stick: the direction is kept, the
// length is mapped from inner..outer to 0..1 (and clamped to 1).
fn radial(vec2 v, f32 inner, f32 outer) : vec2 {
    let m = v.length();
    if m <= inner || m == 0.0 { return vec2(0.0, 0.0); }
    let span = outer - inner;
    var t = span > 0.0 ? (m - inner) / span : 1.0;
    if t > 1.0 { t = 1.0; }
    v * (t / m)
}

// linear applies a deadzone to one axis (a trigger, 0..1, or either half
// of a -1..1 axis), keeping its sign.
fn linear(f32 x, f32 inner, f32 outer) : f32 {
    let m = x.abs();
    if m <= inner { return 0.0; }
    let span = outer - inner;
    var t = span > 0.0 ? (m - inner) / span : 1.0;
    if t > 1.0 { t = 1.0; }
    x < 0.0 ? -t : t
}

// applyDeadzones gives the frame a game sees for a raw one.
fn applyDeadzones(view Frame raw, view Deadzones dz) : Frame {
    var f = Frame { buttons: raw.buttons, axes: raw.axes };
    let l = radial(vec2(raw.axes[0], raw.axes[1]), dz.left, dz.outer);
    let r = radial(vec2(raw.axes[2], raw.axes[3]), dz.right, dz.outer);
    f.axes[0] = l.x;
    f.axes[1] = l.y;
    f.axes[2] = r.x;
    f.axes[3] = r.y;
    f.axes[4] = linear(raw.axes[4], dz.trigger, dz.outer);
    f.axes[5] = linear(raw.axes[5], dz.trigger, dz.outer);
    f
}

struct Options {
    Deadzones deadzones = Deadzones {};
    // false: no devices, only virtual pads (addVirtual), on every OS
    bool devices = true;
    // mappings in SDL's GameControllerDB format, one per line, tried
    // before the built-in ones (Linux); SDL_GAMECONTROLLERCONFIG is read too
    str mappings = "";
}

// Slot is one pad number's state.
struct Slot {
    bool used;
    bool isVirtual;
    bool canRumble;
    str name;
    str guid;
    Frame raw;           // as the device reports it
    Frame cur;           // after deadzones: what events and queries show
    int rumbleUntil;     // core.nowNanos() deadline while a timed rumble runs (XInput)
}

fn emptySlot() : Slot {
    Slot {
        used: false, isVirtual: false, canRumble: false, name: "", guid: "",
        raw: emptyFrame(), cur: emptyFrame(), rumbleUntil: 0,
    }
}

// Hub is the heap half of Gamepads, so the handle can be copied.
struct Hub {
    List<Event> queue;
    int head;
    bool pumped;         // the devices were read since next() last said null
    bool devices;        // Options.devices
    List<Slot> pads;
    Deadzones dz;
    List<Mapping> mappings;
    Sys sys;
}

// Gamepads is a handle; copies name the same set of pads. close() it once.
struct Gamepads {
    priv *Hub p;
}

// open starts watching for gamepads. Pads already plugged in come as
// Connected events first.
fn open(Options o = Options {}) : Gamepads ! GamepadError unsafe {
    var List<Slot> pads = List<Slot>.withCapacity(MAX_PADS);
    for i in 0..MAX_PADS { ref pads.push(emptySlot()); }
    var List<Mapping> maps = List<Mapping>();
    addMappingText(ref maps, o.mappings, true)?;
    // SDL's variable, as SDL games read it: lines that don't parse are skipped
    addMappingText(ref maps, os.env("SDL_GAMECONTROLLERCONFIG") ?? "", false)?;
    let p = mem.alloc<Hub>(1);
    mem.write(p, 0, Hub {
        queue: List<Event>(),
        head: 0,
        pumped: false,
        devices: o.devices,
        pads: pads,
        dz: o.deadzones,
        mappings: maps,
        sys: sysZero(),
    });
    if !o.devices { return Gamepads { p: p }; }
    match sysOpen(p) {
        Ok => Gamepads { p: p },
        Err(e) => {
            mem.drop(p, 0);
            mem.free(p);
            return e;
        },
    }
}

impl Gamepads {
    // next returns the next event, reading the devices once each time the
    // queue runs dry; null when there is nothing more this frame.
    fn next(ref self) : Event? unsafe {
        let s = self.p;
        if s[0].head >= s[0].queue.len() {
            ref s[0].queue.clear();
            s[0].head = 0;
            if s[0].pumped {
                // one read per drain, so a stick that keeps moving cannot
                // keep a `for e in pads` loop going
                s[0].pumped = false;
                return null;
            }
            pump(s);
            s[0].pumped = true;
            if s[0].queue.len() == 0 {
                s[0].pumped = false;
                return null;
            }
        }
        let e = s[0].queue[s[0].head];
        s[0].head += 1;
        e
    }

    // update reads the devices and drops the events, for programs that
    // only look at state (down, axis, leftStick).
    fn update(view self) unsafe {
        let s = self.p;
        pump(s);
        ref s[0].queue.clear();
        s[0].head = 0;
        s[0].pumped = false;
    }

    // backend names what reads the pads: "evdev", "xinput", or "none"
    // without devices.
    fn backend(view self) : str unsafe { self.p[0].devices ? sysBackend(self.p) : "none" }

    // count is how many pads are connected.
    fn count(view self) : int unsafe {
        var n = 0;
        let s = self.p;
        for i in 0..s[0].pads.len() { if s[0].pads[i].used { n += 1; } }
        n
    }

    // list gives the connected pads' numbers, lowest first.
    fn list(view self) : List<int> unsafe {
        var out = List<int>();
        let s = self.p;
        for i in 0..s[0].pads.len() { if s[0].pads[i].used { ref out.push(i); } }
        out
    }

    fn connected(view self, int pad) : bool unsafe { valid(self.p, pad) }

    fn name(view self, int pad) : str unsafe { valid(self.p, pad) ? self.p[0].pads[pad].name : "" }

    // guid is SDL's identifier for the pad's model (bus, vendor, product,
    // version as 32 hex digits) on Linux, "xinput" on Windows.
    fn guid(view self, int pad) : str unsafe { valid(self.p, pad) ? self.p[0].pads[pad].guid : "" }

    // state is the pad's frame after deadzones (all zero when not connected).
    fn state(view self, int pad) : Frame unsafe { valid(self.p, pad) ? self.p[0].pads[pad].cur : emptyFrame() }

    // rawState is the frame before deadzones.
    fn rawState(view self, int pad) : Frame unsafe { valid(self.p, pad) ? self.p[0].pads[pad].raw : emptyFrame() }

    fn down(view self, int pad, Button b) : bool unsafe { valid(self.p, pad) && self.p[0].pads[pad].cur.down(b) }

    fn axis(view self, int pad, Axis a) : f32 unsafe { valid(self.p, pad) ? self.p[0].pads[pad].cur.axes[a.index()] : 0.0 }

    fn leftStick(view self, int pad) : vec2 unsafe { valid(self.p, pad) ? self.p[0].pads[pad].cur.leftStick() : vec2(0.0, 0.0) }

    fn rightStick(view self, int pad) : vec2 unsafe { valid(self.p, pad) ? self.p[0].pads[pad].cur.rightStick() : vec2(0.0, 0.0) }

    fn canRumble(view self, int pad) : bool unsafe { valid(self.p, pad) && self.p[0].pads[pad].canRumble }

    // rumble runs the low-frequency (left, strong) and high-frequency
    // (right, weak) motors at 0..1 for d; 0 and 0 stop them. False when
    // the pad has no motors or the device refused.
    fn rumble(view self, int pad, f32 low, f32 high, Duration d) : bool unsafe {
        if !valid(self.p, pad) || !self.p[0].pads[pad].canRumble { return false; }
        sysRumble(self.p, pad, motor(low), motor(high), d.nanos)
    }

    fn deadzones(view self) : Deadzones unsafe { self.p[0].dz }

    // setDeadzones takes effect from the pads' next reports.
    fn setDeadzones(view self, Deadzones dz) unsafe { self.p[0].dz = dz; }

    // addMappings adds SDL GameControllerDB lines (a whole
    // gamecontrollerdb.txt will do: comments and other platforms' lines
    // are skipped) for pads that connect from now on, ahead of the
    // built-in ones. Returns how many it added.
    fn addMappings(view self, str text) : int ! GamepadError unsafe {
        addMappingText(ref self.p[0].mappings, text, true)
    }

    // addVirtual makes a pad that the program drives with setVirtual: for
    // replays, tests, or an on-screen pad. It connects at once.
    fn addVirtual(view self, str name) : int ! GamepadError unsafe {
        let s = self.p;
        let i = claim(s);
        if i < 0 { return GamepadError.Failed("all {MAX_PADS} pad numbers are in use"); }
        s[0].pads[i].isVirtual = true;
        connect(s, i, name, "virtual", false, emptyFrame());
        i
    }

    // setVirtual gives a virtual pad its next raw frame; events follow as
    // for a device.
    fn setVirtual(view self, int pad, Frame f) unsafe {
        if valid(self.p, pad) && self.p[0].pads[pad].isVirtual { report(self.p, pad, f); }
    }

    fn removeVirtual(view self, int pad) unsafe {
        if valid(self.p, pad) && self.p[0].pads[pad].isVirtual { disconnect(self.p, pad); }
    }

    // close stops the motors and releases the devices; the handle must not
    // be used after.
    fn close(view self) unsafe {
        let s = self.p;
        if s[0].devices { sysClose(s); }
        mem.drop(s, 0);
        mem.free(s);
    }
}

fn valid(*Hub s, int pad) : bool unsafe { pad >= 0 && pad < s[0].pads.len() && s[0].pads[pad].used }

fn motor(f32 v) : int {
    let c = v < 0.0 ? 0.0 : (v > 1.0 ? 1.0 : v);
    int((c * 65535.0).round())
}

// ---------------------------------------------------------------- shared helpers for the backends

fn push(*Hub s, Event e) unsafe { ref s[0].queue.push(e); }

// claim reserves the lowest free pad number, or returns -1.
fn claim(*Hub s) : int unsafe {
    for i in 0..s[0].pads.len() {
        if !s[0].pads[i].used { return i; }
    }
    -1
}

// connect fills a claimed slot and announces it. The first frame is taken
// as the pad's state without events: what is held while plugging in is
// not a press.
fn connect(*Hub s, int i, str name, str guid, bool canRumble, Frame first) unsafe {
    s[0].pads[i].used = true;
    s[0].pads[i].name = name;
    s[0].pads[i].guid = guid;
    s[0].pads[i].canRumble = canRumble;
    s[0].pads[i].rumbleUntil = 0;
    s[0].pads[i].raw = first;
    s[0].pads[i].cur = applyDeadzones(first, s[0].dz);
    push(s, Event.Connected(i));
}

fn disconnect(*Hub s, int i) unsafe {
    s[0].pads[i] = emptySlot();
    push(s, Event.Disconnected(i));
}

// report takes a pad's new raw frame and queues an event for each button
// and axis that changed after deadzones.
fn report(*Hub s, int i, Frame raw) unsafe {
    let next = applyDeadzones(raw, s[0].dz);
    let prev = s[0].pads[i].cur;
    s[0].pads[i].raw = raw;
    s[0].pads[i].cur = next;
    let changed = prev.buttons ^ next.buttons;
    if changed != 0 {
        for b in 0..BUTTONS {
            let bit = u32(1) << u32(b);
            if (changed & bit) != 0 {
                if (next.buttons & bit) != 0 {
                    push(s, Event.ButtonDown(i, buttonAt(b)));
                } else {
                    push(s, Event.ButtonUp(i, buttonAt(b)));
                }
            }
        }
    }
    for a in 0..AXES {
        if next.axes[a] != prev.axes[a] { push(s, Event.AxisMove(i, axisAt(a), next.axes[a])); }
    }
}

// pump reads the devices and ends timed rumbles.
fn pump(*Hub s) unsafe { if s[0].devices { sysPump(s); } }
