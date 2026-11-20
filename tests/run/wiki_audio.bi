// The complete program of wiki/Audio.md: keep the two in step, so the
// page's code is known to run as printed.

import std.audio;

// Beep is a square wave that a stream's callback reads from.
struct Beep {
    int period;       // samples per cycle
    int left;         // samples still to make
    int phase = 0;
}

fn main() {
    // the offline backend: nothing plays, render() mixes into memory
    let dev = audio.offline(48000, 2, audio.SampleFormat.I16);
    defer dev.close();

    var beep = Beep { period: 40, left: 2400 };       // 600 Hz for 100 ms at 24 kHz
    let s = dev.stream(1, 24000, (ref List<f32> out, int frames) => {
        var n = 0;
        while n < frames && beep.left > 0 {
            ref out.push(beep.phase < beep.period / 2 ? 0.25 : -0.25);
            beep.phase = (beep.phase + 1) % beep.period;
            beep.left -= 1;
            n += 1;
        }
        beep.left > 0                                  // false: the stream has ended
    }, { pan: -0.5 });

    // a queue stream: samples pushed from the main thread
    let q = dev.queue(1, 48000, { pan: 0.5 });
    var List<f32> ramp = List<f32>();
    for i in 0..4800 { ref ramp.push(f32(i % 480) / 480.0 - 0.5); }
    q.push(ramp.asSlice());
    q.finish();

    dev.render(2400).expect("render");
    print("after 50 ms: {dev.playing()} streams, {q.queued()} frames queued");
    dev.render(4800).expect("render");
    print("after 150 ms: {dev.playing()} streams, beep playing: {s.isPlaying()}");

    let out = dev.output();
    var loudest = 0;
    for i in 0..out.len() / 2 {
        let v = int(i16.wrap(int(out[2 * i]) | (int(out[2 * i + 1]) << 8)));
        loudest = loudest.max(v.abs());
    }
    print("{out.len()} bytes, loudest sample {loudest}");
}
