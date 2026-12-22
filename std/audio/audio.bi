// audio: sound playback through the OS's own audio API, with a mixer on
// its own thread, and WAV, FLAC, MP3 and Ogg Vorbis decoders, whole (load)
// or a block at a time (openDecoder).
//
//     let dev = audio.open()?;                  // the default output device
//     defer dev.close();
//     let boom = audio.load("boom.wav")?;
//     let v = dev.play(boom, { volume: 0.8, pan: -0.3 });
//     let music = dev.playStream(audio.openDecoder("theme.ogg")?, { looping: true });
//     music.setPitch(1.1);
//
// The mixer runs at the device's rate (48 kHz unless the device insists
// on another) in 32-bit float, stereo, and converts each pass to the
// device's sample format and channel count. Voices resample from their
// sound's rate with a 32.32 fixed-point position, so pitch and loops are
// exact over hours of playback. A Device sits on a Backend: PulseAudio,
// then ALSA on Linux (audio_linux.bi), WASAPI on Windows
// (audio_windows.bi), CoreAudio on macOS (audio_darwin.bi), Web
// Audio in a browser (audio_web.bi), or the offline backend, which renders into memory on demand (Device.render),
// for tests and for writing files.
//
// The mixer's mutex is held while it mixes a pass, so calls on a Device,
// Voice or Stream wait at most that long; a stream's callback runs on the
// mixer thread with the mutex held and must not call into the device.

import std.io.fs;
import std.os;

enum AudioError {
    NoDevice(str why),       // no output device could be opened
    Unsupported(str why),    // a file format or feature this module lacks
    BadData(str why),        // a file that is damaged or not what it claims
    Io(str why),             // reading a file failed
    Failed(str why),         // the device failed after opening
}

// SampleFormat is how a device or a rendered buffer stores one sample:
// little-endian, interleaved by channel.
enum SampleFormat { F32, I16, I24, I32, U8 }

fn sampleBytes(SampleFormat s) : int {
    match s {
        F32 => 4,
        I16 => 2,
        I24 => 3,
        I32 => 4,
        U8 => 1,
    }
}

// Format is a device's stream format.
struct Format {
    int rate = 48000;
    int channels = 2;
    SampleFormat sample = SampleFormat.F32;
}

impl Format {
    // frameBytes is the size of one frame (a sample per channel).
    fn frameBytes(view self) : int { self.channels * sampleBytes(self.sample) }
}

enum BackendKind { Auto, Pulse, Alsa, Wasapi, CoreAudio, WebAudio, Offline }

struct Options {
    BackendKind backend = BackendKind.Auto;
    int rate = 48000;
    int channels = 2;
    SampleFormat sample = SampleFormat.F32;   // asked for; the device may pick another
    int periodFrames = 480;                   // frames mixed per pass (10 ms at 48 kHz)
    int bufferFrames = 1920;                  // the device's buffer: the output latency
    str name = "bismuth";                     // the stream's name in the system's mixer
    str device = "";                          // ALSA device name; empty is "default"
}

// Interp is how a voice reads between source samples when it resamples.
enum Interp { Linear, Cubic }

struct PlayOptions {
    f32 volume = 1.0;
    f32 pan = 0.0;           // -1 left .. 1 right
    f32 pitch = 1.0;         // playback speed: 2.0 is an octave up and twice as fast
    bool looping = false;
    Interp interp = Interp.Linear;
    bool paused = false;
}

// StreamFn fills a callback stream: append up to frames frames of
// interleaved samples to out, which arrives empty; return false once the
// stream has ended. It runs on the mixer thread.
type StreamFn = fn(ref List<f32>, int) : bool;

// ---------------------------------------------------------------- sounds

struct SoundData {
    List<f32> samples;   // interleaved
    int frames;
    int channels;        // 1 or 2
    int rate;
}

