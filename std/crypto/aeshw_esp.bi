// AES on the ESP32 chips (aeshw.bi): no AES instructions; the portable tables run,
// and these are never called.

fn aesHwDetect() : bool { false }

fn aesEncryptHw(*u8 rk, int rounds, *u8 src, *u8 dst, int count) unsafe { }

fn aesCtrHw(*u8 rk, int rounds, *u8 j0, *u8 src, *u8 dst, int n) unsafe { }
