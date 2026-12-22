// audio on macOS: CoreAudio's AudioQueue, loaded at run time, so a program
// that imports audio starts on a machine without a sound device and gets
// NoDevice there. The queue converts whatever rate, channels and samples
// it is given to the device's, so the format asked for is the one mixed.

import std.interop.dl;

fn sysBackends(BackendKind k) : List<Shared<Backend>> ! AudioError {
    match k {
        CoreAudio => [queueNew()],
        Auto => [queueNew()],
        _ => AudioError.Unsupported("this backend is not available on macOS"),
    }
}

type AqCallback = extern c fn(*u8, *u8, *u8);
type AqNewOutput = extern c fn(*AqFormat, AqCallback, *u8, *u8, *u8, u32, **u8) : i32;
type AqAllocate = extern c fn(*u8, u32, **AqBuffer) : i32;
type AqEnqueue = extern c fn(*u8, *AqBuffer, u32, *u8) : i32;
type AqStart = extern c fn(*u8, *u8) : i32;
type AqStop = extern c fn(*u8, u8) : i32;

// libdispatch, part of libSystem
extern c fn dispatch_semaphore_create(i64 n) : *u8;
unsafe extern c fn dispatch_semaphore_signal(*u8 s) : i64;
unsafe extern c fn dispatch_semaphore_wait(*u8 s, u64 until) : i64;
extern c fn dispatch_time(u64 when, i64 nanos) : u64;
unsafe extern c fn dispatch_release(*u8 s);

// AudioStreamBasicDescription
struct AqFormat {
    f64 rate;
    u32 id;
    u32 flags;
    u32 packetBytes;
    u32 packetFrames;
    u32 frameBytes;
    u32 channels;
    u32 bits;
    u32 reserved = 0;
}

// AudioQueueBuffer, as far as it is used
struct AqBuffer {
    u32 capacity;
    *u8 data;
    u32 bytes;
}

const LPCM = 0x6c70636d; // 'lpcm'
const FLAG_FLOAT = 1;
const FLAG_SIGNED = 4;
const FLAG_PACKED = 8;

// What the queue's thread and the mixer's share.
struct AqShared {
    int played = 0; // buffers the queue has given back, atomic
    *u8 sem;
}

// The queue gives buffers back in the order it got them, so counting them
// says which is free. This runs on a thread of the queue's.
export c fn bismuthAudioQueuePlayed(*u8 user, *u8 queue, *u8 buffer) unsafe {
    let s = mem.cast<AqShared>(user);
    core.atomicAdd(mem.addr(s[0].played), 1);
    dispatch_semaphore_signal(s[0].sem);
}

struct Queue : Backend {
    *u8 q;
    *AqShared shared;
    List<*AqBuffer> buffers;
    int sent = 0;
    int period = 0;
    int frameBytes = 0;
    bool started = false;
    AqEnqueue enqueue;
    AqStart begin;
    AqStop stop;
    AqStop dispose;

