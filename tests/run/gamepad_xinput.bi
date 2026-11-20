// std.gamepad: XINPUT_STATE structs translated to the standard layout.
import std.gamepad;

fn q(f32 x) : int { int((x * 1000.0).round()) }

fn show(str what, gamepad.XInputState s) {
    let f = gamepad.fromXInput(s);
    var List<str> held = [];
    for i in 0..15 {
        let b = gamepad.buttonAt(i);
        if f.down(b) { ref held.push("{b}"); }
    }
    print("{what}: buttons {f.buttons} [{held.join(" ")}] axes {q(f.axes[0])} {q(f.axes[1])} {q(f.axes[2])} {q(f.axes[3])} {q(f.axes[4])} {q(f.axes[5])}");
}

fn state(u16 buttons, u8 lt, u8 rt, i16 lx, i16 ly, i16 rx, i16 ry) : gamepad.XInputState {
    gamepad.XInputState { packet: 1, buttons: buttons, leftTrigger: lt, rightTrigger: rt, thumbLX: lx, thumbLY: ly, thumbRX: rx, thumbRY: ry }
}

fn main() {
    print("XINPUT_STATE is {sizeof(gamepad.XInputState)} bytes");
    show("rest", state(0, 0, 0, 0, 0, 0, 0));
    show("A", state(0x1000, 0, 0, 0, 0, 0, 0));
    show("B X Y", state(0x2000 | 0x4000 | 0x8000, 0, 0, 0, 0, 0, 0));
    show("dpad up right, start, back", state(0x0001 | 0x0008 | 0x0010 | 0x0020, 0, 0, 0, 0, 0, 0));
    show("dpad down left, thumbs, shoulders", state(0x0002 | 0x0004 | 0x0040 | 0x0080 | 0x0100 | 0x0200, 0, 0, 0, 0, 0, 0));
    show("guide (XInputGetStateEx)", state(0x0400, 0, 0, 0, 0, 0, 0));
    show("everything", state(0xffff, 255, 255, 32767, 32767, i16.wrap(-32768), i16.wrap(-32768)));
    show("left stick up: y reads negative", state(0, 0, 0, 0, 32767, 0, 0));
    show("right stick down-left", state(0, 0, 0, 0, 0, -16384, -16384));
    show("triggers", state(0, 30, 128, 0, 0, 0, 0));
    // and through the default deadzones: XInput's recommended thresholds
    let dz = gamepad.Deadzones {};
    let f = gamepad.applyDeadzones(gamepad.fromXInput(state(0, 30, 31, 7849, 0, 0, 8700)), dz);
    print("at the thresholds: lx {q(f.axes[0])} ry {q(f.axes[3])} lt {q(f.axes[4])} rt {q(f.axes[5])}");
}
