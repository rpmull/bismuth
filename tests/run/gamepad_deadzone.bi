// std.gamepad: radial stick deadzones with rescaling, trigger deadzones,
// and both applied to a frame. Values print in thousandths, so the output
// is the same on every OS.
import std.gamepad;

fn q(f32 x) : int { int((x * 1000.0).round()) }

fn stick(f32 x, f32 y, f32 inner, f32 outer) {
    let v = gamepad.radial(vec2(x, y), inner, outer);
    print("radial ({q(x)}, {q(y)}) in {q(inner)}..{q(outer)} -> ({q(v.x)}, {q(v.y)}) length {q(v.length())}");
}

fn main() {
    stick(0.0, 0.0, 0.24, 0.98);
    stick(0.2, 0.1, 0.24, 0.98);         // inside: nothing
    stick(0.24, 0.0, 0.24, 0.98);        // on the edge: still nothing
    stick(0.25, 0.0, 0.24, 0.98);        // just past: small, so fine aim stays possible
    stick(0.61, 0.0, 0.24, 0.98);        // half way through the live zone
    stick(0.0, -0.98, 0.24, 0.98);       // the outer edge reads as full
    stick(0.8, 0.8, 0.24, 0.98);         // a square stick's corner: clamped to the circle, direction kept
    stick(-0.3, 0.4, 0.24, 0.98);        // length 0.5, direction (-0.6, 0.8)
    stick(0.5, 0.0, 0.0, 1.0);           // no deadzone: unchanged
    stick(0.6, 0.0, 0.5, 0.5);           // a zero-width live zone: off, then full
    for t in [0.0, 0.1, 0.12, 0.2, 0.56, 0.99, 1.0, -0.5] {
        print("linear {q(t)} -> {q(gamepad.linear(t, 0.12, 0.98))}");
    }
    let dz = gamepad.Deadzones {};
    print("defaults left {q(dz.left)} right {q(dz.right)} trigger {q(dz.trigger)} outer {q(dz.outer)}");
    var raw = gamepad.Frame { buttons: 0, axes: [0.1, -0.1, 0.0, 0.9, 0.05, 0.6] };
    ref raw.press(gamepad.Button.A);
    let f = gamepad.applyDeadzones(raw, dz);
    print("frame buttons {f.buttons} A {f.down(gamepad.Button.A)} B {f.down(gamepad.Button.B)}");
    print("frame left ({q(f.leftStick().x)}, {q(f.leftStick().y)}) right ({q(f.rightStick().x)}, {q(f.rightStick().y)}) triggers {q(f.axis(gamepad.Axis.LeftTrigger))} {q(f.axis(gamepad.Axis.RightTrigger))}");
}