    fn open(ref self, ref Format f, view Options o) : void ! AudioError unsafe {
        if f.channels < 1 || f.rate < 1 { return AudioError.Unsupported("CoreAudio: {f.channels} channels at {f.rate} Hz"); }
        let lib = dl.open("/System/Library/Frameworks/AudioToolbox.framework/AudioToolbox");
        if lib == null { return AudioError.NoDevice("CoreAudio: AudioToolbox.framework is not there"); }
        let newp = lib.sym("AudioQueueNewOutput");
        let allocp = lib.sym("AudioQueueAllocateBuffer");
        let enqueuep = lib.sym("AudioQueueEnqueueBuffer");
        let startp = lib.sym("AudioQueueStart");
        let stopp = lib.sym("AudioQueueStop");
        let disposep = lib.sym("AudioQueueDispose");
        if mem.isNull(newp) || mem.isNull(allocp) || mem.isNull(enqueuep) || mem.isNull(startp) || mem.isNull(stopp) || mem.isNull(disposep) {
            return AudioError.NoDevice("CoreAudio: AudioToolbox.framework has no AudioQueue");
        }
        self.enqueue = core.bitcast<AqEnqueue>(enqueuep);
        self.begin = core.bitcast<AqStart>(startp);
        self.stop = core.bitcast<AqStop>(stopp);
        self.dispose = core.bitcast<AqStop>(disposep);
        self.shared = mem.alloc<AqShared>(1);
        self.shared[0].played = 0;
        self.shared[0].sem = dispatch_semaphore_create(0);
        self.frameBytes = f.frameBytes();
        self.period = max(o.periodFrames, 1);
        let u32 kind = match f.sample { F32 => FLAG_FLOAT, U8 => 0, _ => FLAG_SIGNED };
        var d = AqFormat {
            rate: f64(f.rate), id: LPCM, flags: kind | FLAG_PACKED,
            packetBytes: u32(self.frameBytes), packetFrames: 1, frameBytes: u32(self.frameBytes),
            channels: u32(f.channels), bits: u32(8 * sampleBytes(f.sample)),
        };
        let cb = core.bitcast<AqCallback>(core.fnAddr(bismuthAudioQueuePlayed));
        let r = core.bitcast<AqNewOutput>(newp)(mem.addr(d), cb, mem.cast<u8>(self.shared), mem.null<u8>(), mem.null<u8>(), 0, mem.addr(self.q));
        if r != 0 { return AudioError.NoDevice("CoreAudio: AudioQueueNewOutput gave {r}"); }
        for i in 0..max(2, (o.bufferFrames + self.period - 1) / self.period) {
            var b = mem.null<AqBuffer>();
            let e = core.bitcast<AqAllocate>(allocp)(self.q, u32(self.period * self.frameBytes), mem.addr(b));
            if e != 0 { return AudioError.Failed("CoreAudio: AudioQueueAllocateBuffer gave {e}"); }
            ref self.buffers.push(b);
        }
    }

    fn wait(ref self, int max) : int ! AudioError unsafe {
        if self.sent - core.atomicLoad(mem.addr(self.shared[0].played)) >= self.buffers.len() {
            // all with the queue: until it gives one back (or 100 ms, to
            // see a close)
            dispatch_semaphore_wait(self.shared[0].sem, dispatch_time(0, 100_000_000));
            return 0;
        }
        max < self.period ? max : self.period
    }

    fn lock(ref self, int frames) : *u8 unsafe { self.buffers[self.sent % self.buffers.len()][0].data }

    fn commit(ref self, int frames) : void ! AudioError unsafe {
        let b = self.buffers[self.sent % self.buffers.len()];
        b[0].bytes = u32(frames * self.frameBytes);
        let enqueue = self.enqueue;
        let e = enqueue(self.q, b, 0, mem.null<u8>());
        if e != 0 { return AudioError.Failed("CoreAudio: AudioQueueEnqueueBuffer gave {e}"); }
        self.sent += 1;
        // (started full, so that it does not run dry at once)
        if !self.started && self.sent == self.buffers.len() {
            let begin = self.begin;
            let r = begin(self.q, mem.null<u8>());
            if r != 0 { return AudioError.Failed("CoreAudio: AudioQueueStart gave {r}"); }
            self.started = true;
        }
    }

    fn close(ref self) unsafe {
        if !mem.isNull(self.q) {
            // both wait for the queue's thread, so that nothing calls back after
            let stop = self.stop;
            let dispose = self.dispose;
            stop(self.q, 1);
            dispose(self.q, 1);
            self.q = mem.null<u8>();
        }
        if !mem.isNull(self.shared) {
            dispatch_release(self.shared[0].sem);
            mem.free(self.shared);
            self.shared = mem.null<AqShared>();
        }
    }

    fn name(view self) : str { "coreaudio" }
}

fn queueNew() : Shared<Backend> unsafe {
    new Queue {
        q: mem.null<u8>(), shared: mem.null<AqShared>(), buffers: List<*AqBuffer>(),
        enqueue: core.bitcast<AqEnqueue>(mem.null<u8>()), begin: core.bitcast<AqStart>(mem.null<u8>()),
        stop: core.bitcast<AqStop>(mem.null<u8>()), dispose: core.bitcast<AqStop>(mem.null<u8>()),
    }
}
