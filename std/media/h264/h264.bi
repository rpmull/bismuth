// h264: H.264 video encoding with OpenH264 (Cisco's encoder), built into
// the program. Using the encoder is what links it in: bic compiles
// third_party/openh264 with the build machine's C++ compiler (once; the
// objects are cached) and links it statically, with no libstdc++ and no
// libopenh264 needed at run time, on Linux, macOS and Windows (x86-64);
// where it is not linked new returns H264Error with code UNAVAILABLE.
//
//   let enc = h264.Encoder.new({ width: 640, height: 480, fps: 30.0, bitrate: 1_000_000 })?;
//   let f = enc.encode(i420, ms)?;      // a frame's NAL units, Annex B
//   if f.key { ... }                     // an IDR frame, with SPS and PPS
//
// Frames are I420 (YUV 4:2:0, planar): the Y plane (width x height
// bytes), then U and V (each width/2 x height/2). Width and height must
// be even.

import std.interop.com;

// H264Error is OpenH264's return code (cmResultSuccess is 0), or one of
// this module's codes.
struct H264Error {
    int code;
    str message;

    fn format(view self, ref StrBuf b, str spec) { ref b.write("{self.message} (h264 code {self.code})"); }
}

const UNAVAILABLE = -1;     // no encoder on this OS
const INVALID = -2;         // bad options or a frame of the wrong size

// Options for Encoder.new.
struct Options {
    int width = 0;
    int height = 0;
    f32 fps = 30.0;
    int bitrate = 1000000;     // target bits per second
    bool screen = false;       // true: screen content, false: camera video
    int keyInterval = 0;       // frames between IDR frames; 0: only the first
}

// Frame is one encoded frame: NAL units with start codes (Annex B), empty
// when the encoder skipped the frame to keep the bit rate.
struct Frame {
    List<u8> data;
    bool key;       // an IDR frame: decodable on its own (with SPS and PPS)
    bool skipped;
}

// Encoder is an OpenH264 encoder. Copies share it; it is destroyed when
// the last one goes away. Use it from one thread at a time.
struct Encoder {
    priv *EncBox b;
}

struct EncBox {
    int rc;
    *u8 enc;        // ISVCEncoder*
    int width;
    int height;
    *u8 pic;        // SSourcePicture
    *u8 info;       // SFrameBSInfo
}

// The C ABI layouts (LP64), from codec_api.h and codec_app_def.h.
const PARAM_SIZE = 24;          // SEncParamBase
const PIC_SIZE = 80;            // SSourcePicture
const INFO_SIZE = 7192;         // SFrameBSInfo
const LAYER_SIZE = 56;          // SLayerBSInfo
const FORMAT_I420 = 23;
const OPTION_IDR_INTERVAL = 1;
const OPTION_TRACE_LEVEL = 25;
const FRAME_IDR = 1;
const FRAME_SKIP = 4;

// ISVCEncoder's methods, by vtable slot.
type InitializeFn = extern c fn(*u8, *u8) : i32;            // 0
type UninitializeFn = extern c fn(*u8) : i32;               // 3
type EncodeFrameFn = extern c fn(*u8, *u8, *u8) : i32;      // 4
type ForceIntraFrameFn = extern c fn(*u8, i32, i32) : i32;  // 6
type SetOptionFn = extern c fn(*u8, i32, *u8) : i32;        // 7

// available reports whether this program can encode (Linux, macOS, Windows).
fn available() : bool { encoderAvailable() }

fn put32(*u8 p, int off, int v) unsafe { mem.cast<i32>(mem.offset(p, off))[0] = i32(v); }
fn get32(*u8 p, int off) : int unsafe { int(mem.cast<i32>(mem.offset(p, off))[0]) }
fn getPtr(*u8 p, int off) : *u8 unsafe { mem.cast<*u8>(mem.offset(p, off))[0] }

