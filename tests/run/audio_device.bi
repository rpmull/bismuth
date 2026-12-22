// Opening the real output device. CI machines have no sound card, so
// either outcome passes: the device opens and plays a short silence, or
// open returns an error. Neither may crash, hang or print to stderr.

import std.audio;
import std.os;
import std.time;

fn main() {
    match audio.open() {
        Ok(dev) => {
            var List<f32> quiet = List<f32>();
            for i in 0..2400 { ref quiet.push(0.0); }
            let v = dev.play(audio.Sound.fromSamples(quiet, 1, 48000));
            time.sleep(100.ms);
            v.stop();
            let f = dev.format();
            let sane = f.rate > 0 && f.channels > 0 && dev.backend() != "";
            dev.close();
            print("default device: {sane ? "ok" : "odd format"}");
        },
        Err(e) => {
            let clean = match e {
                NoDevice(why) => why != "",
                Unsupported(why) => why != "",
                _ => false,
            };
            print("default device: {clean ? "ok" : "unexpected error"}");
        },
    }
    // a backend this OS lacks is refused before anything opens
    let other = os.OS == "macos" ? audio.BackendKind.Wasapi : audio.BackendKind.CoreAudio;
    match audio.open({ backend: other }) {
        Ok(dev) => print("another OS's backend opened"),
        Err(e) => print("another OS's backend: refused"),
    }
    let off = audio.open({ backend: audio.BackendKind.Offline, rate: 44100, channels: 1, sample: audio.SampleFormat.I16 }).expect("offline");
    print("offline: {off.backend()} {off.format().rate} Hz {off.format().channels} ch {off.format().sample}");
    off.close();
}
