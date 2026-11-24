// std.audio's Ogg Vorbis decoder on files made by libvorbis's oggenc and
// by ffmpeg's own Vorbis encoder (testdata/audio, made by make.sh):
// stereo, low quality, mono at 22 and 8 kHz, and 5.1 folded to its front
// left and right. Each is compared with libvorbis's decode of the same
// file (oggdec, as 16-bit FLAC in ref/): the same length, every sample
// within one 16-bit step and the RMS error under half of one. Each also
// decodes through a Decoder in uneven pieces, and again after a rewind,
// to the same samples; damaged and cut-short files play what is whole.

import std.audio;
import std.io.fs;

fn same(view Slice<f32> a, view Slice<f32> b) : bool {
    if a.len() != b.len() { return false; }
    for i in 0..a.len() {
        if a[i] != b[i] { return false; }
    }
    true
}

fn check(str name) : void ! audio.AudioError {
    let path = "testdata/audio/{name}.ogg";
    let s = audio.load(path)?;
    var d = audio.openDecoder(path)?;
    var List<f32> got = List<f32>();
    var piece = 1;
    while ref d.read(ref got, piece)? > 0 { piece = piece * 5 + 3; }
    ref d.rewind()?;
    var List<f32> again = List<f32>();
    while ref d.read(ref again, 777)? > 0 { }
    let streamed = same(got.asSlice(), s.samples()) && same(again.asSlice(), s.samples());
    var line = "{name}: {s.frames()} frames x {s.channels()} at {s.rate()} Hz, {d.kind()} says {d.frames()}, streamed {streamed}";
    if fs.exists("testdata/audio/ref/{name}.flac") {
        let r = audio.load("testdata/audio/ref/{name}.flac")?;
        let a = s.samples();
        let b = r.samples();
        var worst = 0.0f64;
        var sum = 0.0f64;
        let n = min(a.len(), b.len());
        for i in 0..n {
            // as a 16-bit encoder would have clipped it
            let x = f64(a[i]).clampTo(-1.0, 32767.0 / 32768.0);
            let e = (x - f64(b[i])).abs() * 32768.0;
            if e > worst { worst = e; }
            sum += e * e;
        }
        let rms = (sum / f64(n)).sqrt();
        line = "{line}, libvorbis's {r.frames()} frames, within a step {worst < 1.0}, rms under half a step {rms < 0.5}";
    }
    print(line);
}

fn main() : void ! audio.AudioError {
    check("vorbis_stereo")?;
    check("vorbis_lowq")?;
    check("vorbis_mono")?;
    check("vorbis_8k")?;
    check("vorbis_51")?;
    check("vorbis_ffmpeg")?;

    // a damaged page (its CRC fails) is dropped with the packets on it
    var b = fs.read("testdata/audio/vorbis_stereo.ogg").expect("read");
    let full = audio.decode(b)?;
    ref b.set(b.len() / 2, b[b.len() / 2] ^ 1);
    match audio.decode(b) {
        Ok(s) => print("damaged page: {s.frames() < full.frames()}"),
        Err(e) => print("damaged page: {e}"),
    }
    ref b.truncate(b.len() * 3 / 4);
    match audio.decode(b) {
        Ok(s) => print("truncated: {s.frames() < full.frames()}"),
        Err(e) => print("truncated: {e}"),
    }
    ref b.truncate(100);
    match audio.decode(b) {
        Ok(s) => print("headers only: {s.frames()} frames"),
        Err(e) => print("headers only: {e}"),
    }
}
