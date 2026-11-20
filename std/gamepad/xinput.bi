// XInput translation: an XINPUT_STATE to the standard layout. Pure code,
// shared by every OS so it is tested everywhere; gamepad_windows.bi reads
// the states.

// XInputState is XINPUT_STATE (xinput.h): a packet number that changes
// when anything does, then XINPUT_GAMEPAD.
struct XInputState {
    u32 packet;
    u16 buttons;          // XINPUT_GAMEPAD_* bits
    u8  leftTrigger;      // 0..255
    u8  rightTrigger;
    i16 thumbLX;          // -32768..32767, y positive up
    i16 thumbLY;
    i16 thumbRX;
    i16 thumbRY;
}

comptime assert sizeof(XInputState) == 16;

fn xinputZero() : XInputState {
    XInputState { packet: 0, buttons: 0, leftTrigger: 0, rightTrigger: 0, thumbLX: 0, thumbLY: 0, thumbRX: 0, thumbRY: 0 }
}

fn thumb(i16 v) : f32 {
    let x = f32(int(v)) / 32767.0;
    x < -1.0 ? -1.0 : x
}

// fromXInput gives the standard layout's frame for a state: y flipped to
// point down, triggers scaled to 0..1. The Guide button (0x0400) is only
// reported by XInputGetStateEx.
fn fromXInput(view XInputState s) : Frame {
    let w = int(s.buttons);
    var b = u32(0);
    // XINPUT_GAMEPAD_ bit -> Button.index()
    if (w & 4096) != 0 { b = b | 1; }          // A
    if (w & 8192) != 0 { b = b | 2; }          // B
    if (w & 16384) != 0 { b = b | 4; }         // X
    if (w & 32768) != 0 { b = b | 8; }         // Y
    if (w & 32) != 0 { b = b | 16; }           // BACK
    if (w & 1024) != 0 { b = b | 32; }         // guide
    if (w & 16) != 0 { b = b | 64; }           // START
    if (w & 64) != 0 { b = b | 128; }          // LEFT_THUMB
    if (w & 128) != 0 { b = b | 256; }         // RIGHT_THUMB
    if (w & 256) != 0 { b = b | 512; }         // LEFT_SHOULDER
    if (w & 512) != 0 { b = b | 1024; }        // RIGHT_SHOULDER
    if (w & 1) != 0 { b = b | 2048; }          // DPAD_UP
    if (w & 2) != 0 { b = b | 4096; }          // DPAD_DOWN
    if (w & 4) != 0 { b = b | 8192; }          // DPAD_LEFT
    if (w & 8) != 0 { b = b | 16384; }         // DPAD_RIGHT
    Frame {
        buttons: b,
        axes: [
            thumb(s.thumbLX), -thumb(s.thumbLY), thumb(s.thumbRX), -thumb(s.thumbRY),
            f32(int(s.leftTrigger)) / 255.0, f32(int(s.rightTrigger)) / 255.0,
        ],
    }
}