// Sound is decoded audio in memory, 32-bit float. Copies share the
// samples, so playing a Sound many times costs no copies.
struct Sound {
    priv Shared<SoundData> d;
}

impl Sound {
    // fromSamples makes a Sound of interleaved samples (1 or 2 channels;
    // more are folded to their first two).
    fn fromSamples(List<f32> samples, int channels, int rate) : Sound {
        assert(channels >= 1, "audio: a sound needs a channel");
        assert(rate > 0, "audio: a sound needs a sample rate");
        if channels > 2 { return Sound { d: new SoundData { samples: firstTwo(samples, channels), frames: samples.len() / channels, channels: 2, rate: rate } }; }
        let frames = samples.len() / channels;
        Sound { d: new SoundData { samples: samples, frames: frames, channels: channels, rate: rate } }
    }

    fn frames(view self) : int { self.d.frames }
    fn channels(view self) : int { self.d.channels }
    fn rate(view self) : int { self.d.rate }
    fn duration(view self) : Duration { Duration { nanos: self.d.frames * 1000000000 / self.d.rate } }
    // samples is the interleaved data.
    fn samples(view self) : Slice<f32> { self.d.samples.asSlice() }
}

fn firstTwo(view List<f32> s, int ch) : List<f32> {
    let frames = s.len() / ch;
    var out = List<f32>.withCapacity(frames * 2);
    for i in 0..frames {
        ref out.push(s[i * ch]);
        ref out.push(s[i * ch + 1]);
    }
    out
}

// decode reads a WAV, FLAC, MP3 or Ogg Vorbis file's bytes, by their
// signature.
fn decode(view List<u8> bytes) : Sound ! AudioError {
    if hasMagic(bytes, 0, "RIFF") || hasMagic(bytes, 0, "RIFX") { return decodeWav(bytes); }
    if hasMagic(bytes, 0, "OggS") { return decodeVorbis(bytes); }
    var d = decoder(bytes)?;
    ref d.readAll()
}

// load reads and decodes a sound file (see decode).
fn load(str path) : Sound ! AudioError {
    match fs.read(path) {
        Ok(b) => decode(b),
        Err(e) => AudioError.Io("{path}: {e}"),
    }
}

fn hasMagic(view List<u8> b, int at, str m) : bool {
    if b.len() < at + m.len() { return false; }
    for i in 0..m.len() {
        if b[at + i] != m.byteAt(i) { return false; }
    }
    true
}

// ---------------------------------------------------------------- backends

// Backend is a device's output, opened and driven from the mixer thread
// (or from Device.render for one that is not real-time). Extend it to send
// the mix somewhere new; the built-in ones are the per-OS backends and
// Offline.
struct Backend {
    // open starts the output. f holds the wanted format; set it to the
    // one the output really takes.
    virtual fn open(ref self, ref Format f, view Options o) : void ! AudioError;
    // wait blocks until the output takes more and returns how many frames
    // (at most max); 0 means "nothing yet, ask again".
    virtual fn wait(ref self, int max) : int ! AudioError;
    // lock returns where to write the next frames in the output's format.
    virtual fn lock(ref self, int frames) : *u8;
    // commit sends the frames written since lock.
    virtual fn commit(ref self, int frames) : void ! AudioError;
    virtual fn close(ref self) { }
    virtual fn name(view self) : str;
    // realtime backends get a mixer thread; the others are driven by
    // Device.render.
    virtual fn realtime(view self) : bool { true }
}

// Offline renders into memory: Device.render(frames) mixes that many
// frames and Device.output() takes the bytes.
struct Offline : Backend {
    List<u8> out;
    priv Format fmt;
    priv List<u8> scratch;

    fn open(ref self, ref Format f, view Options o) : void ! AudioError {
        if f.channels < 1 || f.rate < 1 { return AudioError.Unsupported("offline: {f.channels} channels at {f.rate} Hz"); }
        self.fmt = f;
    }

