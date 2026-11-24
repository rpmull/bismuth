// WAV (RIFF WAVE) decoding: PCM at 8, 16, 24 and 32 bits, 32- and 64-bit
// float, and WAVE_FORMAT_EXTENSIBLE holding either. Big-endian RIFX
// files are refused.

const WAVE_PCM = 1;
const WAVE_FLOAT = 3;
const WAVE_EXTENSIBLE = 65534;

fn le16(view List<u8> b, int at) : int { int(b[at]) | (int(b[at + 1]) << 8) }

fn le32(view List<u8> b, int at) : int { le16(b, at) | (le16(b, at + 2) << 16) }

// WavInfo is what a WAV file's header says about its samples.
struct WavInfo {
    int channels;
    int rate;
    int bits;
    bool flt;
    int align;      // bytes per frame
    int dataAt;
    int frames;
}

// decodeWav decodes a WAV file's bytes.
fn decodeWav(view List<u8> b) : Sound ! AudioError {
    let w = wavOpen(b)?;
    let outCh = w.channels > 2 ? 2 : w.channels;
    var out = List<f32>.withCapacity(w.frames * outCh);
    wavConvert(b, w, 0, w.frames, ref out);
    Sound { d: new SoundData { samples: out, frames: w.frames, channels: outCh, rate: w.rate } }
}

// wavOpen reads a WAV file's header.
fn wavOpen(view List<u8> b) : WavInfo ! AudioError {
    if hasMagic(b, 0, "RIFX") { return AudioError.Unsupported("WAV: big-endian RIFX files"); }
    if !hasMagic(b, 0, "RIFF") || !hasMagic(b, 8, "WAVE") { return AudioError.BadData("WAV: no RIFF WAVE header"); }
    var tag = 0;
    var channels = 0;
    var rate = 0;
    var bits = 0;
    var align = 0;
    var dataAt = -1;
    var dataLen = 0;
    var at = 12;
    while at + 8 <= b.len() {
        let size = le32(b, at + 4);
        let body = at + 8;
        if hasMagic(b, at, "fmt ") {
            if size < 16 || body + 16 > b.len() { return AudioError.BadData("WAV: short fmt chunk"); }
            tag = le16(b, body);
            channels = le16(b, body + 2);
            rate = le32(b, body + 4);
            align = le16(b, body + 12);
            bits = le16(b, body + 14);
            if tag == WAVE_EXTENSIBLE {
                if size < 40 || body + 40 > b.len() { return AudioError.BadData("WAV: short extensible fmt chunk"); }
                tag = le16(b, body + 24);    // the sub-format GUID starts with the plain tag
            }
        } else if hasMagic(b, at, "data") {
            dataAt = body;
            // a streamed file may say more (or 0xFFFFFFFF) than it holds
            dataLen = size;
            if dataLen < 0 || body + dataLen > b.len() { dataLen = b.len() - body; }
            break;
        }
        if size < 0 { break; }
        at = body + size + (size & 1);
    }
    if channels == 0 { return AudioError.BadData("WAV: no fmt chunk"); }
    if dataAt < 0 { return AudioError.BadData("WAV: no data chunk"); }
    if rate <= 0 { return AudioError.BadData("WAV: sample rate {rate}"); }
    let bytes = bits / 8;
    let pcm = tag == WAVE_PCM && (bits == 8 || bits == 16 || bits == 24 || bits == 32);
    let flt = tag == WAVE_FLOAT && (bits == 32 || bits == 64);
    if !pcm && !flt {
        let what = tag == WAVE_PCM ? "{bits}-bit PCM" : (tag == WAVE_FLOAT ? "{bits}-bit float" : "format tag {tag}");
        return AudioError.Unsupported("WAV: {what}");
    }
    if align < bytes * channels { align = bytes * channels; }
    WavInfo { channels: channels, rate: rate, bits: bits, flt: flt, align: align, dataAt: dataAt, frames: dataLen / align }
}

// wavConvert appends frames from..from+n of a WAV file's data to out, as
// floats, keeping the first two channels.
fn wavConvert(view List<u8> b, view WavInfo w, int from, int n, ref List<f32> out) unsafe {
    let bytes = w.bits / 8;
    let outCh = w.channels > 2 ? 2 : w.channels;
    ref out.reserve(n * outCh);
    let p = mem.offset(mem.cast<u8>(b.asSlice().data()), w.dataAt + from * w.align);
    for i in 0..n {
        let f = mem.offset(p, i * w.align);
        for ch in 0..outCh {
            let s = mem.offset(f, ch * bytes);
            ref out.push(sampleAt(s, w.bits, w.flt));
        }
    }
}

// WavDecoder reads a WAV file 4096 frames at a time.
struct WavDecoder : Decoder {
    List<u8> b;
    WavInfo w;
    int pos = 0;

    fn next(ref self, ref List<f32> out) : bool ! AudioError {
        let n = min(4096, self.w.frames - self.pos);
        if n <= 0 { return false; }
        wavConvert(self.b, self.w, self.pos, n, ref out);
        self.pos += n;
        true
    }

    fn restart(ref self) : void ! AudioError { self.pos = 0; }
    fn kind(view self) : str { "wav" }
}

// sampleAt reads one little-endian sample as a float in -1..1.
fn sampleAt(*u8 s, int bits, bool flt) : f32 unsafe {
    if flt {
        if bits == 32 { return core.bitcast<f32>(u32(s[0]) | (u32(s[1]) << 8) | (u32(s[2]) << 16) | (u32(s[3]) << 24)); }
        var u64 v = 0;
        for k in 0..8 { v = v | (u64(s[k]) << u64(8 * k)); }
        return f32(core.bitcast<f64>(v));
    }
    match bits {
        8 => f32(int(s[0]) - 128) * 0.0078125,
        16 => f32(int(i16.wrap(int(s[0]) | (int(s[1]) << 8)))) * 0.000030517578125,
        24 => {
            var v = int(s[0]) | (int(s[1]) << 8) | (int(s[2]) << 16);
            if v >= 8388608 { v -= 16777216; }
            f32(v) * 0.00000011920928955078125
        },
        _ => {
            let v = int(i32.wrap(int(s[0]) | (int(s[1]) << 8) | (int(s[2]) << 16) | (int(s[3]) << 24)));
            f32(f64(v) * 0.0000000004656612873077392578125)
        },
    }
}
