// Gamepad input as events: a virtual pad (no hardware needed) moves a
// menu cursor with the d-pad or the stick, and A picks an entry.
import std.gamepad;

fn main() {
    let pads = gamepad.open({ devices: false }).expect("virtual pads work everywhere");
    defer pads.close();
    let pad = pads.addVirtual("menu tester").expect("a free pad number");
    let List<str> items = ["New game", "Continue", "Options", "Quit"];
    var cursor = 0;

    var f = gamepad.Frame { buttons: 0, axes: [0.0, 0.0, 0.0, 0.0, 0.0, 0.0] };
    var List<gamepad.Frame> script = [];
    ref f.press(gamepad.Button.DpadDown);  ref script.push(f);   // down
    ref f.release(gamepad.Button.DpadDown); ref script.push(f);
    ref f.set(gamepad.Axis.LeftY, 0.1);    ref script.push(f);   // a drift inside the deadzone: ignored
    ref f.set(gamepad.Axis.LeftY, 0.9);    ref script.push(f);   // the stick pushed down
    ref f.set(gamepad.Axis.LeftY, 0.0);    ref script.push(f);
    ref f.press(gamepad.Button.A);         ref script.push(f);   // pick

    var stickWasDown = false;
    for frame in script {
        pads.setVirtual(pad, frame);
        for e in pads {
            match e {
                Connected(p) => print("{pads.name(p)} is pad {p}"),
                ButtonDown(p, b) => {
                    if b == gamepad.Button.DpadDown { cursor = (cursor + 1) % items.len(); }
                    if b == gamepad.Button.DpadUp { cursor = (cursor + items.len() - 1) % items.len(); }
                    if b == gamepad.Button.A { print("picked {items[cursor]}"); }
                },
                _ => {},
            }
        }
        // the stick moves the cursor once per push, not once per frame
        let down = pads.leftStick(pad).y > 0.5;
        if down && !stickWasDown { cursor = (cursor + 1) % items.len(); }
        stickWasDown = down;
        print("> {items[cursor]}");
    }
}
