# Gamepads

`std.gamepad` reads game controllers: Xbox, PlayStation, Switch and most
USB and Bluetooth pads, in one standard layout, with connect and disconnect
events, deadzones and rumble. Like `std.window`, it loads what it needs
from the system and adds no dependencies such as SDL.

| OS | Backend | Rumble |
|---|---|---|
| Linux | evdev (`/dev/input/event*`), hotplug through inotify | `FF_RUMBLE`, where the driver has it |
| Windows | XInput (`xinput1_4.dll`, else `xinput9_1_0.dll`), loaded at run time | both motors |
| macOS | not yet: `open` returns `GamepadError.Unsupported` | |

## The layout

Every pad is read as an Xbox pad. `gamepad.Button` has `A`, `B`, `X`, `Y`,
`Back`, `Guide`, `Start`, `LeftStick`, `RightStick`, `LeftShoulder`,
`RightShoulder` and the four `Dpad` directions; `A` is the bottom face
button on every pad (cross on a PlayStation pad, B on a Nintendo one), so
"press A to jump" means the same thumb position everywhere.
`gamepad.Axis` has `LeftX`, `LeftY`, `RightX`, `RightY`, `LeftTrigger`
and `RightTrigger`. Sticks read -1 to 1 with **y positive down**, as
window and mouse coordinates are; triggers read 0 to 1.

## A game loop

```bismuth
let pads = gamepad.open()?;
defer pads.close();
while running {
    for e in pads {                          // reads the pads, never blocks
        match e {
            Connected(p) => print("{pads.name(p)} is pad {p}"),
            Disconnected(p) => pausePlayer(p),
            ButtonDown(p, b) => if b == gamepad.Button.Start { togglePause(); },
            _ => {},
        }
    }
    player.pos = player.pos + pads.leftStick(0) * speed * dt;   // (0, 0) when pad 0 isn't there
    if pads.down(0, gamepad.Button.A) { player.jump(); }
    // draw a frame
}
```

Iterating `Gamepads` works as iterating a `Window` does: each `for` loop
reads the devices once and yields the events since the last one.

| Event | Fields |
|---|---|
| `Connected` | `pad`: pads plugged in before `open` come first |
| `Disconnected` | `pad`: its state reads as all zero from then on |
| `ButtonDown`, `ButtonUp` | `pad`, `button` |
| `AxisMove` | `pad`, `axis`, `value` (after the deadzone; only when it changes) |

Pads are numbered from 0 as they connect, each taking the lowest free
number, so the first pad is pad 0 until it is unplugged. Between events,
query state with `down(pad, button)`, `axis(pad, axis)`, `leftStick(pad)`,
`rightStick(pad)` and `state(pad)` (a whole `Frame`); a pad that isn't
connected reads as at rest. A program that only polls state calls
`pads.update()` once a frame instead of iterating. `count()`, `list()`,
`name(pad)` and `guid(pad)` describe what is connected.

## Deadzones

A stick at rest never reads exactly zero, so small values are cut off.
`std.gamepad` uses **radial** deadzones with **rescaling**: the stick's
position is a vector, nothing happens inside the deadzone's circle, and
past it the length is rescaled so it starts again from 0. The direction is
kept, diagonals don't snap to the axes, aiming just past the edge gives
a small value instead of a jump, and a stick's square corners are clamped
to the unit circle.

```bismuth
pads.setDeadzones({ left: 0.2, right: 0.2, trigger: 0.1, outer: 0.95 });
let v = gamepad.radial(vec2(0.61, 0.0), 0.24, 0.98);   // (0.5, 0): half way through the live zone
```

The defaults, `left: 0.24`, `right: 0.27`, `trigger: 0.12`, `outer: 0.98`,
are the thresholds Microsoft recommends for XInput. Past `outer`, a stick
or trigger reads as fully pressed, which makes worn sticks reach 1.
`rawState(pad)` gives the values before deadzones.

## Rumble

```bismuth
pads.rumble(p, 0.3, 0.8, 200.ms);    // low-frequency (strong) and high-frequency (weak) motors, 0 to 1
pads.rumble(p, 0.0, 0.0, 0.s);       // stop
```

`rumble` returns `false` when the pad has no motors (`canRumble(p)`) or the
driver refuses. On Linux it uploads an `FF_RUMBLE` effect of that length;
on Windows the motors stop at the first read after the time runs out.

## Pads that aren't Xbox pads

On Windows, XInput only sees Xbox-style pads (Steam Input and tools like
DS4Windows present others as one). On Linux, pads whose driver follows the
kernel's gamepad layout need nothing; for the others, `std.gamepad` reads
mappings in the format of SDL's
[GameControllerDB](https://github.com/mdqinc/SDL_GameControllerDB), the
community list that SDL games use:

```
030000004c050000cc09000011810000,PS4 Controller,a:b0,b:b1,back:b8,dpdown:h0.4,...,platform:Linux,
```

A small set of lines ships with the module (PlayStation 3, 4 and 5 pads,
the Switch Pro controller, 8BitDo pads, the Logitech Dual Action and the
Steam Deck), under the database's zlib licence. For any other pad, add its
lines, or the whole file:

```bismuth
let n = pads.addMappings(fs.readText("gamecontrollerdb.txt")?)?;   // lines for other OSes are skipped
```

`Options.mappings` does the same at `open`, and the `SDL_GAMECONTROLLERCONFIG`
variable that SDL reads works too. `gamepad.parseMapping(line)` parses one
line and `Mapping.str()` writes it back.

## Virtual pads, replays and tests

`addVirtual(name)` adds a pad that the program drives with
`setVirtual(pad, frame)`: events and deadzones work as for a device. It
suits replays, bots, an on-screen pad, and tests, which can't plug in a
pad. With `open({ devices: false })` there are only virtual pads, on any
OS, macOS included. This program replays six recorded frames into a ship:

```bismuth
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
```

```
replay connected as pad 0
ship at (0, 0), 0 shots, boost false
ship at (0, 0), 0 shots, boost false
ship at (50, 0), 1 shots, boost false
ship at (200, 0), 1 shots, boost true
ship at (200, -150), 1 shots, boost true
ship at (200, -150), 1 shots, boost false
```

The twitch in the second frame stays inside the deadzone, so the ship
doesn't move; the shot fires once, on the `ButtonDown`; holding the
trigger past half boosts.

## Implementation

Each backend turns what the system gives into a `Frame`, the standard
layout's buttons and axes, and the shared code compares frames, applies
deadzones and queues events. The translators are pure code compiled on
every OS, so CI, which has no pads, tests them with synthetic input:
`gamepad.Evdev` takes a `DeviceInfo` (what the `EVIOCG*` ioctls report)
and `RawEvent`s, and `gamepad.fromXInput` takes an `XINPUT_STATE`.

- **Linux.** Every `/dev/input/event*` node with joystick or gamepad
  buttons is a pad. Its buttons, axes and hats are numbered as SDL numbers
  them, so database lines apply; `SYN_DROPPED` makes it re-read the
  device's state. inotify on `/dev/input` notices new nodes (when it can't
  watch, the directory is listed once a second). Reading the nodes needs
  the access logind gives the seat's user to joysticks, or the `input`
  group.
- **Windows.** XInput has four slots and no notifications: connected
  slots are read every time, empty ones once a second, as reading an empty
  slot is slow. `XInputGetStateEx` is used where `xinput1_4.dll` has it,
  for the Guide button.
- **macOS.** Planned: IOKit HID.

The full reference is in [`docs/stdlib.md`](../docs/stdlib.md#gamepad).
