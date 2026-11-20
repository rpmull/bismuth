// gamepad on macOS: not yet. IOKit HID (or GameController.framework) is
// the way in; until then open() says so, and the shared parts (mappings,
// deadzones, the translators) still work.

const PLATFORM = "Mac OS X";

struct Sys {
    int unused;
}

fn sysZero() : Sys { Sys { unused: 0 } }

fn sysOpen(*Hub s) : void ! GamepadError {
    GamepadError.Unsupported("gamepads are not supported on macOS yet (IOKit HID is planned)")
}

fn sysBackend(*Hub s) : str { "none" }

fn sysPump(*Hub s) {}

fn sysRumble(*Hub s, int pad, int low, int high, int nanos) : bool { false }

fn sysClose(*Hub s) {}
