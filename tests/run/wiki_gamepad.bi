// The complete program of wiki/Gamepads.md: keep the two in step, so the
// page's code is known to run as printed.
import std.gamepad;

struct Ship {
    vec2 pos;
    int  shots = 0;
    bool boosting = false;

    fn update(ref self, gamepad.Gamepads pads, int pad, f32 dt) {
        let speed = self.boosting ? 300.0 : 100.0;
        self.pos = self.pos + pads.leftStick(pad) * (speed * dt);
    }
}

// A recorded run: what the pad did in each of six frames.
fn recording() : List<gamepad.Frame> {
    var List<gamepad.Frame> frames = [];
    var f = gamepad.Frame { buttons: 0, axes: [0.0, 0.0, 0.0, 0.0, 0.0, 0.0] };
    ref frames.push(f);                                   // at rest
    ref f.set(gamepad.Axis.LeftX, 0.15);                  // a twitch, inside the deadzone
    ref frames.push(f);
    ref f.set(gamepad.Axis.LeftX, 1.0);                   // full right
    ref f.press(gamepad.Button.A);                        // fire
    ref frames.push(f);
    ref f.release(gamepad.Button.A);
    ref f.set(gamepad.Axis.RightTrigger, 0.9);            // boost
    ref frames.push(f);
    ref f.set(gamepad.Axis.LeftX, 0.0);
    ref f.set(gamepad.Axis.LeftY, -1.0);                  // up (y points down)
    ref frames.push(f);
    ref frames.push(gamepad.Frame { buttons: 0, axes: [0.0, 0.0, 0.0, 0.0, 0.0, 0.0] });
    frames
}

fn main() {
    // devices: false gives only virtual pads, so this runs the same anywhere;
    // leave it out to read the real ones
    let pads = match gamepad.open({ devices: false }) {
        Ok(p) => p,
        Err(e) => { print("no gamepads: {e}"); return; },
    };
    defer pads.close();
    let replay = pads.addVirtual("replay").expect("a free pad");

    var ship = Ship { pos: vec2(0.0, 0.0) };
    var player = -1;
    let dt = 0.5;
    for f in recording() {
        pads.setVirtual(replay, f);
        for e in pads {
            match e {
                Connected(p) => {
                    print("{pads.name(p)} connected as pad {p}");
                    if player < 0 { player = p; }
                },
                Disconnected(p) => if p == player { player = -1; },
                ButtonDown(p, b) => {
                    if p == player && b == gamepad.Button.A {
                        ship.shots += 1;
                        pads.rumble(p, 0.2, 0.8, 80.ms);       // false: virtual pads have no motors
                    }
                },
                AxisMove(p, a, v) => {
                    if a == gamepad.Axis.RightTrigger { ship.boosting = v > 0.5; }
                },
                _ => {},
            }
        }
        if player >= 0 { ref ship.update(pads, player, dt); }
        print("ship at ({int(ship.pos.x)}, {int(ship.pos.y)}), {ship.shots} shots, boost {ship.boosting}");
    }
}
