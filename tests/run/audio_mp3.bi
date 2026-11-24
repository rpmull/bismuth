// std.audio's MP3 decoder on files made by LAME (testdata/audio, made by
// make.sh): MPEG-1 joint stereo with short blocks and an ID3v2 tag, MPEG-2
// VBR, MPEG-2.5, 320 kbps with CRCs, dual channel with no LAME tag, and a
// free-format stream; and Layer II refused. Each is compared with ffmpeg's decode of the same
// file (ref/, 16-bit FLAC): every sample within one 16-bit step, and the
// RMS error under half of one, after the LAME tag's encoder delay and
// padding are cut. Each also decodes through a Decoder in uneven pieces,
// and again after a rewind, to the same samples.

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
    let path = "testdata/audio/{name}.mp3";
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
        line = "{line}, ffmpeg's {r.frames()} frames, within a step {worst < 1.0}, rms under half a step {rms < 0.5}";
    }
    print(line);
}

fn main() : void ! audio.AudioError {
    check("mp3_joint")?;
    check("mp3_mpeg2_vbr")?;
    check("mp3_mpeg25")?;
    check("mp3_320_crc")?;
    check("mp3_dual_notag")?;
    check("mp3_free")?;

    // damaged and cut short: the frames that are whole play
    var b = fs.read("testdata/audio/mp3_joint.mp3").expect("read");
    let full = audio.decode(b)?;
    for i in 0..200 { ref b.set(b.len() / 2 + i, u8(i)); }
    match audio.decode(b) {
        Ok(s) => print("scribbled: {s.frames()} frames, {full.frames()} whole"),
        Err(e) => print("scribbled: {e}"),
    }
    ref b.truncate(b.len() * 2 / 3);
    match audio.decode(b) {
        Ok(s) => print("truncated: {s.frames() < full.frames()}"),
        Err(e) => print("truncated: {e}"),
    }
    // Layer II is refused
    match audio.load("testdata/audio/layer2.mp2") {
        Ok(s) => print("layer II: {s.frames()} frames"),
        Err(e) => print("layer II: {e}"),
    }
    let List<u8> junk = [255, 251, 144, 196, 1, 2, 3, 4, 5, 6, 7, 8];
    match audio.decode(junk) {
        Ok(s) => print("one header: {s.frames()} frames"),
        Err(e) => print("one header: {e}"),
    }
}
