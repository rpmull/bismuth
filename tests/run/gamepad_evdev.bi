// std.gamepad: synthetic Linux evdev devices and events translated to the
// standard layout, with the kernel's gamepad layout (xpad), a database
// mapping (a PS4 pad), a joystick-style pad, and lost events.
import std.gamepad;

fn q(f32 x) : int { int((x * 1000.0).round()) }

fn show(str what, gamepad.Frame f) {
    var List<str> held = [];
    for i in 0..15 {
        let b = gamepad.buttonAt(i);
        if f.down(b) { ref held.push("{b}"); }
    }
    print("{what}: [{held.join(" ")}] axes {q(f.axes[0])} {q(f.axes[1])} {q(f.axes[2])} {q(f.axes[3])} {q(f.axes[4])} {q(f.axes[5])}");
}

fn ev(int kind, int code, int value) : gamepad.RawEvent { gamepad.RawEvent { kind: kind, code: code, value: value } }
fn key(int code, int v) : gamepad.RawEvent { ev(1, code, v) }
fn abs(int code, int v) : gamepad.RawEvent { ev(3, code, v) }
fn syn() : gamepad.RawEvent { ev(0, 0, 0) }

// feed gives a device its events and reports each completed frame.
fn feed(ref gamepad.Evdev d, str what, List<gamepad.RawEvent> evs) {
    var frames = 0;
    for e in evs {
        if ref d.feed(e) {
            frames += 1;
            show("{what} #{frames}", d.frame());
        }
    }
    if frames == 0 { print("{what}: no frame"); }
}

fn stickAxis(int code) : gamepad.AbsInfo { gamepad.AbsInfo { code: code, min: -32768, max: 32767 } }

