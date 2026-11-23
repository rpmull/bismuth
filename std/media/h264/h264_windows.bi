// h264 on Windows: OpenH264's encoder, built by bic from third_party/openh264
// (cbuild's "openh264" recipe, with a C++ compiler for x86_64-windows-gnu
// such as zig c++ or mingw-w64's g++) and linked into the program.

@link(static: "openh264") unsafe extern c fn WelsCreateSVCEncoder(*u8 out) : i32;
@link(static: "openh264") unsafe extern c fn WelsDestroySVCEncoder(*u8 enc);

fn encoderAvailable() : bool { true }
fn createEncoder(*u8 out) : int unsafe { int(WelsCreateSVCEncoder(out)) }
fn destroyEncoder(*u8 enc) unsafe { WelsDestroySVCEncoder(enc); }
