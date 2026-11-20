// audio on Windows: WASAPI in shared mode, event-driven, through COM
// vtable calls (std.interop.com). Everything COM happens on the mixer
// thread, which joins the multithreaded apartment, so the program's own
// threads may be in any apartment. The stream asks for 32-bit float at
// the mixer's rate and lets Windows convert (AUTOCONVERTPCM); where that
// is refused it takes the device's mix format.

import std.interop.com;

@link("kernel32") extern c fn CreateEventW(*u8 attrs, i32 manual, i32 initial, *u16 name) : *u8;
@link("kernel32") extern c fn WaitForSingleObject(*u8 h, u32 ms) : u32;
@link("kernel32") extern c fn CloseHandle(*u8 h) : i32;

fn sysBackends(BackendKind k) : List<Shared<Backend>> ! AudioError {
    match k {
        Auto => [wasapiNew()],
        Wasapi => [wasapiNew()],
        _ => AudioError.Unsupported("this backend is not available on Windows"),
    }
}

// WAVEFORMATEXTENSIBLE
struct WaveFormat packed {
    u16 tag;
    u16 channels;
    u32 rate;
    u32 avgBytes;
    u16 blockAlign;
    u16 bits;
    u16 extra;          // cbSize: 22, the bytes after this field
    u16 validBits;
    u32 channelMask;
    [16]u8 sub;         // the sub-format GUID
}

comptime assert sizeof(WaveFormat) == 40;

type EnumDefaultEndpoint = extern c fn(*u8, i32, i32, **u8) : i32;
type DeviceActivate = extern c fn(*u8, *com.Guid, u32, *u8, **u8) : i32;
type ClientInitialize = extern c fn(*u8, i32, u32, i64, i64, *u8, *u8) : i32;
type ClientU32 = extern c fn(*u8, *u32) : i32;
type ClientMixFormat = extern c fn(*u8, **u8) : i32;
type ClientCall = extern c fn(*u8) : i32;
type ClientSetEvent = extern c fn(*u8, *u8) : i32;
type ClientGetService = extern c fn(*u8, *com.Guid, **u8) : i32;
type RenderGetBuffer = extern c fn(*u8, u32, **u8) : i32;
type RenderRelease = extern c fn(*u8, u32, u32) : i32;

// {BCDE0395-E52F-467C-8E3D-C4579291692E}
fn clsidDeviceEnumerator() : com.Guid { com.guid(3168666517, 58671, 18044, 142, 61, 196, 87, 146, 145, 105, 46) }
// {A95664D2-9614-4F35-A746-DE8DB63617E6}
fn iidDeviceEnumerator() : com.Guid { com.guid(2841011410, 38420, 20277, 167, 70, 222, 141, 182, 54, 23, 230) }
// {1CB9AD4C-DBFA-4C32-B178-C2F568A703B2}
fn iidAudioClient() : com.Guid { com.guid(481930572, 56314, 19506, 177, 120, 194, 245, 104, 167, 3, 178) }
// {F294ACFC-3146-4483-A7BF-ADDCA7C260E2}
fn iidRenderClient() : com.Guid { com.guid(4069829884, 12614, 17539, 167, 191, 173, 220, 167, 194, 96, 226) }

const E_NOTFOUND = -2147023728;                 // 0x80070490: no default endpoint
const AUDCLNT_STREAMFLAGS_EVENTCALLBACK = 262144;        // 0x00040000
const AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM = 2147483648;   // 0x80000000
const AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY = 134217728;   // 0x08000000

struct Wasapi : Backend {
    bool coInit;
    *u8 enumr;
    *u8 dev;
    *u8 client;
    *u8 render;
    *u8 event;
    u32 bufFrames;
    bool started;

