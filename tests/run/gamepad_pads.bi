// std.gamepad: opening the system's pads (whatever is plugged in) on
// Linux (evdev) and Windows (XInput), where macOS reports them unsupported
// (gamepad_pads.darwin.out), and virtual pads driving the
// events, deadzones and queries.
import std.gamepad;

fn q(f32 x) : int { int((x * 1000.0).round()) }

fn drain(gamepad.Gamepads pads) {
    for e in pads {
        match e {
            AxisMove(p, a, v) => print("  AxisMove({p}, {a}, {q(v)})"),
            _ => print("  {e}"),
        }
    }
}

// systemPads looks at the real devices, with or without pads plugged in
// (a CI runner may have one): what it prints holds either way, and
// nothing goes wrong looking.
fn systemPads(gamepad.Gamepads sys) {
    print("system backend known: {sys.backend() == "evdev" || sys.backend() == "xinput"}");
    let list = sys.list();
    print("system pads: list and count agree {list.len() == sys.count()}");
    var connects = 0;
    for frame in 0..3 {
        for e in sys {
            match e {
                Connected(p) => { connects += 1; },
                _ => {},
            }
        }
        sys.update();
    }
    print("system events: one Connected per pad {connects == list.len()}");
    var named = true;
    for p in list {
        if !sys.connected(p) || sys.name(p) == "" { named = false; }
    }
    print("each pad connected and named: {named}");
    print("pad -1 and 99: {sys.connected(-1)} {sys.connected(99)} {q(sys.axis(99, gamepad.Axis.LeftX))} rumble {sys.rumble(99, 1.0, 1.0, 100.ms)}");
    match sys.addMappings("not a mapping") {
        Ok(n) => print("added {n}"),
        Err(e) => print("addMappings: {e}"),
    }
    // one line for any OS, one for this OS, one for another (Linux or Windows: 2 either way)
    let db = "# a comment\n\n03000000aaaa0000bbbb000001000000,Any,a:b0\r\n030000004c050000cc09000011810000,PS4,a:b0,platform:Linux,\n030000004c050000cc09000000000000,PS4,a:b0,platform:Windows,\n";
    print("added {sys.addMappings(db).expect("parses")}");
    sys.close();
}

fn main() {
    match gamepad.open() {
        Ok(sys) => systemPads(sys),
        Err(e) => print("system gamepads: {e}"),
    }

    // virtual pads: no devices, the program supplies the frames
    let pads = gamepad.open({ devices: false }).expect("virtual pads open everywhere");
    print("backend {pads.backend()} count {pads.count()}");
    let v = pads.addVirtual("Replay").expect("a free pad number");
    let w = pads.addVirtual("Bot").expect("a free pad number");
    print("virtual {v} and {w}: \"{pads.name(v)}\" guid {pads.guid(v)} rumble {pads.canRumble(v)} {pads.rumble(v, 0.5, 0.5, 1.s)}");
    drain(pads);
    var f = gamepad.Frame { buttons: 0, axes: [0.1, 0.1, 0.0, 0.0, 0.0, 0.0] };
    ref f.press(gamepad.Button.A);
    ref f.press(gamepad.Button.DpadLeft);
    pads.setVirtual(v, f);
    print("frame 1: A, dpad left, the left stick inside its deadzone");
    drain(pads);
    ref f.release(gamepad.Button.A);
    ref f.set(gamepad.Axis.LeftX, 0.61);
    ref f.set(gamepad.Axis.LeftY, 0.0);
    ref f.set(gamepad.Axis.RightTrigger, 1.0);
    pads.setVirtual(v, f);
    print("frame 2: A up, left stick half way right, right trigger in");
    drain(pads);
    print("state: A {pads.down(v, gamepad.Button.A)} left {pads.down(v, gamepad.Button.DpadLeft)} stick ({q(pads.leftStick(v).x)}, {q(pads.leftStick(v).y)}) raw x {q(pads.rawState(v).axes[0])} trigger {q(pads.axis(v, gamepad.Axis.RightTrigger))}");
    pads.setVirtual(v, f);
    print("frame 3: the same again");
    drain(pads);
    pads.setDeadzones(gamepad.Deadzones { left: 0.0, right: 0.0, trigger: 0.0, outer: 1.0 });
    print("deadzones off: left {q(pads.deadzones().left)}");
    pads.setVirtual(v, f);
    drain(pads);
    pads.removeVirtual(w);
    pads.setVirtual(w, f);
    print("removed {w}: count {pads.count()} list {pads.list()}");
    drain(pads);
    let again = pads.addVirtual("Again").expect("a free pad number");
    print("the lowest free number is reused: {again == w}");
    var n = 0;
    while pads.addVirtual("more").isOk() { n += 1; }
    print("filled up after {n} more: {pads.addVirtual("one too many")}");
    pads.update();
    var left = 0;
    for e in pads { left += 1; }
    print("update drops the events: {left}");
    pads.close();
    print("unsupported on macOS: {gamepad.GamepadError.Unsupported("why")}");
}