fn main() {
    // an Xbox 360 pad as xpad reports it
    let xbox = gamepad.DeviceInfo {
        name: "Microsoft X-Box 360 pad", bus: 3, vendor: 0x045e, product: 0x028e, version: 0x0114,
        keys: [0x130, 0x131, 0x133, 0x134, 0x136, 0x137, 0x13a, 0x13b, 0x13c, 0x13d, 0x13e],
        abs: [stickAxis(0), stickAxis(1), gamepad.AbsInfo { code: 2, min: 0, max: 255 },
            stickAxis(3), stickAxis(4), gamepad.AbsInfo { code: 5, min: 0, max: 255 },
            gamepad.AbsInfo { code: 16, min: -1, max: 1 }, gamepad.AbsInfo { code: 17, min: -1, max: 1 }],
    };
    print("gamepad {gamepad.isGamepad(xbox)} guid {gamepad.guidOf(xbox)}");
    var x = gamepad.Evdev.new(xbox, gamepad.findMapping(List<gamepad.Mapping>(), gamepad.guidOf(xbox)));
    print("from database {x.fromDatabase}: {x.map.str()}");
    show("xbox at rest", x.frame());
    feed(ref x, "xbox A", [key(0x130, 1), syn()]);
    feed(ref x, "xbox X+Y, dpad up-left", [key(0x133, 1), key(0x134, 1), abs(16, -1), abs(17, -1), syn()]);
    feed(ref x, "xbox sticks", [abs(0, 32767), abs(1, -32768), abs(3, -16384), abs(4, 16383), syn()]);
    feed(ref x, "xbox triggers", [abs(2, 255), abs(5, 64), syn()]);
    feed(ref x, "xbox two frames", [key(0x130, 0), syn(), key(0x13c, 1), key(0x13b, 1), key(0x13a, 1), syn()]);
    feed(ref x, "xbox unknown codes", [key(0x2c0, 1), abs(40, 7), ev(4, 4, 589825), syn()]);
    feed(ref x, "xbox no report yet", [key(0x136, 1), key(0x137, 1)]);
    feed(ref x, "xbox report", [syn()]);
    // the kernel's buffer overflowed: everything up to the next report is dropped
    feed(ref x, "xbox dropped", [ev(0, 3, 0), key(0x131, 1), syn()]);
    print("resync {x.resync}");
    ref x.setKey(0x131, true);
    ref x.commit();
    show("xbox after resync", x.frame());

    // a DualShock 4 on hid-playstation: a database line, 0..255 sticks and triggers
    let ps4 = gamepad.DeviceInfo {
        name: "Sony Interactive Entertainment Wireless Controller", bus: 3, vendor: 0x054c, product: 0x09cc, version: 0x8111,
        keys: [0x130, 0x131, 0x133, 0x134, 0x136, 0x137, 0x138, 0x139, 0x13a, 0x13b, 0x13c, 0x13d, 0x13e],
        abs: [gamepad.AbsInfo { code: 0, min: 0, max: 255, value: 128 }, gamepad.AbsInfo { code: 1, min: 0, max: 255, value: 128 },
            gamepad.AbsInfo { code: 2, min: 0, max: 255 }, gamepad.AbsInfo { code: 3, min: 0, max: 255, value: 128 },
            gamepad.AbsInfo { code: 4, min: 0, max: 255, value: 128 }, gamepad.AbsInfo { code: 5, min: 0, max: 255 },
            gamepad.AbsInfo { code: 16, min: -1, max: 1 }, gamepad.AbsInfo { code: 17, min: -1, max: 1 }],
    };
    var p = gamepad.Evdev.new(ps4, gamepad.findMapping(List<gamepad.Mapping>(), gamepad.guidOf(ps4)));
    print("ps4 {gamepad.guidOf(ps4)} from database {p.fromDatabase}: {p.map.name}");
    show("ps4 at rest", p.frame());
    feed(ref p, "ps4 cross, square, triangle", [key(0x130, 1), key(0x134, 1), key(0x133, 1), syn()]);
    feed(ref p, "ps4 L2 half, stick right-down", [abs(2, 128), abs(0, 255), abs(1, 255), abs(16, 1), abs(17, 1), syn()]);

    // a Switch Pro pad on hid-nintendo: digital triggers from buttons
    let pro = gamepad.parseMapping("050000007e0500000920000001800000,Nintendo Switch Pro Controller,a:b0,b:b1,back:b9,dpdown:h0.4,dpleft:h0.8,dpright:h0.2,dpup:h0.1,guide:b11,leftshoulder:b5,leftstick:b12,lefttrigger:b7,leftx:a0,lefty:a1,misc1:b4,rightshoulder:b6,rightstick:b13,righttrigger:b8,rightx:a2,righty:a3,start:b10,x:b3,y:b2,platform:Linux,").expect("parses");
    let proInfo = gamepad.DeviceInfo {
        name: "Nintendo Switch Pro Controller", bus: 5, vendor: 0x057e, product: 0x2009, version: 0x8001,
        keys: [0x130, 0x131, 0x133, 0x134, 0x136, 0x137, 0x138, 0x139, 0x13a, 0x13b, 0x13c, 0x13d, 0x13e, 0x135],
        abs: [stickAxis(0), stickAxis(1), stickAxis(3), stickAxis(4), gamepad.AbsInfo { code: 16, min: -1, max: 1 }, gamepad.AbsInfo { code: 17, min: -1, max: 1 }],
    };
    var n = gamepad.Evdev.new(proInfo, pro);
    feed(ref n, "pro ZL, ZR, capture", [key(0x138, 1), key(0x139, 1), key(0x135, 1), syn()]);

    // half axes, an inverted axis and hats driving sticks
    let joy = gamepad.parseMapping("030000007e0500000620000001000000,Joy-Con (L),+leftx:h0.2,+lefty:h0.4,-leftx:h0.8,-lefty:h0.1,a:b0,dpup:-a1,dpdown:+a1,righty:a0~,platform:Linux,").expect("parses");
    let joyInfo = gamepad.DeviceInfo {
        name: "Joy-Con (L)", bus: 3, vendor: 0x057e, product: 0x2006, version: 1,
        keys: [0x130], abs: [stickAxis(0), stickAxis(1), gamepad.AbsInfo { code: 16, min: -1, max: 1 }, gamepad.AbsInfo { code: 17, min: -1, max: 1 }],
    };
    var j = gamepad.Evdev.new(joyInfo, joy);
    feed(ref j, "joy-con hat right-down, axis 1 up, axis 0 left", [abs(16, 1), abs(17, 1), abs(1, -32768), abs(0, -20000), syn()]);
    feed(ref j, "joy-con hat left-up, axis 1 a little down", [abs(16, -1), abs(17, -1), abs(1, 8000), syn()]);

    // a joystick-style USB pad (BTN_TRIGGER, BTN_THUMB, ...) with Z/RZ as its right stick
    let usb = gamepad.DeviceInfo {
        name: "USB Gamepad", bus: 3, vendor: 0x0079, product: 0x0006, version: 0x0107,
        keys: [0x120, 0x121, 0x122, 0x123, 0x124, 0x125, 0x126, 0x127, 0x128, 0x129, 0x12a, 0x12b],
        abs: [gamepad.AbsInfo { code: 0, min: 0, max: 255, value: 127 }, gamepad.AbsInfo { code: 1, min: 0, max: 255, value: 127 },
            gamepad.AbsInfo { code: 2, min: 0, max: 255, value: 127 }, gamepad.AbsInfo { code: 5, min: 0, max: 255, value: 127 },
            gamepad.AbsInfo { code: 16, min: -1, max: 1 }, gamepad.AbsInfo { code: 17, min: -1, max: 1 }],
    };
    var u = gamepad.Evdev.new(usb, null);
    print("usb {u.map.str()}");
    feed(ref u, "usb buttons 1, 7, 10", [key(0x120, 1), key(0x126, 1), key(0x129, 1), abs(2, 255), syn()]);

    // a keyboard is not a gamepad
    let kbd = gamepad.DeviceInfo { name: "AT keyboard", bus: 17, vendor: 1, product: 1, version: 0xab41, keys: [1, 2, 3, 30, 57], abs: [] };
    print("keyboard is a gamepad: {gamepad.isGamepad(kbd)}");
}
