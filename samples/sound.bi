// std.audio: a short tune mixed offline. A tone is made in code, then
// played as voices at different pitches, pans and volumes; the offline
// backend renders the mix into memory instead of a sound card, so the
// program prints the same on every machine. audio.open() would play it.

import std.audio;

// tone is a plucked note: a sine by rotation, fading out.
fn tone(int frames, int rate) : audio.Sound {
    var List<f32> s = List<f32>.withCapacity(frames);
    let k = 1.995f32;          // 2 cos(w): about 440 Hz at 48 kHz
    var a = 0.0f32;
    var b = -0.05f32;
    for i in 0..frames {
        let fade = 1.0 - f32(i) / f32(frames);
        ref s.push(a * fade);
        let c = k * a - b;
        b = a;
        a = c;
    }
    audio.Sound.fromSamples(s, 1, rate)
}

fn main() {
    let dev = audio.offline(48000, 2, audio.SampleFormat.I16);
    defer dev.close();
    let note = tone(9600, 48000);
    print("note: {note.frames()} frames, {note.duration().nanos / 1000000} ms");

    // a major arpeggio: pitch 1.0, 1.25, 1.5, then the octave
    let List<f32> steps = [1.0, 1.25, 1.5, 2.0];
    var peakL = 0;
    var peakR = 0;
    var bytes = 0;
    for i in 0..steps.len() {
        let pan = f32(i) / 1.5 - 1.0;          // left to right
        dev.play(note, { pitch: steps[i], pan: pan, volume: 0.6 });
        dev.render(4800).expect("render");    // 100 ms per note
        let out = dev.output();
        bytes += out.len();
        for j in 0..out.len() / 4 {
            let l = int(i16.wrap(int(out[4 * j]) | (int(out[4 * j + 1]) << 8)));
            let r = int(i16.wrap(int(out[4 * j + 2]) | (int(out[4 * j + 3]) << 8)));
            peakL = peakL.max(l.abs());
            peakR = peakR.max(r.abs());
        }
        print("note {i + 1}: pitch {steps[i]:.2}, pan {pan:.2}, {dev.playing()} voices sounding");
    }
    dev.render(9600).expect("render");
    bytes += dev.output().len();
    print("rendered {bytes} bytes; peak left {peakL}, right {peakR}; {dev.playing()} voices left");
}