    fn open(ref self, ref Format f, view Options o) : void ! AudioError unsafe {
        let hr0 = com.CoInitializeEx(mem.null<u8>(), u32(com.COINIT_MULTITHREADED));
        self.coInit = hr0 >= 0;
        var i32 hr = 0;
        self.enumr = com.create(clsidDeviceEnumerator(), iidDeviceEnumerator(), ref hr);
        if com.failed(hr) { return AudioError.NoDevice("WASAPI: no device enumerator (HRESULT {com.hex(hr)})"); }
        let EnumDefaultEndpoint getDefault = com.method(self.enumr, 4);
        hr = getDefault(self.enumr, 0, 0, mem.addr(self.dev));    // eRender, eConsole
        if hr == i32(E_NOTFOUND) { return AudioError.NoDevice("WASAPI: no audio output device"); }
        if com.failed(hr) { return AudioError.NoDevice("WASAPI: no default output device (HRESULT {com.hex(hr)})"); }
        ref self.activate()?;
        let hns = i64(o.bufferFrames) * 10000000 / i64(f.rate);
        var want = waveFormat(f.rate, f.channels);
        let ClientInitialize init = com.method(self.client, 3);
        let flags = u32.wrap(AUDCLNT_STREAMFLAGS_EVENTCALLBACK | AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM | AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY);
        hr = init(self.client, 0, flags, hns, 0, mem.cast<u8>(mem.addr(want)), mem.null<u8>());
        if com.failed(hr) {
            // no conversion here: the device's own mix format, on a fresh client
            com.release(self.client);
            self.client = mem.null<u8>();
            ref self.activate()?;
            var mixp = mem.null<u8>();
            let ClientMixFormat getMix = com.method(self.client, 8);
            hr = getMix(self.client, mem.addr(mixp));
            if com.failed(hr) { return AudioError.NoDevice("WASAPI: GetMixFormat failed (HRESULT {com.hex(hr)})"); }
            let mf = fromWaveFormat(mixp, ref f);
            if !mf {
                com.CoTaskMemFree(mixp);
                return AudioError.Unsupported("WASAPI: the device's mix format is not float or 16/24/32-bit PCM");
            }
            let ClientInitialize init2 = com.method(self.client, 3);
            hr = init2(self.client, 0, u32.wrap(AUDCLNT_STREAMFLAGS_EVENTCALLBACK), hns, 0, mixp, mem.null<u8>());
            com.CoTaskMemFree(mixp);
            if com.failed(hr) { return AudioError.NoDevice("WASAPI: IAudioClient::Initialize failed (HRESULT {com.hex(hr)})"); }
        } else {
            f.sample = SampleFormat.F32;
        }
        self.event = CreateEventW(mem.null<u8>(), 0, 0, mem.null<u16>());
        if mem.isNull(self.event) { return AudioError.Failed("WASAPI: CreateEventW failed"); }
        let ClientSetEvent setEvent = com.method(self.client, 13);
        hr = setEvent(self.client, self.event);
        if com.failed(hr) { return AudioError.Failed("WASAPI: SetEventHandle failed (HRESULT {com.hex(hr)})"); }
        let ClientU32 bufSize = com.method(self.client, 4);
        hr = bufSize(self.client, mem.addr(self.bufFrames));
        if com.failed(hr) { return AudioError.Failed("WASAPI: GetBufferSize failed (HRESULT {com.hex(hr)})"); }
        var iid = iidRenderClient();
        let ClientGetService getService = com.method(self.client, 14);
        hr = getService(self.client, mem.addr(iid), mem.addr(self.render));
        if com.failed(hr) { return AudioError.Failed("WASAPI: no IAudioRenderClient (HRESULT {com.hex(hr)})"); }
    }

    priv fn activate(ref self) : void ! AudioError unsafe {
        var iid = iidAudioClient();
        let DeviceActivate act = com.method(self.dev, 3);
        let hr = act(self.dev, mem.addr(iid), u32(com.CLSCTX_ALL), mem.null<u8>(), mem.addr(self.client));
        if com.failed(hr) { return AudioError.NoDevice("WASAPI: IMMDevice::Activate failed (HRESULT {com.hex(hr)})"); }
    }

