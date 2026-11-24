// std.audio's WAV decoder on files built in memory: PCM at 8, 16, 24 and
// 32 bits, 32- and 64-bit float, WAVE_FORMAT_EXTENSIBLE, more than two
// channels, odd-sized chunks before the data, a truncated data chunk,
// and the files it must refuse.

import std.audio;
import std.io.fs;

fn put16(ref List<u8> b, int v) {
    ref b.push(u8.wrap(v));
    ref b.push(u8.wrap(v >> 8));
}

fn put32(ref List<u8> b, int v) {
    put16(ref b, v);
    put16(ref b, v >> 16);
}

fn putTag(ref List<u8> b, str t) { for i in 0..4 { ref b.push(t.byteAt(i)); } }

// wav builds a RIFF WAVE file around data.
fn wav(int tag, int channels, int rate, int bits, view List<u8> data, bool extensible = false, bool junk = false) : List<u8> {
    var b = List<u8>();
    putTag(ref b, "RIFF");
    put32(ref b, 0);     // decoders ignore the RIFF size; real files are often wrong
    putTag(ref b, "WAVE");
    if junk {
        putTag(ref b, "LIST");
        put32(ref b, 3);  // odd: a pad byte follows
        ref b.push(1);
        ref b.push(2);
        ref b.push(3);
        ref b.push(0);
    }
    putTag(ref b, "fmt ");
    put32(ref b, extensible ? 40 : 16);
    put16(ref b, extensible ? 65534 : tag);
    put16(ref b, channels);
    put32(ref b, rate);
    put32(ref b, rate * channels * bits / 8);
    put16(ref b, channels * bits / 8);
    put16(ref b, bits);
    if extensible {
        put16(ref b, 22);
        put16(ref b, bits);
        put32(ref b, 3);
        put16(ref b, tag);
        for x in [0, 0, 0, 0, 16, 0, 128, 0, 0, 170, 0, 56, 155, 113] { ref b.push(u8(x)); }
    }
    putTag(ref b, "data");
    put32(ref b, data.len());
    for x in data { ref b.push(x); }
    b
}

// show prints a sound's shape and its samples in 24-bit steps.
fn show(str what, audio.Sound ! audio.AudioError r) {
    match r {
        Ok(s) => showSound(what, s),
        Err(e) => print("{what}: {e}"),
    }
}

fn showSound(str what, audio.Sound s) {
    var t = StrBuf.new();
    for x in s.samples() { ref t.write(" {int(x * 8388608.0)}"); }
    print("{what}: {s.frames()} frames x {s.channels()} at {s.rate()} Hz:{t.str()}");
}

fn main() {
    // 8-bit is unsigned around 128
    let List<u8> u8s = [0, 64, 128, 192, 255];
    show("u8", audio.decodeWav(wav(1, 1, 8000, 8, u8s)));

    var List<u8> d16 = List<u8>();
    for v in [-32768, -1, 0, 1, 16384, 32767] { put16(ref d16, v); }
    show("s16 stereo", audio.decodeWav(wav(1, 2, 44100, 16, d16)));
    show("s16 junk chunk", audio.decodeWav(wav(1, 2, 44100, 16, d16, junk: true)));

    var List<u8> d24 = List<u8>();
    for v in [-8388608, -1, 0, 1, 4194304, 8388607] {
        put16(ref d24, v);
        ref d24.push(u8.wrap(v >> 16));
    }
    show("s24", audio.decodeWav(wav(1, 1, 48000, 24, d24)));
    show("s24 extensible", audio.decodeWav(wav(1, 1, 48000, 24, d24, extensible: true)));

    var List<u8> d32 = List<u8>();
    for v in [-2147483648, -256, 0, 256, 1073741824, 2147483647] { put32(ref d32, v); }
    show("s32", audio.decodeWav(wav(1, 2, 96000, 32, d32)));

    var List<u8> f32s = List<u8>();
    for x in [-1.0f32, -0.5, 0.0, 0.25, 0.125, 1.0] { put32(ref f32s, int(core.bitcast<u32>(x))); }
    show("f32", audio.decodeWav(wav(3, 1, 22050, 32, f32s)));
    show("f32 extensible", audio.decodeWav(wav(3, 2, 22050, 32, f32s, extensible: true)));

    var List<u8> f64s = List<u8>();
    let List<f64> xs = [-0.75, 0.5, 0.0625];
    for x in xs {
        let u = core.bitcast<u64>(x);
        put32(ref f64s, int(u & 4294967295));
        put32(ref f64s, int(u >> 32));
    }
    show("f64", audio.decodeWav(wav(3, 1, 22050, 64, f64s)));

    // six channels fold to their first two
    var List<u8> d6 = List<u8>();
    for f in 0..2 { for ch in 0..6 { put16(ref d6, (f * 6 + ch) * 256); } }
    show("5.1", audio.decodeWav(wav(1, 6, 48000, 16, d6)));

    // a data chunk that claims more than the file has: what is there plays
    var cut = wav(1, 1, 8000, 16, d16);
    ref cut.truncate(cut.len() - 3);
    show("truncated", audio.decodeWav(cut));

    // refused
    show("mp3 in wav", audio.decodeWav(wav(85, 1, 8000, 16, d16)));
    show("12-bit", audio.decodeWav(wav(1, 1, 8000, 12, d16)));
    show("no rate", audio.decodeWav(wav(1, 1, 0, 16, d16)));
    let List<u8> junk = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13];
    show("not wav", audio.decodeWav(junk));
    show("decode junk", audio.decode(junk));
    let List<u8> ogg = [79, 103, 103, 83, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0];
    show("ogg", audio.decode(ogg));
    var noData = wav(1, 1, 8000, 16, d16);
    ref noData.truncate(36);
    show("no data", audio.decodeWav(noData));
    var rifx = wav(1, 1, 8000, 16, d16);
    ref rifx.set(3, 88);
    show("rifx", audio.decodeWav(rifx));

    // through a file, with decode picking the format
    let path = "audio_wav_test.wav";
    fs.writeBytes(path, wav(1, 2, 44100, 16, d16)).expect("write");
    show("load", audio.load(path));
    // and a block at a time
    match audio.openDecoder(path) {
        Ok(d) => {
            var dec = d;
            var List<f32> got = List<f32>();
            while (ref dec.read(ref got, 2)).or(0) > 0 { }
            showSound("{dec.kind()} decoder", audio.Sound.fromSamples(got, dec.channels(), dec.rate()));
        },
        Err(e) => print("decoder: {e}"),
    }
    fs.remove(path).expect("remove");
    match audio.load("no_such_file.wav") {
        Ok(s) => print("loaded a missing file"),
        Err(e) => match e {
            Io(why) => print("missing file: Io error"),
            _ => print("missing file: {e}"),
        },
    }
}