    fn wait(ref self, int max) : int ! AudioError { max }

    fn lock(ref self, int frames) : *u8 unsafe {
        let n = frames * self.fmt.frameBytes();
        while self.scratch.len() < n { ref self.scratch.push(0); }
        mem.cast<u8>(self.scratch.asSlice().data())
    }

    fn commit(ref self, int frames) : void ! AudioError unsafe {
        let n = frames * self.fmt.frameBytes();
        let p = mem.cast<u8>(self.scratch.asSlice().data());
        ref self.out.reserve(n);
        for i in 0..n { ref self.out.push(p[i]); }
    }

    fn name(view self) : str { "offline" }
    fn realtime(view self) : bool { false }
}

// ---------------------------------------------------------------- the device

// FBuf is a growable float buffer the mixer owns (stream queues and
// windows), with no bounds checks in the mixing loops.
struct FBuf {
    *f32 p;
    int len;
    int cap;

    fn clone(view self) : FBuf unsafe {
        var b = FBuf { p: mem.null<f32>(), len: 0, cap: 0 };
        fbufAppend(ref b, self.p, self.len);
        b
    }

    fn drop(ref self) unsafe {
        if !mem.isNull(mem.cast<u8>(self.p)) { mem.free(self.p); }
    }
}

fn fbufNew() : FBuf unsafe { FBuf { p: mem.null<f32>(), len: 0, cap: 0 } }

fn fbufReserve(ref FBuf b, int n) unsafe {
    if n <= b.cap { return; }
    var c = b.cap < 256 ? 256 : b.cap * 2;
    while c < n { c *= 2; }
    b.p = mem.cast<f32>(core.realloc(mem.cast<u8>(b.p), c * 4));
    b.cap = c;
}

fn fbufAppend(ref FBuf b, *f32 src, int n) unsafe {
    if n <= 0 { return; }
    fbufReserve(ref b, b.len + n);
    core.memcpy(mem.cast<u8>(mem.offset(b.p, b.len)), mem.cast<u8>(src), n * 4);
    b.len += n;
}

// fbufDropFront removes the first n floats.
fn fbufDropFront(ref FBuf b, int n) unsafe {
    if n <= 0 { return; }
    if n >= b.len {
        b.len = 0;
        return;
    }
    core.memmove(mem.cast<u8>(b.p), mem.cast<u8>(mem.offset(b.p, n)), (b.len - n) * 4);
    b.len -= n;
}

// Slot is a voice in the mixer's table. A Voice handle names it by index
// and generation, so a handle to a finished voice does nothing.
struct Slot {
    u32 gen;
    bool active;
    bool paused;
    bool stopping;      // fading out over the next pass, then freed
    bool fresh;         // nothing mixed yet: start at the target gains
    bool looping;
    bool stream;
    bool finished;      // a stream that will get no more data
    Interp interp;
    f32 volume;
    f32 pan;
    f32 pitch;
    f32 gl;             // the gains the last pass ended on
    f32 gr;
    int pos;            // source frame (in win for streams)
    int frac;           // and 32-bit fraction
    int channels;
    int rate;
    Sound? sound;
    FBuf win;           // stream: source frames ready to mix, from pos - 1 on
    FBuf queue;         // stream: pushed samples not yet in win
    int qhead;          // where the unread part of queue starts
    bool hasFeed;
    StreamFn feed;
    List<f32> fed;      // what feed or dec appends to
    Shared<Decoder>? dec;   // a decoder stream's source
    bool decLoop;       // and whether it starts over at its end
}

// Core is a device's heap state, shared by the Device, its Voices and
// Streams (counted in refs) and the mixer thread.
struct Core {
    int refs;
    Sync sync;
    Format fmt;
    Options opts;
    f32 master;
    List<Slot> slots;
    *f32 mix;           // the pass's stereo mix
    int mixCap;
    int period;
    int state;          // 0 opening, 1 running, 2 failed to open, 3 stopped
    int stop;
    str error;
    List<Shared<Backend>> tried;   // the backends to try, in order
    Shared<Backend>? be;
    Task<void>? task;
    bool closed;
    int rendered;
}

