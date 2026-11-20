// audio on Linux: PulseAudio's simple API (libpulse-simple.so.0, which
// PipeWire's pulse server also speaks), else ALSA (libasound.so.2). Both
// are loaded at run time, so a program that imports audio starts on any
// machine and gets NoDevice where there is no sound server or card.

import std.interop.dl;
import std.os;

fn sysBackends(BackendKind k) : List<Shared<Backend>> ! AudioError {
    match k {
        Pulse => [pulseNew()],
        Alsa => [alsaNew()],
        Auto => [pulseNew(), alsaNew()],
        _ => AudioError.Unsupported("this backend is not available on Linux"),
    }
}

fn cText(*u8 p) : str unsafe { mem.isNull(p) ? "" : core.strFromBytes(p, core.strlen(p)) }

// ---------------------------------------------------------------- PulseAudio

type PaSimpleNew = extern c fn(*u8, *u8, i32, *u8, *u8, *PaSpec, *u8, *PaAttr, *i32) : *u8;
type PaSimpleWrite = extern c fn(*u8, *u8, u64, *i32) : i32;
type PaSimpleFree = extern c fn(*u8);
type PaStrerror = extern c fn(i32) : *u8;

// pa_sample_spec
struct PaSpec {
    i32 format;
    u32 rate;
    u8 channels;
}

// pa_buffer_attr
struct PaAttr {
    u32 maxlength;
    u32 tlength;
    u32 prebuf;
    u32 minreq;
    u32 fragsize;
}

struct Pulse : Backend {
    *u8 lib;
    *u8 s;
    PaSimpleWrite write;
    PaSimpleFree free;
    PaStrerror strerror;
    int frameBytes;
    List<u8> buf;

    fn open(ref self, ref Format f, view Options o) : void ! AudioError unsafe {
        let lib = dl.open("libpulse-simple.so.0");
        if lib == null { return AudioError.NoDevice("PulseAudio: libpulse-simple.so.0 is not installed"); }
        self.lib = lib.handle;
        let newp = lib.sym("pa_simple_new");
        let writep = lib.sym("pa_simple_write");
        let freep = lib.sym("pa_simple_free");
        let errp = lib.sym("pa_strerror");     // libpulse.so.0, which libpulse-simple loads
        if mem.isNull(newp) || mem.isNull(writep) || mem.isNull(freep) || mem.isNull(errp) {
            return AudioError.NoDevice("PulseAudio: libpulse-simple.so.0 lacks pa_simple_*");
        }
        self.write = core.bitcast<PaSimpleWrite>(writep);
        self.free = core.bitcast<PaSimpleFree>(freep);
        self.strerror = core.bitcast<PaStrerror>(errp);
        // PA_SAMPLE_U8, S16LE, S24LE, S32LE, FLOAT32LE: the server converts
        let fmt = match f.sample { U8 => 0, I16 => 3, I24 => 9, I32 => 7, F32 => 5 };
        var spec = PaSpec { format: i32(fmt), rate: u32.wrap(f.rate), channels: u8.wrap(f.channels) };
        self.frameBytes = f.frameBytes();
        let none = u32.wrap(-1);
        var attr = PaAttr {
            maxlength: none,
            tlength: u32.wrap(o.bufferFrames * self.frameBytes),
            prebuf: none,
            minreq: u32.wrap(o.periodFrames * self.frameBytes),
            fragsize: none,
        };
        var i32 err = 0;
        let mk = core.bitcast<PaSimpleNew>(newp);
        let s = mk(mem.null<u8>(), o.name.cstr(), 1, mem.null<u8>(), "playback".cstr(), mem.addr(spec),
            mem.null<u8>(), mem.addr(attr), mem.addr(err));
        if mem.isNull(s) { return AudioError.NoDevice("PulseAudio: {cText(self.strerror(err))}"); }
        self.s = s;
    }

    fn wait(ref self, int max) : int ! AudioError { max }    // write blocks instead

    fn lock(ref self, int frames) : *u8 unsafe {
        let n = frames * self.frameBytes;
        while self.buf.len() < n { ref self.buf.push(0); }
        mem.cast<u8>(self.buf.asSlice().data())
    }

    fn commit(ref self, int frames) : void ! AudioError unsafe {
        var i32 err = 0;
        let w = self.write;
        if w(self.s, mem.cast<u8>(self.buf.asSlice().data()), u64(frames * self.frameBytes), mem.addr(err)) < 0 {
            return AudioError.Failed("PulseAudio: {cText(self.strerror(err))}");
        }
    }

    fn close(ref self) unsafe {
        if !mem.isNull(self.s) {
            let f = self.free;
            f(self.s);
            self.s = mem.null<u8>();
        }
    }

    fn name(view self) : str { "pulse" }
}

fn pulseNew() : Shared<Backend> unsafe {
    new Pulse {
        lib: mem.null<u8>(), s: mem.null<u8>(),
        write: core.bitcast<PaSimpleWrite>(mem.null<u8>()), free: core.bitcast<PaSimpleFree>(mem.null<u8>()),
        strerror: core.bitcast<PaStrerror>(mem.null<u8>()), frameBytes: 0, buf: List<u8>(),
    }
}

// ---------------------------------------------------------------- ALSA

