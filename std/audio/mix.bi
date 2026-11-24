// The mixer: each pass adds every voice into a stereo float buffer,
// resampling with a 32.32 fixed-point position, then converts the mix to
// the device's format. It runs with the core's mutex held. No libm call
// is on this path, so a mix is bit-identical on every OS.

const FRAC_MASK = 4294967295;   // the low 32 bits: a position's fraction
const INV_2_24 = 0.000000059604644775390625f32;   // 2^-24

// gains is a voice's left and right gain: constant power for mono
// sources (the centre is -3 dB on each side), balance for stereo ones.
fn gains(f32 volume, f32 pan, int channels) : (f32, f32) {
    let p = pan < -1.0 ? -1.0f32 : (pan > 1.0 ? 1.0f32 : pan);
    if channels == 1 { return (volume * ((1.0 - p) * 0.5).sqrt(), volume * ((1.0 + p) * 0.5).sqrt()); }
    (volume * (p > 0.0 ? 1.0 - p : 1.0), volume * (p < 0.0 ? 1.0 + p : 1.0))
}

// stepOf is how far a voice moves through its source per output frame, in
// 32.32 fixed point.
fn stepOf(*Slot v, int outRate) : int unsafe {
    var s = f64(v[0].rate) / f64(outRate) * f64(v[0].pitch);
    if !(s > 0.0) { s = 0.0; }
    if s > 256.0 { s = 256.0; }
    int(s * 4294967296.0)
}

// fetch reads channel ch of frame idx of a source of n frames: wrapped
// for loops, silence outside it otherwise.
fn fetch(*f32 src, int n, int chans, int ch, int idx, bool wrap) : f32 unsafe {
    var k = idx;
    if wrap && n > 0 {
        k = k % n;
        if k < 0 { k += n; }
    }
    if k < 0 || k >= n { return 0.0; }
    src[k * chans + ch]
}

// cubic is the Catmull-Rom spline through p0..p3 at t between p1 and p2.
fn cubic(f32 p0, f32 p1, f32 p2, f32 p3, f32 t) : f32 {
    let a = 1.5 * (p1 - p2) + 0.5 * (p3 - p0);
    let b = p0 - 2.5 * p1 + 2.0 * p2 - 0.5 * p3;
    let c = 0.5 * (p2 - p0);
    ((a * t + b) * t + c) * t + p1
}

// kernel mixes up to frames output frames of voice v from src (n frames),
// stopping when its position reaches limit: there it wraps to the start
// if wrap is set (a loop), else it returns how many frames it mixed.
fn kernel(*Slot v, *f32 src, int n, int limit, bool wrap, *f32 out, int frames, int step, ref f32 gl, ref f32 gr, f32 dgl, f32 dgr) : int unsafe {
    let chans = v[0].channels;
    let isCubic = v[0].interp == Interp.Cubic;
    let si = step >> 32;
    let sf = step & FRAC_MASK;
    var pos = v[0].pos;
    var frac = v[0].frac;
    var l = gl;
    var r = gr;
    var i = 0;
    while i < frames {
        if pos >= limit {
            if !wrap || n <= 0 { break; }
            pos = pos % n;
        }
        let t = f32(frac >> 8) * INV_2_24;
        var a = 0.0f32;
        var b = 0.0f32;
        if !isCubic {
            if pos + 1 < n && pos >= 0 {
                let k = pos * chans;
                let a0 = src[k];
                a = a0 + (src[k + chans] - a0) * t;
                if chans == 2 {
                    let b0 = src[k + 1];
                    b = b0 + (src[k + 3] - b0) * t;
                }
            } else {
                let a0 = fetch(src, n, chans, 0, pos, wrap);
                a = a0 + (fetch(src, n, chans, 0, pos + 1, wrap) - a0) * t;
                if chans == 2 {
                    let b0 = fetch(src, n, chans, 1, pos, wrap);
                    b = b0 + (fetch(src, n, chans, 1, pos + 1, wrap) - b0) * t;
                }
            }
        } else {
            if pos >= 1 && pos + 2 < n {
                let k = pos * chans;
                a = cubic(src[k - chans], src[k], src[k + chans], src[k + 2 * chans], t);
                if chans == 2 { b = cubic(src[k - 1], src[k + 1], src[k + 3], src[k + 5], t); }
            } else {
                a = cubic(fetch(src, n, chans, 0, pos - 1, wrap), fetch(src, n, chans, 0, pos, wrap),
                    fetch(src, n, chans, 0, pos + 1, wrap), fetch(src, n, chans, 0, pos + 2, wrap), t);
                if chans == 2 {
                    b = cubic(fetch(src, n, chans, 1, pos - 1, wrap), fetch(src, n, chans, 1, pos, wrap),
                        fetch(src, n, chans, 1, pos + 1, wrap), fetch(src, n, chans, 1, pos + 2, wrap), t);
                }
            }
        }
        if chans == 1 { b = a; }
        l += dgl;
        r += dgr;
        out[2 * i] += a * l;
        out[2 * i + 1] += b * r;
        frac += sf;
        pos += si + (frac >> 32);
        frac = frac & FRAC_MASK;
        i += 1;
    }
    v[0].pos = pos;
    v[0].frac = frac;
    gl = l;
    gr = r;
    i
}