const ST_OPENING = 0;
const ST_RUNNING = 1;
const ST_FAILED = 2;
const ST_STOPPED = 3;

fn coreRef(*Core c) unsafe { core.atomicAdd(mem.addr(c[0].refs), 1); }

fn coreUnref(*Core c) unsafe {
    if core.atomicAdd(mem.addr(c[0].refs), -1) == 1 {
        shutdown(c);
        if !mem.isNull(mem.cast<u8>(c[0].mix)) { mem.free(c[0].mix); }
        core.syncFree(c[0].sync);
        mem.drop(c, 0);
        mem.free(c);
    }
}

fn noFeed() : StreamFn { (ref List<f32> out, int frames) => false }

fn coreNew(view Options o) : *Core unsafe {
    let c = mem.alloc<Core>(1);
    mem.write(c, 0, Core {
        refs: 1,
        sync: core.syncNew(),
        fmt: Format { rate: o.rate, channels: o.channels, sample: o.sample },
        opts: o,
        master: 1.0,
        slots: List<Slot>(),
        mix: mem.null<f32>(),
        mixCap: 0,
        period: o.periodFrames > 0 ? o.periodFrames : 480,
        state: ST_OPENING,
        stop: 0,
        error: "",
        tried: List<Shared<Backend>>(),
        be: null,
        task: null,
        closed: false,
        rendered: 0,
    });
    c
}

// Device is an open output and its mixer. It is a handle: copies name the
// same device. close() stops it; the memory goes with the last handle,
// Voices and Streams included.
struct Device {
    priv *Core c;

    fn clone(view self) : Device unsafe {
        coreRef(self.c);
        Device { c: self.c }
    }

    fn drop(ref self) unsafe { coreUnref(self.c); }
}

// open opens the default output device: o.backend, or on Auto the OS's
// first that works (PulseAudio then ALSA on Linux, WASAPI on Windows,
// CoreAudio on macOS, Web Audio in a browser).
// BISMUTH_AUDIO=pulse|alsa|wasapi|coreaudio|webaudio|offline overrides Auto.
fn open(view Options o = Options {}) : Device ! AudioError {
    var kind = o.backend;
    if kind == BackendKind.Auto {
        let env = os.env("BISMUTH_AUDIO") ?? "";
        if env == "pulse" { kind = BackendKind.Pulse; }
        if env == "alsa" { kind = BackendKind.Alsa; }
        if env == "wasapi" { kind = BackendKind.Wasapi; }
        if env == "coreaudio" { kind = BackendKind.CoreAudio; }
        if env == "webaudio" { kind = BackendKind.WebAudio; }
        if env == "offline" { kind = BackendKind.Offline; }
    }
    if kind == BackendKind.Offline { return openWith([offlineBackend()], o); }
    openWith(sysBackends(kind)?, o)
}

// offline opens a device on the Offline backend: nothing plays, and
// render(frames) mixes into memory in the given format.
fn offline(int rate = 48000, int channels = 2, SampleFormat sample = SampleFormat.F32) : Device {
    openWith([offlineBackend()], Options { backend: BackendKind.Offline, rate: rate, channels: channels, sample: sample })
        .expect("audio: the offline backend does not fail")
}

fn offlineBackend() : Shared<Backend> { new Offline { out: List<u8>(), fmt: Format {}, scratch: List<u8>() } }

