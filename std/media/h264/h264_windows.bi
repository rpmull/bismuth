// h264 here: bic links bundled C libraries into Linux executables only so
// far, so there is no encoder (Encoder.new returns UNAVAILABLE).

fn encoderAvailable() : bool { false }
fn createEncoder(*u8 out) : int { -1 }
fn destroyEncoder(*u8 enc) {}
