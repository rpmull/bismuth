# Audio

`std.audio` plays sounds and streams through each OS's own audio API and
mixes them on a thread of its own. Like `std.window`, it loads what it
needs from the system at run time and adds no dependencies: no SDL, no
OpenAL.

| OS | Backend |
|---|---|
| Linux | PulseAudio (`libpulse-simple.so.0`; PipeWire's pulse server too), else ALSA (`libasound.so.2`) |
| Windows | WASAPI, shared mode, event-driven, through COM vtable calls |
| macOS | CoreAudio (an AudioQueue from `AudioToolbox.framework`) |
| Web | Web Audio; silent until the page is clicked, touched or typed in |
| everywhere | `Offline`: renders into memory, for tests and for writing files |

## Playing sounds

```bismuth
import std.audio;

let dev = audio.open()?;                     // the default output device
defer dev.close();
let jump = audio.load("jump.wav")?;          // decoded once, shared by every voice
dev.play(jump);                              // fire and forget
let engine = dev.play(audio.load("engine.wav")?, { looping: true, volume: 0.4 });
// each frame:
engine.setPitch(0.8 + speed / maxSpeed);     // pitch follows the car's speed
engine.setPan(screenX / width * 2.0 - 1.0);  // -1 left .. 1 right
```

`play` returns a `Voice`: `stop` (a short fade, no click), `pause`,
`resume`, `setVolume`, `setPan`, `setPitch`, `setLoop`, `seek`,
`position` and `isPlaying`. A voice is a handle; once its sound ends or it
is stopped, its methods do nothing, so keeping an old one around is safe.
`Sound`s are shared, not copied, so playing one a hundred times costs a
hundred small voices.

`audio.load` and `audio.decode` read WAV files (PCM at 8, 16, 24 and 32
bits and 32- or 64-bit float), FLAC files (every bit depth from 4 to 32,
decoded bit for bit) and MP3 files (MPEG-1, 2 and 2.5 Layer III, gapless
when LAME's tag gives the encoder delay) and Ogg Vorbis files (within
rounding of libvorbis). `Sound.fromSamples(samples, channels, rate)`
makes a sound from floats you compute.

## The mixer

The mixer runs at 48 kHz (or the device's rate) in 32-bit float and
converts each 10 ms pass to what the device takes: float, 16-, 24- or
32-bit integers, or 8-bit, in any channel count. Voices resample from
their sound's own rate with a 32.32 fixed-point position, so a looped
sound neither drifts nor clicks at the seam, with linear interpolation or,
with `interp: audio.Interp.Cubic`, a Catmull-Rom spline that keeps more of
the highs when a sound is pitched down. Changes of volume and pan ramp
over one pass. The mix is clipped, not wrapped, when voices add past full
scale; keep the master volume (`dev.setVolume`) below 1 when many voices
play at once.

## Streams

A `Stream` is a voice fed from code. `dev.queue(channels, rate)` plays
what you `push` (music decoded in chunks, voice chat, a synthesizer on the
main thread); `dev.stream(channels, rate, feed)` asks a callback, on the
mixer thread, for the next frames. Both are resampled like sounds.

Music should not be decoded whole: a three-minute track is 60 MB of
floats. `audio.openDecoder(path)` keeps the compressed file and decodes it
a block at a time, and `dev.playStream(decoder, { looping: true })` plays
it, the mixer thread pulling a few milliseconds' worth per pass and
rewinding at the end when it loops. A `Decoder` can also be read by hand
(`ref d.read(ref buf, frames)?`, `ref d.rewind()?`) to feed a `queue`.

```bismuth
let music = dev.playStream(audio.openDecoder("theme.ogg")?, { looping: true, volume: 0.6 });
```

```bismuth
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
```

```
after 50 ms: 2 streams, 2400 frames queued
after 150 ms: 0 streams, beep playing: false
28800 bytes, loudest sample 15920
```

The callback runs on the mixer thread with the mixer's lock held: keep it
short, don't allocate in it if you can help it, and don't call the device
from it.

## Testing without a sound card

`audio.offline(rate, channels, sample)` opens a device whose backend
renders into memory: `render(frames)` mixes, `output()` takes the bytes.
The mixing path uses no libm, so the same program renders the same bytes
on Linux and Windows, and tests can check a mix by its hash. The program
above is one; the standard library's own tests do the same for every
sample format. On a machine with no device, `audio.open()` returns
`AudioError.NoDevice` with what each backend said, and nothing is printed
to stderr.

## Backends

A device sits on a `Backend`: a struct with virtual `open`, `wait`,
`lock`, `commit`, `close`, `name` and `realtime` methods. The per-OS ones
and `Offline` are built in; to send the mix somewhere else (a file, a
network stream, an engine's own audio thread), extend `Backend` and open
it with `audio.openWith([new MyBackend { ... }])`. A backend whose
`realtime()` is true gets the mixer thread, which calls `wait` (block until
the output takes more), `lock`, then `commit` once the frames are written;
one that returns false is driven by `render`.

The Windows backend calls COM objects through their vtables with
`std.interop.com` (`com.method<T>(obj, slot)`, `com.release`,
`com.create`), which other Windows modules can use too. It does all its
COM work on the mixer thread, which joins the multithreaded apartment, so
the program's own threads may be in any apartment.

`BISMUTH_AUDIO=pulse`, `alsa`, `wasapi`, `coreaudio`, `webaudio` or `offline` picks a backend
instead of the automatic choice, and `BISMUTH_ALSA_DEVICE` names an ALSA
device other than `default`.

## Not yet

- Seeking a `Decoder` to a time (it rewinds to the start only).
- Opus.
- Device selection and hotplug, capture (microphones), effects (reverb,
  filters) and 3D positioning.