// openWith opens a device on the first of backends that opens. A real-time
// backend gets a mixer thread; the others are driven by render.
fn openWith(List<Shared<Backend>> backends, view Options o = Options {}) : Device ! AudioError unsafe {
    if backends.len() == 0 { return AudioError.NoDevice("no audio backend to try"); }
    let c = coreNew(o);
    let dev = Device { c: c };
    c[0].tried = backends;
    if !backends[0].realtime() {
        var b = backends[0];
        var f = c[0].fmt;
        ref b.open(ref f, o)?;
        c[0].fmt = f;
        c[0].be = b;
        c[0].state = ST_RUNNING;
        return dev;
    }
    c[0].task = spawn deviceMain(c);
    core.syncLock(c[0].sync);
    while c[0].state == ST_OPENING { core.syncWait(c[0].sync); }
    let st = c[0].state;
    core.syncUnlock(c[0].sync);
    if st == ST_FAILED { return AudioError.NoDevice(c[0].error); }
    dev
}

// deviceMain is the mixer thread: it opens the first backend that will,
// then mixes a period whenever the device takes one, until close.
fn deviceMain(*Core c) unsafe {
    var why = "";
    var ok = false;
    for i in 0..c[0].tried.len() {
        var b = c[0].tried[i];
        var f = c[0].fmt;
        match ref b.open(ref f, c[0].opts) {
            Ok => {
                c[0].fmt = f;
                c[0].be = b;
                ok = true;
            },
            Err(e) => {
                ref b.close();
                why = why == "" ? errText(e) : "{why}; {errText(e)}";
            },
        }
        if ok { break; }
    }
    core.syncLock(c[0].sync);
    c[0].state = ok ? ST_RUNNING : ST_FAILED;
    c[0].error = why;
    core.syncNotify(c[0].sync);
    core.syncUnlock(c[0].sync);
    if !ok { return; }
    let bo = c[0].be;
    if bo == null { return; }
    var b = bo;
    while core.atomicLoad(mem.addr(c[0].stop)) == 0 {
        match pass(c, ref b, c[0].period) {
            Ok(n) => {},
            Err(e) => {
                core.syncLock(c[0].sync);
                c[0].error = errText(e);
                core.syncUnlock(c[0].sync);
                break;
            },
        }
    }
    ref b.close();
}

// pass mixes up to max frames into the backend; returns how many.
fn pass(*Core c, ref Shared<Backend> b, int max) : int ! AudioError unsafe {
    let n = ref b.wait(max)?;
    if n <= 0 { return 0; }
    let n2 = n > max ? max : n;
    let dst = ref b.lock(n2);
    if mem.isNull(dst) { return 0; }
    core.syncLock(c[0].sync);
    mixInto(c, dst, n2);
    c[0].rendered += n2;
    core.syncUnlock(c[0].sync);
    ref b.commit(n2)?;
    n2
}

fn errText(AudioError e) : str {
    match e {
        NoDevice(w) => w,
        Unsupported(w) => w,
        BadData(w) => w,
        Io(w) => w,
        Failed(w) => w,
    }
}

// shutdown stops the mixer thread and closes the backend, once.
fn shutdown(*Core c) unsafe {
    if c[0].closed { return; }
    c[0].closed = true;
    core.atomicStore(mem.addr(c[0].stop), 1);
    if c[0].task != null {
        c[0].task = null;    // joins the thread, which closes its backend
    } else {
        let bo = c[0].be;
        if bo != null {
            var b = bo;
            ref b.close();
        }
    }
    core.syncLock(c[0].sync);
    c[0].state = ST_STOPPED;
    for i in 0..c[0].slots.len() { freeSlot(c[0].slots.slot(i)); }
    c[0].be = null;
    ref c[0].tried.clear();
    core.syncUnlock(c[0].sync);
}

impl Device {
    // play starts a voice playing s.
    fn play(view self, view Sound s, PlayOptions o = PlayOptions {}) : Voice unsafe {
        let c = self.c;
        core.syncLock(c[0].sync);
        let i = takeSlot(c);
        let v = c[0].slots.slot(i);
        setup(v, o, s.channels(), s.rate());
        v[0].sound = s;
        let id = slotId(v, i);
        core.syncUnlock(c[0].sync);
        coreRef(c);
        Voice { c: c, id: id }
    }