    fn wait(ref self, int max) : int ! AudioError unsafe {
        var u32 pad = 0;
        let ClientU32 padding = com.method(self.client, 6);
        let hr = padding(self.client, mem.addr(pad));
        if com.failed(hr) { return AudioError.Failed("WASAPI: the device went away (HRESULT {com.hex(hr)})"); }
        let room = int(self.bufFrames) - int(pad);
        if room > 0 { return room < max ? room : max; }
        // full: sleep until the device has played a period (or 100 ms, to
        // notice close)
        WaitForSingleObject(self.event, 100);
        0
    }

    fn lock(ref self, int frames) : *u8 unsafe {
        var p = mem.null<u8>();
        let RenderGetBuffer get = com.method(self.render, 3);
        if com.failed(get(self.render, u32.wrap(frames), mem.addr(p))) { return mem.null<u8>(); }
        p
    }

    fn commit(ref self, int frames) : void ! AudioError unsafe {
        let RenderRelease rel = com.method(self.render, 4);
        let hr = rel(self.render, u32.wrap(frames), 0);
        if com.failed(hr) { return AudioError.Failed("WASAPI: ReleaseBuffer failed (HRESULT {com.hex(hr)})"); }
        if !self.started {
            // the first period is in the buffer: start the clock
            let ClientCall start = com.method(self.client, 10);
            let hr2 = start(self.client);
            if com.failed(hr2) { return AudioError.Failed("WASAPI: Start failed (HRESULT {com.hex(hr2)})"); }
            self.started = true;
        }
    }

    fn close(ref self) unsafe {
        if self.started {
            let ClientCall stop = com.method(self.client, 11);
            stop(self.client);
            self.started = false;
        }
        com.release(self.render);
        com.release(self.client);
        com.release(self.dev);
        com.release(self.enumr);
        self.render = mem.null<u8>();
        self.client = mem.null<u8>();
        self.dev = mem.null<u8>();
        self.enumr = mem.null<u8>();
        if !mem.isNull(self.event) {
            CloseHandle(self.event);
            self.event = mem.null<u8>();
        }
        if self.coInit {
            com.CoUninitialize();
            self.coInit = false;
        }
    }

    fn name(view self) : str { "wasapi" }
}

fn wasapiNew() : Shared<Backend> unsafe {
    let none = mem.null<u8>();
    new Wasapi { coInit: false, enumr: none, dev: none, client: none, render: none, event: none, bufFrames: 0, started: false }
}

// waveFormat is 32-bit float at rate with channels channels.
fn waveFormat(int rate, int channels) : WaveFormat {
    // KSDATAFORMAT_SUBTYPE_IEEE_FLOAT {00000003-0000-0010-8000-00AA00389B71}
    var [16]u8 sub = [3, 0, 0, 0, 0, 0, 16, 0, 128, 0, 0, 170, 0, 56, 155, 113];
    WaveFormat {
        tag: 65534,                         // WAVE_FORMAT_EXTENSIBLE
        channels: u16.wrap(channels),
        rate: u32.wrap(rate),
        avgBytes: u32.wrap(rate * channels * 4),
        blockAlign: u16.wrap(channels * 4),
        bits: 32,
        extra: 22,
        validBits: 32,
        channelMask: u32(channels == 1 ? 4 : 3),   // front centre, or front left and right
        sub: sub,
    }
}

// fromWaveFormat reads a device's WAVEFORMATEX(TENSIBLE) into f, or
// reports that the mixer cannot write it.
fn fromWaveFormat(*u8 p, ref Format f) : bool unsafe {
    let w = mem.cast<WaveFormat>(p);
    var tag = int(w[0].tag);
    if tag == 65534 { tag = int(w[0].sub[0]) | (int(w[0].sub[1]) << 8); }
    let bits = int(w[0].bits);
    let ch = int(w[0].channels);
    if ch < 1 { return false; }
    f.rate = int(w[0].rate);
    f.channels = ch;
    if tag == 3 && bits == 32 {
        f.sample = SampleFormat.F32;
        return true;
    }
    if tag != 1 { return false; }
    match bits {
        16 => { f.sample = SampleFormat.I16; },
        24 => { f.sample = SampleFormat.I24; },
        32 => { f.sample = SampleFormat.I32; },     // also 24 valid bits in a 32-bit container
        _ => { return false; },
    }
    true
}