// streamFill moves source frames into a stream's window until it holds
// what the next frames output frames read, from its queue first and then
// from its callback.
fn streamFill(*Slot v, int frames, int step) unsafe {
    let ch = v[0].channels;
    let want = v[0].pos + ((v[0].frac + step * frames) >> 32) + 3;
    var need = want - v[0].win.len / ch;
    if need <= 0 { return; }
    let qn = (v[0].queue.len - v[0].qhead) / ch;
    if qn > 0 {
        let take = qn < need ? qn : need;
        fbufAppend(ref v[0].win, mem.offset(v[0].queue.p, v[0].qhead), take * ch);
        v[0].qhead += take * ch;
        need -= take;
        // compact once the consumed half is the larger one
        if v[0].qhead == v[0].queue.len {
            v[0].queue.len = 0;
            v[0].qhead = 0;
        } else if v[0].qhead > 4096 && v[0].qhead * 2 > v[0].queue.len {
            fbufDropFront(ref v[0].queue, v[0].qhead);
            v[0].qhead = 0;
        }
    }
    if need > 0 && v[0].hasFeed && !v[0].finished {
        ref v[0].fed.clear();
        let f = v[0].feed;
        let more = f(ref v[0].fed, need);
        let got = v[0].fed.len() / ch * ch;
        if got > 0 { fbufAppend(ref v[0].win, mem.cast<f32>(v[0].fed.asSlice().data()), got); }
        if !more { v[0].finished = true; }
    }
    if need > 0 && v[0].dec != null && !v[0].finished { decFill(v, need); }
}

// decFill reads up to need frames from a decoder stream's decoder into its
// window, rewinding it at the end when the stream loops.
fn decFill(*Slot v, int need) unsafe {
    let dq = v[0].dec;
    if dq == null { return; }
    var d = dq;
    let ch = v[0].channels;
    ref v[0].fed.clear();
    var left = need;
    var rewound = false;
    while left > 0 {
        match ref d.read(ref v[0].fed, left) {
            Ok(n) => {
                left -= n;
                if n > 0 { rewound = false; }
                if left > 0 {
                    // the end: start over, unless it has nothing to give
                    if !v[0].decLoop || rewound || (ref d.rewind()).isErr() {
                        v[0].finished = true;
                        break;
                    }
                    rewound = true;
                }
            },
            Err(e) => {
                v[0].finished = true;
                break;
            },
        }
    }
    let got = v[0].fed.len() / ch * ch;
    if got > 0 { fbufAppend(ref v[0].win, mem.cast<f32>(v[0].fed.asSlice().data()), got); }
}

// mixSlot adds one voice's next frames frames to out, ramping its gains
// from where the last pass left them, and frees it when it ends.
fn mixSlot(*Core c, *Slot v, *f32 out, int frames) unsafe {
    var tl = 0.0f32;
    var tr = 0.0f32;
    if !v[0].stopping {
        let (gl, gr) = gains(v[0].volume, v[0].pan, v[0].channels);
        tl = gl;
        tr = gr;
    }
    if v[0].fresh {
        v[0].fresh = false;
        if v[0].stopping {
            freeSlot(v);
            return;
        }
        v[0].gl = tl;
        v[0].gr = tr;
    }
    var gl = v[0].gl;
    var gr = v[0].gr;
    let dgl = (tl - gl) / f32(frames);
    let dgr = (tr - gr) / f32(frames);
    let step = stepOf(v, c[0].fmt.rate);
    var ended = false;
    if !v[0].stream {
        let s = v[0].sound;
        if s == null {
            freeSlot(v);
            return;
        }
        let n = s.frames();
        let src = s.samples().data();
        let done = kernel(v, src, n, n, v[0].looping, out, frames, step, ref gl, ref gr, dgl, dgr);
        ended = done < frames;
    } else {
        streamFill(v, frames, step);
        let ch = v[0].channels;
        let n = v[0].win.len / ch;
        let lim = v[0].finished ? n : n - (v[0].interp == Interp.Cubic ? 2 : 1);
        let done = kernel(v, v[0].win.p, n, lim, false, out, frames, step, ref gl, ref gr, dgl, dgr);
        if done < frames && v[0].finished && v[0].qhead >= v[0].queue.len { ended = true; }
        // keep one frame before the position: interpolation looks back
        let drop = v[0].pos - 1;
        if drop > 0 {
            let d = drop * ch > v[0].win.len ? v[0].win.len / ch : drop;
            fbufDropFront(ref v[0].win, d * ch);
            v[0].pos -= d;
        }
    }
    v[0].gl = tl;
    v[0].gr = tr;
    if ended || v[0].stopping { freeSlot(v); }
}

