// audio on the web (--target web): Web Audio, through the runtime (bic's
// runtime.js). Each period is a buffer that starts where the one before it
// ends, on the AudioContext's own clock, so nothing has to run on the audio
// thread and the page needs no headers. A context starts suspended until
// the page is clicked, touched or typed in (the browser's rule): its clock
// stands still, so the mixer waits, and playing goes on from there.

extern c fn __bi_audio_open(i32 rate, i32 channels) : i32;
extern c fn __bi_audio_waiting() : i32;
extern c fn __bi_audio_write(*u8 samples, i32 frames);
extern c fn __bi_audio_close();

fn sysBackends(BackendKind k) : List<Shared<Backend>> ! AudioError {
    match k {
        WebAudio => [webNew()],
        Auto => [webNew()],
        _ => AudioError.Unsupported("this backend is not available on the web"),
    }
}

struct Web : Backend {
    bool there = false;
    int most = 0;      // frames kept waiting
    int frameBytes = 0;
    List<u8> buf;

    fn open(ref self, ref Format f, view Options o) : void ! AudioError {
        if f.channels < 1 || f.channels > 32 || f.rate < 3000 || f.rate > 384000 {
            return AudioError.Unsupported("Web Audio: {f.channels} channels at {f.rate} Hz");
        }
        if __bi_audio_open(i32(f.rate), i32(f.channels)) == 0 {
            return AudioError.NoDevice("no Web Audio: std.audio needs a browser (this runs under node), or a second device was opened");
        }
        self.there = true;
        f.sample = SampleFormat.F32;
        self.frameBytes = f.frameBytes();
        self.most = max(o.bufferFrames, 1);
    }

    // (the page has one thread, so this lets it run, unlike the others)
    fn wait(ref self, int max) : int ! AudioError {
        let room = self.most - int(__bi_audio_waiting());
        if room < min(max, self.most) {
            sleep(4.ms);
            return 0;
        }
        let int n = min(max, room);
        n
    }

    fn lock(ref self, int frames) : *u8 unsafe {
        while self.buf.len() < frames * self.frameBytes { ref self.buf.push(0); }
        mem.cast<u8>(self.buf.asSlice().data())
    }

    fn commit(ref self, int frames) : void ! AudioError unsafe {
        __bi_audio_write(mem.cast<u8>(self.buf.asSlice().data()), i32(frames));
    }

    fn close(ref self) {
        if self.there { __bi_audio_close(); }
        self.there = false;
    }

    fn name(view self) : str { "webaudio" }
}

fn webNew() : Shared<Backend> { new Web { buf: List<u8>() } }