    // queue starts a stream that plays what Stream.push gives it, at its
    // own rate and channel count (1 or 2). It plays silence while empty.
    fn queue(view self, int channels, int rate, PlayOptions o = PlayOptions {}) : Stream unsafe {
        Stream { v: self.startStream(channels, rate, o, false, noFeed()) }
    }

    // stream starts a stream that the mixer thread fills by calling feed.
    fn stream(view self, int channels, int rate, StreamFn feed, PlayOptions o = PlayOptions {}) : Stream unsafe {
        Stream { v: self.startStream(channels, rate, o, true, feed) }
    }

    priv fn startStream(view self, int channels, int rate, PlayOptions o, bool hasFeed, StreamFn feed) : Voice unsafe {
        assert(channels == 1 || channels == 2, "audio: a stream has 1 or 2 channels");
        assert(rate > 0, "audio: a stream needs a sample rate");
        let c = self.c;
        core.syncLock(c[0].sync);
        let i = takeSlot(c);
        let v = c[0].slots.slot(i);
        setup(v, o, channels, rate);
        v[0].stream = true;
        v[0].looping = false;
        v[0].hasFeed = hasFeed;
        v[0].feed = feed;
        // one silent frame before the first: interpolation looks back one
        var [2]f32 zero;
        zero[0] = 0.0;
        zero[1] = 0.0;
        fbufAppend(ref v[0].win, mem.cast<f32>(mem.addr(zero)), channels);
        v[0].pos = 1;
        let id = slotId(v, i);
        core.syncUnlock(c[0].sync);
        coreRef(c);
        Voice { c: c, id: id }
    }

    // playStream starts a stream that the mixer thread fills from d, a
    // block at a time, so a long file is never decoded whole. looping
    // rewinds d at its end; a decoder error ends the stream. The stream
    // owns d from here on: read it no more.
    fn playStream(view self, Shared<Decoder> d, PlayOptions o = PlayOptions {}) : Stream unsafe {
        let ch = d.channels();
        var plain = o;
        plain.looping = false;
        let v = self.startStream(ch, d.rate(), plain, false, noFeed());
        core.syncLock(self.c[0].sync);
        let sl = slotFor(self.c, v.id);
        if !mem.isNull(mem.cast<u8>(sl)) {
            sl[0].dec = d;
            sl[0].decLoop = o.looping;
        }
        core.syncUnlock(self.c[0].sync);
        Stream { v: v }
    }

    // setVolume sets the master volume.
    fn setVolume(view self, f32 v) unsafe {
        core.syncLock(self.c[0].sync);
        self.c[0].master = v;
        core.syncUnlock(self.c[0].sync);
    }

    // stopAll stops every voice and stream.
    fn stopAll(view self) unsafe {
        let c = self.c;
        core.syncLock(c[0].sync);
        for i in 0..c[0].slots.len() {
            let v = c[0].slots.slot(i);
            if v[0].active { v[0].stopping = true; }
        }
        core.syncUnlock(c[0].sync);
    }

    // playing counts the voices and streams that are still playing.
    fn playing(view self) : int unsafe {
        let c = self.c;
        core.syncLock(c[0].sync);
        var n = 0;
        for i in 0..c[0].slots.len() {
            if c[0].slots.slot(i)[0].active { n += 1; }
        }
        core.syncUnlock(c[0].sync);
        n
    }

    // format is the format the device runs in.
    fn format(view self) : Format unsafe { self.c[0].fmt }

    // backend names the backend in use ("pulse", "alsa", "wasapi", "offline").
    fn backend(view self) : str unsafe {
        let bo = self.c[0].be;
        bo == null ? "" : bo.name()
    }

    // frames counts the frames mixed so far.
    fn frames(view self) : int unsafe {
        core.syncLock(self.c[0].sync);
        let n = self.c[0].rendered;
        core.syncUnlock(self.c[0].sync);
        n
    }