// mixInto mixes frames frames of every playing voice and writes them to
// dst in the device's format. The core's mutex is held.
fn mixInto(*Core c, *u8 dst, int frames) unsafe {
    if c[0].mixCap < frames * 2 {
        c[0].mix = mem.cast<f32>(core.realloc(mem.cast<u8>(c[0].mix), frames * 8));
        c[0].mixCap = frames * 2;
    }
    let mix = c[0].mix;
    core.memset(mem.cast<u8>(mix), 0, frames * 8);
    for i in 0..c[0].slots.len() {
        let v = c[0].slots.slot(i);
        if v[0].active && !v[0].paused { mixSlot(c, v, mix, frames); }
    }
    convert(mix, frames, c[0].fmt, c[0].master, dst);
}

// clamp1 limits x to -1..1, and makes NaN silence.
fn clamp1(f32 x) : f32 {
    if x != x { return 0.0; }
    x < -1.0 ? -1.0f32 : (x > 1.0 ? 1.0f32 : x)
}

// chanOf is output channel k of a stereo frame: mono is the average,
// channels past the second are silent.
fn chanOf(f32 l, f32 r, int chans, int k) : f32 {
    if chans == 1 { return (l + r) * 0.5; }
    k == 0 ? l : (k == 1 ? r : 0.0f32)
}

// quant rounds x (in -1..1) times scale to the nearest integer, halves
// away from zero.
fn quant(f32 x, f32 scale) : int {
    let v = clamp1(x) * scale;
    int(v < 0.0 ? v - 0.5 : v + 0.5)
}

// convert writes a stereo float mix, times master, in format f.
fn convert(*f32 mix, int frames, Format f, f32 master, *u8 dst) unsafe {
    let ch = f.channels;
    var j = 0;
    match f.sample {
        F32 => {
            let o = mem.cast<f32>(dst);
            for i in 0..frames {
                let l = mix[2 * i] * master;
                let r = mix[2 * i + 1] * master;
                for k in 0..ch {
                    o[j] = clamp1(chanOf(l, r, ch, k));
                    j += 1;
                }
            }
        },
        I16 => {
            let o = mem.cast<i16>(dst);
            for i in 0..frames {
                let l = mix[2 * i] * master;
                let r = mix[2 * i + 1] * master;
                for k in 0..ch {
                    o[j] = i16.wrap(quant(chanOf(l, r, ch, k), 32767.0));
                    j += 1;
                }
            }
        },
        I24 => {
            for i in 0..frames {
                let l = mix[2 * i] * master;
                let r = mix[2 * i + 1] * master;
                for k in 0..ch {
                    let v = quant(chanOf(l, r, ch, k), 8388607.0);
                    dst[3 * j] = u8.wrap(v);
                    dst[3 * j + 1] = u8.wrap(v >> 8);
                    dst[3 * j + 2] = u8.wrap(v >> 16);
                    j += 1;
                }
            }
        },
        I32 => {
            let o = mem.cast<i32>(dst);
            for i in 0..frames {
                let l = mix[2 * i] * master;
                let r = mix[2 * i + 1] * master;
                for k in 0..ch {
                    // f64: an f32 has too few bits to land on every i32
                    let v = f64(clamp1(chanOf(l, r, ch, k))) * 2147483647.0;
                    o[j] = i32.wrap(int(v < 0.0 ? v - 0.5 : v + 0.5));
                    j += 1;
                }
            }
        },
        U8 => {
            for i in 0..frames {
                let l = mix[2 * i] * master;
                let r = mix[2 * i + 1] * master;
                for k in 0..ch {
                    dst[j] = u8.wrap(quant(chanOf(l, r, ch, k), 127.0) + 128);
                    j += 1;
                }
            }
        },
    }
}
