// SHA-256 on the ESP32 chips (sha256hw.bi): no SHA instructions; the portable
// rounds run, and sha256BlocksHw is never called.

fn sha256HwDetect() : bool { false }

fn sha256BlocksHw(*u32 st, *u8 data, int count) unsafe { }