    // error is why the mixer thread stopped early, or "".
    fn error(view self) : str unsafe {
        core.syncLock(self.c[0].sync);
        let e = self.c[0].error;
        core.syncUnlock(self.c[0].sync);
        e
    }

    // render mixes frames frames into a backend that is not real-time
    // (Offline), in passes of at most periodFrames.
    fn render(view self, int frames) : void ! AudioError unsafe {
        let c = self.c;
        let bo = c[0].be;
        if bo == null || c[0].closed { return AudioError.Failed("the device is closed"); }
        var b = bo;
        if b.realtime() { return AudioError.Unsupported("render drives offline backends; this one has its own thread"); }
        var left = frames;
        while left > 0 {
            let n = pass(c, ref b, left < c[0].period ? left : c[0].period)?;
            if n <= 0 { break; }
            left -= n;
        }
    }

    // output takes the bytes an Offline device has rendered so far.
    fn output(view self) : List<u8> unsafe {
        let bo = self.c[0].be;
        if bo == null { return List<u8>(); }
        let off = bo as Offline;
        if off == null { return List<u8>(); }
        var o = off;
        core.syncLock(self.c[0].sync);
        let out = o.out;
        ref o.out.clear();
        core.syncUnlock(self.c[0].sync);
        out
    }

    // close stops the mixer and the output. Voices and Streams of a closed
    // device do nothing.
    fn close(view self) unsafe { shutdown(self.c); }
}

fn takeSlot(*Core c) : int unsafe {
    for i in 0..c[0].slots.len() {
        if !c[0].slots.slot(i)[0].active { return i; }
    }
    ref c[0].slots.push(Slot {
        gen: 0, active: false, paused: false, stopping: false, fresh: true, looping: false,
        stream: false, finished: false, interp: Interp.Linear, volume: 1.0, pan: 0.0, pitch: 1.0,
        gl: 0.0, gr: 0.0, pos: 0, frac: 0, channels: 1, rate: 48000, sound: null,
        win: fbufNew(), queue: fbufNew(), qhead: 0, hasFeed: false, feed: noFeed(), fed: List<f32>(),
        dec: null, decLoop: false,
    });
    c[0].slots.len() - 1
}

fn setup(*Slot v, view PlayOptions o, int channels, int rate) unsafe {
    v[0].active = true;
    v[0].paused = o.paused;
    v[0].stopping = false;
    v[0].fresh = true;
    v[0].looping = o.looping;
    v[0].stream = false;
    v[0].finished = false;
    v[0].interp = o.interp;
    v[0].volume = o.volume;
    v[0].pan = o.pan;
    v[0].pitch = o.pitch;
    v[0].pos = 0;
    v[0].frac = 0;
    v[0].channels = channels;
    v[0].rate = rate;
    v[0].win.len = 0;
    v[0].queue.len = 0;
    v[0].qhead = 0;
    v[0].hasFeed = false;
    v[0].dec = null;
    v[0].decLoop = false;
}

fn freeSlot(*Slot v) unsafe {
    if !v[0].active { return; }
    v[0].active = false;
    v[0].gen = v[0].gen + 1;
    v[0].sound = null;
    v[0].feed = noFeed();
    v[0].dec = null;
    v[0].win.len = 0;
    v[0].queue.len = 0;
    v[0].qhead = 0;
}

fn slotId(*Slot v, int i) : int unsafe { i | (int(v[0].gen) << 32) }

// slotFor finds a handle's slot, or null once the voice has finished.
fn slotFor(*Core c, int id) : *Slot unsafe {
    let i = id & 4294967295;
    if c[0].closed || i >= c[0].slots.len() { return mem.null<Slot>(); }
    let v = c[0].slots.slot(i);
    if !v[0].active || int(v[0].gen) != (id >> 32) { return mem.null<Slot>(); }
    v
}

