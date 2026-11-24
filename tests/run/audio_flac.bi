// std.audio's FLAC decoder on files made by flac 1.4 (testdata/audio,
// made by make.sh): 8, 16 and 24 bits, mono, stereo with every channel
// decorrelation and 5.1 (folded to its first two channels), fixed and LPC
// predictors, wasted bits, escaped partitions, an odd sample rate and
// block size. Each file decodes whole (load) and through a Decoder read
// in uneven pieces, rewound and read again; the samples, turned back into
// integers, hash to what `flac -d` gives (make.sh's check prints it).

import std.audio;
import std.io.fs;

// hash is FNV-1a over the samples as bits-bit integers.
fn hash(view Slice<f32> xs, int bits) : u64 {
    let scale = f32(1 << (bits - 1));
    var u64 h = 14695981039346656037;
    for x in xs {
        let v = int(x * scale);
        h = (h ^ u64(v & 4294967295)) * 1099511628211;
    }
    h
}

fn check(str name, int bits) : void ! audio.AudioError {
    let path = "testdata/audio/{name}";
    let s = audio.load(path)?;
    let whole = hash(s.samples(), bits);
    var d = audio.openDecoder(path)?;
    var List<f32> got = List<f32>();
    var piece = 1;
    loop {
        let n = ref d.read(ref got, piece)?;
        if n == 0 { break; }
        piece = piece * 3 + 7;
    }
    let streamed = hash(got.asSlice(), bits);
    ref d.rewind()?;
    var List<f32> again = List<f32>();
    while ref d.read(ref again, 5000)? > 0 { }
    let rewound = hash(again.asSlice(), bits);
    print("{name}: {s.frames()} frames x {s.channels()} at {s.rate()} Hz, {d.kind()} says {d.frames()}, hash {whole:x}, streamed {streamed == whole}, rewound {rewound == whole}");
}

fn main() : void ! audio.AudioError {
    check("flac_s16_44k.flac", 16)?;
    check("flac_s16_fixed.flac", 16)?;
    check("flac_odd.flac", 16)?;
    check("flac_s24_mono.flac", 24)?;
    check("flac_u8_8k.flac", 8)?;
    check("flac_51.flac", 16)?;
    check("flac_wasted.flac", 24)?;
    check("flac_s32.flac", 32)?;
    check("flac_noise.flac", 16)?;

    // played as a stream: at the device's own rate the mix is the file's
    // samples, looping back to the start at its end
    let song = audio.load("testdata/audio/flac_s16_44k.flac")?;
    let dev = audio.offline(44100, 2, audio.SampleFormat.F32);
    let st = dev.playStream(audio.openDecoder("testdata/audio/flac_s16_44k.flac")?, { looping: true });
    let total = song.frames() * 2 + 1000;
    dev.render(total)?;
    let out = dev.output();
    var same = 0;
    for i in 0..total * 2 {
        let want = song.samples()[(i % (song.frames() * 2))];
        let got = core.bitcast<f32>(u32(out[i * 4]) | (u32(out[i * 4 + 1]) << 8) | (u32(out[i * 4 + 2]) << 16) | (u32(out[i * 4 + 3]) << 24));
        if got == want { same += 1; }
    }
    print("stream: {same} of {total * 2} samples match, playing {st.isPlaying()}");
    st.voice().setLoop(false);
    dev.render(song.frames())?;
    print("loop off: playing {st.isPlaying()}, voices {dev.playing()}");
    dev.close();

    // damaged files
    var b = fs.read("testdata/audio/flac_s16_44k.flac").expect("read");
    let full = audio.decode(b)?;
    // a flipped bit in a frame: that frame is dropped (its CRC fails)
    ref b.set(b.len() / 2, b[b.len() / 2] ^ 16);
    let hurt = audio.decode(b)?;
    print("flipped bit: {hurt.frames() < full.frames()}, {full.frames() - hurt.frames()} frames dropped");
    // cut short: the frames before the cut play
    ref b.truncate(b.len() / 3);
    match audio.decode(b) {
        Ok(s) => print("truncated: {s.frames()} frames"),
        Err(e) => print("truncated: {e}"),
    }
    ref b.truncate(20);
    match audio.decode(b) {
        Ok(s) => print("no STREAMINFO: {s.frames()} frames"),
        Err(e) => print("no STREAMINFO: {e}"),
    }
}
