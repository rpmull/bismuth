// std.gamepad keeps its device state behind the handle and the
// translator, and a button is not a number.
// error: 10:19: error: field p of Gamepads is private
// error: 13:15: error: field axis of Evdev is private
// error: 14:17: error: << needs integers, got i64 and Button
import std.gamepad;

fn main() {
    let pads = gamepad.open({ devices: false }).expect("opens");
    let raw = pads.p;
    let info = gamepad.DeviceInfo { name: "pad", bus: 3, vendor: 1, product: 2, version: 3, keys: [304], abs: [] };
    let ev = gamepad.Evdev.new(info, null);
    let x = ev.axis[0];
    let bit = 1 << gamepad.Button.A;
}