// ---------------------------------------------------------------- voices

// Voice is a playing sound (or the voice of a Stream). It is a handle: a
// voice that has finished, been stopped or whose device was closed
// ignores every call.
struct Voice {
    priv *Core c;
    priv int id;

    fn clone(view self) : Voice unsafe {
        coreRef(self.c);
        Voice { c: self.c, id: self.id }
    }

    fn drop(ref self) unsafe { coreUnref(self.c); }
}

impl Voice {
    priv fn edit(view self, fn(*Slot) f) unsafe {
        core.syncLock(self.c[0].sync);
        let v = slotFor(self.c, self.id);
        if !mem.isNull(mem.cast<u8>(v)) { f(v); }
        core.syncUnlock(self.c[0].sync);
    }

    // stop fades the voice out over the next pass and frees it.
    fn stop(view self) unsafe { self.edit(v => { v[0].stopping = true; }); }
    fn pause(view self) unsafe { self.edit(v => { v[0].paused = true; }); }
    fn resume(view self) unsafe { self.edit(v => { v[0].paused = false; }); }
    fn setVolume(view self, f32 x) unsafe { self.edit(v => { v[0].volume = x; }); }
    fn setPan(view self, f32 x) unsafe { self.edit(v => { v[0].pan = x; }); }
    fn setPitch(view self, f32 x) unsafe { self.edit(v => { v[0].pitch = x; }); }
    // setLoop sets whether a sound, or a decoder's stream, starts over at
    // its end.
    fn setLoop(view self, bool on) unsafe {
        self.edit(v => {
            if !v[0].stream { v[0].looping = on; } else { v[0].decLoop = on; }
        });
    }

    // isPlaying reports whether the voice is still in the mixer (paused
    // counts as playing).
    fn isPlaying(view self) : bool unsafe {
        var on = false;
        self.edit(v => { on = !v[0].stopping; });
        on
    }

    // position is the source frame the voice has reached (for a sound),
    // or -1 once it has finished.
    fn position(view self) : int unsafe {
        var p = -1;
        self.edit(v => { p = v[0].stream ? 0 : v[0].pos; });
        p
    }

    // seek moves a sound's voice to source frame frame.
    fn seek(view self, int frame) unsafe {
        self.edit(v => {
            if !v[0].stream {
                v[0].pos = frame < 0 ? 0 : frame;
                v[0].frac = 0;
            }
        });
    }
}

// Stream is a voice fed from code: by push (Device.queue) or by a
// callback (Device.stream). It has every Voice method through voice().
struct Stream {
    priv Voice v;
}

impl Stream {
    fn voice(view self) : Voice { self.v }

    // push queues interleaved samples (at the stream's rate and channels).
    fn push(view self, view Slice<f32> samples) unsafe {
        let n = samples.len();
        let p = samples.data();
        self.v.edit(s => {
            if !s[0].finished { fbufAppend(ref s[0].queue, p, n); }
        });
    }

    // queued counts the frames pushed and not yet mixed.
    fn queued(view self) : int unsafe {
        var n = 0;
        self.v.edit(s => { n = (s[0].queue.len - s[0].qhead) / s[0].channels + (s[0].win.len / s[0].channels - s[0].pos); });
        n < 0 ? 0 : n
    }

    // finish ends the stream once what is queued has played.
    fn finish(view self) unsafe { self.v.edit(s => { s[0].finished = true; }); }

    fn stop(view self) { self.v.stop(); }
    fn pause(view self) { self.v.pause(); }
    fn resume(view self) { self.v.resume(); }
    fn setVolume(view self, f32 x) { self.v.setVolume(x); }
    fn setPan(view self, f32 x) { self.v.setPan(x); }
    fn setPitch(view self, f32 x) { self.v.setPitch(x); }
    fn isPlaying(view self) : bool { self.v.isPlaying() }
}