impl Encoder {
    // new makes an encoder for frames of the options' size.
    fn new(Options o) : Encoder ! H264Error unsafe {
        if o.width <= 0 || o.height <= 0 || o.width % 2 != 0 || o.height % 2 != 0 {
            return H264Error { code: INVALID, message: "h264: width and height must be even and positive, not {o.width}x{o.height}" };
        }
        if !encoderAvailable() {
            return H264Error { code: UNAVAILABLE, message: "h264: OpenH264 is not linked into programs for this platform" };
        }
        var enc = mem.null<u8>();
        let rc = createEncoder(mem.cast<u8>(mem.addr(enc)));
        if rc != 0 || mem.isNull(enc) { return H264Error { code: rc, message: "h264: WelsCreateSVCEncoder failed" }; }
        // quiet: OpenH264 logs warnings to stderr by default
        var level = i32(0);
        let SetOptionFn setOpt = com.method(enc, 7);
        setOpt(enc, i32(OPTION_TRACE_LEVEL), mem.cast<u8>(mem.addr(level)));
        let p = core.calloc(1, PARAM_SIZE);
        put32(p, 0, if o.screen { 1 } else { 0 });          // iUsageType
        put32(p, 4, o.width);                                // iPicWidth
        put32(p, 8, o.height);                               // iPicHeight
        put32(p, 12, o.bitrate);                             // iTargetBitrate
        put32(p, 16, 1);                                     // iRCMode: RC_BITRATE_MODE
        mem.cast<f32>(mem.offset(p, 20))[0] = o.fps;         // fMaxFrameRate
        let InitializeFn init = com.method(enc, 0);
        let irc = init(enc, p);
        core.free(p);
        if irc != 0 {
            destroyEncoder(enc);
            return H264Error { code: int(irc), message: "h264: cannot initialize the encoder for {o.width}x{o.height} at {o.bitrate} bit/s" };
        }
        if o.keyInterval > 0 {
            var iv = i32(o.keyInterval);
            setOpt(enc, i32(OPTION_IDR_INTERVAL), mem.cast<u8>(mem.addr(iv)));
        }
        let b = mem.alloc<EncBox>(1);
        mem.write(b, 0, EncBox { rc: 1, enc: enc, width: o.width, height: o.height, pic: core.calloc(1, PIC_SIZE), info: core.calloc(1, INFO_SIZE) });
        Encoder { b: b }
    }

    fn width(view self) : int unsafe { self.b[0].width }
    fn height(view self) : int unsafe { self.b[0].height }

    // encode encodes an I420 frame (width*height*3/2 bytes); ms is its
    // time stamp in milliseconds.
    fn encode(view self, view List<u8> i420, int ms) : Frame ! H264Error unsafe {
        let w = self.b[0].width;
        let h = self.b[0].height;
        if i420.len() < w * h * 3 / 2 {
            return H264Error { code: INVALID, message: "h264: a {w}x{h} I420 frame is {w * h * 3 / 2} bytes, not {i420.len()}" };
        }
        let pic = self.b[0].pic;
        let y = i420.slot(0);
        put32(pic, 0, FORMAT_I420);
        put32(pic, 4, w);
        put32(pic, 8, w / 2);
        put32(pic, 12, w / 2);
        put32(pic, 16, 0);
        let planes = mem.cast<*u8>(mem.offset(pic, 24));
        planes[0] = y;
        planes[1] = mem.offset(y, w * h);
        planes[2] = mem.offset(y, w * h + w * h / 4);
        planes[3] = mem.null<u8>();
        put32(pic, 56, w);
        put32(pic, 60, h);
        mem.cast<i64>(mem.offset(pic, 64))[0] = ms;
        let info = self.b[0].info;
        core.memset(info, 0, INFO_SIZE);
        let enc = self.b[0].enc;
        let EncodeFrameFn f = com.method(enc, 4);
        let rc = f(enc, pic, info);
        if rc != 0 { return H264Error { code: int(rc), message: "h264: EncodeFrame failed" }; }
        let typ = get32(info, 7176);
        if typ == FRAME_SKIP { return Frame { data: List<u8>(), key: false, skipped: true }; }
        // each layer's NAL units are contiguous in its buffer
        var total = 0;
        let layers = get32(info, 0);
        var l = 0;
        while l < layers {
            let li = mem.offset(info, 8 + l * LAYER_SIZE);
            let lens = mem.cast<i32>(getPtr(li, 24));
            var k = 0;
            while k < get32(li, 16) {
                total += int(lens[k]);
                k += 1;
            }
            l += 1;
        }
        let out = mem.alloc<u8>(if total > 0 { total } else { 1 });
        var at = 0;
        l = 0;
        while l < layers {
            let li = mem.offset(info, 8 + l * LAYER_SIZE);
            let lens = mem.cast<i32>(getPtr(li, 24));
            var n = 0;
            var k = 0;
            while k < get32(li, 16) {
                n += int(lens[k]);
                k += 1;
            }
            mem.copy(mem.offset(out, at), getPtr(li, 32), n);
            at += n;
            l += 1;
        }
        Frame { data: List<u8>.fromRaw(out, total, if total > 0 { total } else { 1 }), key: typ == FRAME_IDR, skipped: false }
    }

    // forceKey makes the next frame an IDR frame.
    fn forceKey(view self) unsafe {
        let enc = self.b[0].enc;
        let ForceIntraFrameFn f = com.method(enc, 6);
        f(enc, i32(1), i32(-1));
    }

    fn clone(view self) : Encoder unsafe {
        core.atomicAdd(mem.addr(self.b[0].rc), 1);
        Encoder { b: self.b }
    }

    fn drop(ref self) unsafe {
        if core.atomicAdd(mem.addr(self.b[0].rc), -1) != 1 { return; }
        let enc = self.b[0].enc;
        let UninitializeFn u = com.method(enc, 3);
        u(enc);
        destroyEncoder(enc);
        core.free(self.b[0].pic);
        core.free(self.b[0].info);
        mem.free(self.b);
    }

    fn format(view self, ref StrBuf b, str spec) unsafe { ref b.write("Encoder({self.b[0].width}x{self.b[0].height})"); }
}
