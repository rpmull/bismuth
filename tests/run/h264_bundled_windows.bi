// std.media.h264 on Windows: OpenH264's encoder, which bic builds from
// third_party/openh264 (C++, with a compiler for x86_64-windows-gnu such as
// zig c++ or mingw-w64's g++) and links into the executable, with no
// libstdc++ or openh264 DLL at run time. The same frames as
// tests/h264/encode.bi, which the Linux tests run: a moving gradient, an
// IDR frame every 5, one forced; each frame's NAL unit types (7 SPS, 8
// PPS, 5 IDR slice, 1 slice).
import std.media.h264;

const W = 160;
const H = 120;

fn frame(int t) : List<u8> {
    var b = List<u8>.withCapacity(W * H * 3 / 2);
    var y = 0;
    while y < H {
        var x = 0;
        while x < W {
            ref b.push(u8((x * 2 + y + t * 3) & 255));
            x += 1;
        }
        y += 1;
    }
    var i = 0;
    while i < W * H / 2 {
        ref b.push(u8(128 + ((i / W + t) & 15)));
        i += 1;
    }
    b
}

// nalTypes lists the types of the NAL units of an Annex B stream.
fn nalTypes(view List<u8> d) : List<int> {
    var r = List<int>();
    var i = 0;
    while i + 3 < d.len() {
        if d[i] == u8(0) && d[i + 1] == u8(0) && d[i + 2] == u8(1) {
            ref r.push(int(d[i + 3]) & 31);
            i += 3;
        } else {
            i += 1;
        }
    }
    r
}

fn main() : void ! h264.H264Error {
    print("available {h264.available()}");
    let enc = h264.Encoder.new({ width: W, height: H, fps: 30.0, bitrate: 2000000, keyInterval: 5 })?;
    print("{enc} {enc.width()}x{enc.height()}");
    var bytes = 0;
    var t = 0;
    while t < 12 {
        if t == 8 { enc.forceKey(); }
        let f = enc.encode(frame(t), t * 33)?;
        let starts = f.data.len() > 4 && f.data[0] == u8(0) && f.data[1] == u8(0) && f.data[2] == u8(0) && f.data[3] == u8(1);
        print("frame {t}: key {f.key} skipped {f.skipped} start code {starts} nal types {nalTypes(f.data)}");
        bytes += f.data.len();
        t += 1;
    }
    print("some bytes {bytes > 0}");
    let copy = enc;
    print("copy {copy}");
    print("{h264.Encoder.new({ width: 0, height: 48 })}");
    print("{enc.encode(List<u8>(), 0)}");
}