type SndPcmOpen = extern c fn(**u8, *u8, i32, i32) : i32;
type SndPcmSetParams = extern c fn(*u8, i32, i32, u32, u32, i32, u32) : i32;
type SndPcmWritei = extern c fn(*u8, *u8, u64) : int;
type SndPcmRecover = extern c fn(*u8, i32, i32) : i32;
type SndPcmClose = extern c fn(*u8) : i32;
type SndStrerror = extern c fn(i32) : *u8;
type SndSetErrorHandler = extern c fn(*u8) : i32;

// bicAlsaQuiet is the ALSA error handler while bic programs use ALSA:
// libasound would print to stderr when there is no card.
export c fn bicAlsaQuiet(*u8 file, i32 line, *u8 func, i32 err, *u8 fmt) { }

struct Alsa : Backend {
    *u8 pcm;
    SndPcmWritei writei;
    SndPcmRecover recover;
    SndPcmClose pclose;
    SndStrerror strerror;
    int frameBytes;
    List<u8> buf;

    fn open(ref self, ref Format f, view Options o) : void ! AudioError unsafe {
        let lib = dl.open("libasound.so.2");
        if lib == null { return AudioError.NoDevice("ALSA: libasound.so.2 is not installed"); }
        let openp = lib.sym("snd_pcm_open");
        let paramsp = lib.sym("snd_pcm_set_params");
        let writep = lib.sym("snd_pcm_writei");
        let recoverp = lib.sym("snd_pcm_recover");
        let closep = lib.sym("snd_pcm_close");
        let errp = lib.sym("snd_strerror");
        let handlerp = lib.sym("snd_lib_error_set_handler");
        if mem.isNull(openp) || mem.isNull(paramsp) || mem.isNull(writep) || mem.isNull(recoverp) || mem.isNull(closep) || mem.isNull(errp) {
            return AudioError.NoDevice("ALSA: libasound.so.2 lacks snd_pcm_*");
        }
        self.writei = core.bitcast<SndPcmWritei>(writep);
        self.recover = core.bitcast<SndPcmRecover>(recoverp);
        self.pclose = core.bitcast<SndPcmClose>(closep);
        self.strerror = core.bitcast<SndStrerror>(errp);
        if !mem.isNull(handlerp) { core.bitcast<SndSetErrorHandler>(handlerp)(core.fnAddr(bicAlsaQuiet)); }
        let dev = o.device != "" ? o.device : (os.env("BISMUTH_ALSA_DEVICE") ?? "default");
        var pcm = mem.null<u8>();
        let r = core.bitcast<SndPcmOpen>(openp)(mem.addr(pcm), dev.cstr(), 0, 0);    // SND_PCM_STREAM_PLAYBACK, blocking
        if r < 0 { return AudioError.NoDevice("ALSA: {dev}: {cText(self.strerror(r))}"); }
        self.pcm = pcm;
        let setParams = core.bitcast<SndPcmSetParams>(paramsp);
        let latency = u32.wrap(o.bufferFrames * 1000000 / f.rate);
        // SND_PCM_FORMAT_FLOAT_LE, else S16_LE; RW_INTERLEAVED; resampled by plug if need be
        var p = setParams(pcm, 14, 3, u32.wrap(f.channels), u32.wrap(f.rate), 1, latency);
        f.sample = SampleFormat.F32;
        if p < 0 {
            p = setParams(pcm, 2, 3, u32.wrap(f.channels), u32.wrap(f.rate), 1, latency);
            f.sample = SampleFormat.I16;
        }
        if p < 0 { return AudioError.NoDevice("ALSA: {dev}: {cText(self.strerror(p))}"); }
        self.frameBytes = f.frameBytes();
    }

    fn wait(ref self, int max) : int ! AudioError { max }    // writei blocks instead

    fn lock(ref self, int frames) : *u8 unsafe {
        let n = frames * self.frameBytes;
        while self.buf.len() < n { ref self.buf.push(0); }
        mem.cast<u8>(self.buf.asSlice().data())
    }

    fn commit(ref self, int frames) : void ! AudioError unsafe {
        var done = 0;
        let p = mem.cast<u8>(self.buf.asSlice().data());
        let w = self.writei;
        let rec = self.recover;
        while done < frames {
            let n = w(self.pcm, mem.offset(p, done * self.frameBytes), u64(frames - done));
            if n < 0 {
                // an underrun (EPIPE) or a suspend (ESTRPIPE): recover and go on
                let r = rec(self.pcm, i32.wrap(n), 1);
                if r < 0 { return AudioError.Failed("ALSA: {cText(self.strerror(r))}"); }
                continue;
            }
            done += n;
        }
    }

    fn close(ref self) unsafe {
        if !mem.isNull(self.pcm) {
            let c = self.pclose;
            c(self.pcm);
            self.pcm = mem.null<u8>();
        }
    }

    fn name(view self) : str { "alsa" }
}

fn alsaNew() : Shared<Backend> unsafe {
    new Alsa {
        pcm: mem.null<u8>(),
        writei: core.bitcast<SndPcmWritei>(mem.null<u8>()), recover: core.bitcast<SndPcmRecover>(mem.null<u8>()),
        pclose: core.bitcast<SndPcmClose>(mem.null<u8>()), strerror: core.bitcast<SndStrerror>(mem.null<u8>()),
        frameBytes: 0, buf: List<u8>(),
    }
}
