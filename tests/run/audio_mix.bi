// std.audio's mixer on the offline backend: every output format, pan,
// volume, pitch with both interpolations, loops, pausing, seeking,
// stopping, and queue and callback streams. The mixed bytes are checked
// by FNV-1a hash; they must be the same on every OS and at every
// optimization level, so the test sounds are made without libm.

import std.audio;

fn fnv(view List<u8> b) : u32 {
    var u32 h = 2166136261;
    for x in b { h = (h ^ u32(x)) * 16777619; }
    h
}

// osc is a sine by rotation (no sin call): s[n+1] = k*s[n] - s[n-1].
fn osc(int frames, f32 k, f32 amp) : List<f32> {
    var out = List<f32>.withCapacity(frames);
    var a = 0.0f32;
    var b = amp * 0.1;
    for i in 0..frames {
        ref out.push(a);
        let c = k * a - b;
        b = a;
        a = c;
    }
    out
}

fn saw(int frames, int period) : List<f32> {
    var out = List<f32>.withCapacity(frames * 2);
    for i in 0..frames {
        let x = f32(i % period) / f32(period) * 2.0 - 1.0;
        ref out.push(x * 0.5);
        ref out.push(-x * 0.25);
    }
    out
}

fn i16At(view List<u8> b, int i) : int { int(i16.wrap(int(b[2 * i]) | (int(b[2 * i + 1]) << 8))) }

fn scene(audio.Device dev, audio.Sound tone, audio.Sound stereo) {
    let a = dev.play(tone, { volume: 0.7, pan: -0.5 });
    let b = dev.play(stereo, { pitch: 1.5, looping: true, pan: 0.3 });
    let c = dev.play(tone, { pitch: 0.75, interp: audio.Interp.Cubic, volume: 0.4, pan: 0.9 });
    dev.render(700).expect("render");
    b.setVolume(0.5);
    a.setPan(0.5);
    dev.render(1300).expect("render");
    c.stop();
    dev.render(500).expect("render");
}

fn main() {
    let tone = audio.Sound.fromSamples(osc(1500, 1.99, 0.8), 1, 44100);
    let stereo = audio.Sound.fromSamples(saw(300, 37), 2, 22050);
    print("tone: {tone.frames()} frames, {tone.channels()} channel at {tone.rate()} Hz, {tone.duration().nanos / 1000} us");
    print("stereo: {stereo.frames()} frames, {stereo.channels()} channels at {stereo.rate()} Hz");

    // one scene in every format and channel count
    for ch in [1, 2, 4] {
        for s in [audio.SampleFormat.F32, audio.SampleFormat.I16, audio.SampleFormat.I24, audio.SampleFormat.I32, audio.SampleFormat.U8] {
            let dev = audio.offline(48000, ch, s);
            scene(dev, tone, stereo);
            let out = dev.output();
            print("{ch}ch {s}: {out.len()} bytes, fnv {fnv(out):hex}, {dev.frames()} frames, {dev.playing()} playing");
            dev.close();
        }
    }

    // exact samples: a constant mono sound, centred, at -3 dB per side
    var List<f32> half = List<f32>();
    for i in 0..64 { ref half.push(0.5); }
    let dc = audio.Sound.fromSamples(half, 1, 48000);
    let dev = audio.offline(48000, 2, audio.SampleFormat.I16);
    let v = dev.play(dc);
    dev.render(4).expect("render");
    var out = dev.output();
    print("centre: {i16At(out, 0)} {i16At(out, 1)}");
    v.setPan(-1.0);
    dev.render(4).expect("render");
    out = dev.output();
    // the pan ramps across the pass, then holds
    print("pan ramp: {i16At(out, 0)} {i16At(out, 1)} .. {i16At(out, 6)} {i16At(out, 7)}");
    dev.setVolume(0.5);
    dev.render(2).expect("render");
    out = dev.output();
    print("master 0.5: {i16At(out, 0)} {i16At(out, 1)}");
    dev.setVolume(1.0);
    v.pause();
    dev.render(2).expect("render");
    out = dev.output();
    print("paused: {i16At(out, 0)} {i16At(out, 2)}, position {v.position()}, playing {v.isPlaying()}");
    v.resume();
    v.seek(60);
    dev.render(8).expect("render");
    out = dev.output();
    print("seek to 60: {i16At(out, 4)} {i16At(out, 6)} {i16At(out, 8)} {i16At(out, 10)}, playing {v.isPlaying()}, position {v.position()}");
    v.stop();
    v.setVolume(2.0);     // finished: ignored
    print("after the end: playing {dev.playing()}");

    // clipping: four loud voices saturate instead of wrapping
    var List<f32> loud = List<f32>();
    for i in 0..16 { ref loud.push(i % 2 == 0 ? 0.9 : -0.9); }
    let l = audio.Sound.fromSamples(loud, 1, 48000);
    for i in 0..4 { dev.play(l, { pan: 0.0 }); }
    dev.render(4).expect("render");
    out = dev.output();
    print("clipped: {i16At(out, 0)} {i16At(out, 2)} {i16At(out, 4)}");
    dev.stopAll();
    dev.render(4).expect("render");
    print("stopAll: playing {dev.playing()}");

    // a queue stream at another rate, fed in pieces, then finished
    let q = dev.queue(2, 32000, { interp: audio.Interp.Cubic });
    let sawData = saw(400, 50);
    q.push(sawData.asSlice().sub(0, 600));     // 300 frames
    dev.render(300).expect("render");
    print("queue: {q.queued()} frames left, playing {q.isPlaying()}");
    dev.render(300).expect("render");
    print("underrun: {q.queued()} frames left, playing {q.isPlaying()}");
    q.push(sawData.asSlice().sub(600, 800));
    q.finish();
    dev.render(600).expect("render");
    print("finished: {q.queued()} frames left, playing {q.isPlaying()}");
    out = dev.output();
    print("queue output: {out.len()} bytes, fnv {fnv(out):hex}");

    // a callback stream that ends after 1000 frames
    var made = 0;
    let s = dev.stream(1, 24000, (ref List<f32> buf, int frames) => {
        var n = 0;
        while n < frames && made < 1000 {
            ref buf.push(f32(made % 40) / 40.0 - 0.5);
            made += 1;
            n += 1;
        }
        made < 1000
    }, { volume: 0.8 });
    dev.render(1500).expect("render");
    print("stream: made {made}, playing {s.isPlaying()}");
    dev.render(1000).expect("render");
    print("stream: playing {s.isPlaying()}, voices {dev.playing()}");
    out = dev.output();
    print("stream output: {out.len()} bytes, fnv {fnv(out):hex}");
    dev.close();

    // a closed device: render fails, handles do nothing
    print("render after close: {dev.render(10).isErr()}, backend {dev.backend()}");
    v.stop();
}
