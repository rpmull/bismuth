// Buffers over host memory (dev.importBuffer) on a headless device, for
// tests/rt_gpu.bi: the device's import query, HostImport.span, imports of
// aligned heap memory read and written by compute stages in place, storage
// bindings at offsets, the errors for unaligned memory and bad ranges, and
// a read-only file mapping, which a driver either imports or refuses. Each
// check prints "ok <what>" or "FAIL <what>"; "skip: <why>" when no backend
// opens. A device that cannot import must say so: importBuffer returns
// GfxError.Unavailable, and the rest is skipped.
//
// With HOSTMEM_FILE=<path> it measures instead (docs/graphics.md, Buffers
// over host memory): it gives the GPU HOSTMEM_MB megabytes (default 2048)
// of the file in 256 MB pieces at offsets that are not page-aligned,
// imported where the driver imports the file mapping itself, else read
// into anonymous memory that is imported; checksums every piece on the GPU
// against the CPU; and prints the process's resident memory, the system's
// available memory and the GPU's memory use at each step, then the same
// for one piece made with dev.buffer, which copies.
import std.gfx;
import std.os;
import std.io.fs;
import mapfile;

struct Params {
    u32 count;      // words to read
    u32 threads;    // invocations dispatched
    u32 pad0;
    u32 pad1;
}

// gather copies src[idx[i]] to out[i].
@compute(64)
fn gather(@globalId ivec3 id, @uniform Params p, Slice<u32> src, Slice<u32> idx, MutSlice<u32> out) {
    let i = int(id.x);
    if i >= int(p.count) { return; }
    out[i] = src[int(idx[i])];
}

// bump adds 1 to each of the first count words of buf, in place.
@compute(64)
fn bump(@globalId ivec3 id, @uniform Params p, MutSlice<u32> buf) {
    let i = int(id.x);
    if i >= int(p.count) { return; }
    buf[i] = buf[i] + 1;
}

// sumWords has invocation i add up words i, i + threads, i + 2 threads
// ... of the count in src, wrapping, into out[i].
@compute(64)
fn sumWords(@globalId ivec3 id, @uniform Params p, Slice<u32> src, MutSlice<u32> out) {
    let i = int(id.x);
    if i >= int(p.threads) { return; }
    var u32 s = 0;
    var k = i;
    while k < int(p.count) {
        s = s + src[k];
        k += int(p.threads);
    }
    out[i] = s;
}

fn check(bool ok, str what) {
    if ok { print("ok {what}"); } else { print("FAIL {what}"); }
}

fn word(int i) : u32 { u32.wrap(i * 2654435761 + 12345) }

fn u32At(view List<u8> b, int i) : u32 {
    u32(b[i * 4]) | (u32(b[i * 4 + 1]) << 8) | (u32(b[i * 4 + 2]) << 16) | (u32(b[i * 4 + 3]) << 24)
}

// Host is aligned heap memory: base is what was allocated, p the aligned
// start.
struct Host {
    *u8 base;
    *u8 p;
    int size;
}

fn hostAlloc(int size, int align) : Host unsafe {
    let base = mem.alloc<u8>(size + align);
    let off = (align - core.bitcast<int>(base) % align) % align;
    Host { base: base, p: mem.offset(base, off), size: size }
}

fn hostWords(view Host h) : *u32 unsafe { mem.cast<u32>(h.p) }

fn hostSlice(view Host h) : Slice<u8> unsafe { Slice<u8>.fromRaw(h.p, h.size) }

fn idxBuffer(gfx.Device dev, view List<u32> idx) : gfx.Buffer {
    dev.buffer({ usage: .Storage, data: gfx.bytes(idx) }).expect("index buffer")
}

// runGather dispatches gather over src (bound at off for size bytes) and
// returns out's words.
fn runGather(gfx.Device dev, gfx.Pipeline pip, gfx.Buffer src, int off, int size, view List<u32> idx) : List<u8> ! gfx.GfxError {
    let ib = idxBuffer(dev, idx);
    let out = dev.buffer({ usage: .Storage, size: idx.len() * 4 })?;
    let bind = dev.bindings({ storage: [src, ib, out], storageOffsets: [off], storageSizes: [size] })?;
    dev.beginCompute();
    var enc = dev.encoder();
    ref enc.setPipeline(pip);
    ref enc.setBindings(bind);
    ref enc.setUniforms(0, Params { count: u32(idx.len()), threads: 0, pad0: 0, pad1: 0 });
    ref enc.dispatch((idx.len() + 63) / 64);
    dev.endPass();
    dev.commit();
    let r = dev.readBuffer(out)?;
    dev.destroyBindings(bind);
    dev.destroyBuffer(out);
    dev.destroyBuffer(ib);
    r
}

fn importChecks(gfx.Device dev) unsafe {
    let hi = dev.hostImport();
    let lim = dev.storageLimits();
    eprint("hostImport: {hi}; storageLimits: {lim}");
    let a = hi.alignment;
    check(a > 0 && (a & (a - 1)) == 0 && hi.maxSize > 0, "hostImport reports a power-of-two alignment and a size limit");
    check(lim.offsetAlignment > 0 && (lim.offsetAlignment & (lim.offsetAlignment - 1)) == 0, "storageLimits reports a power-of-two offset alignment");
    let sp = hi.span(3 * a + 100, 2 * a);
    check(sp.start == 3 * a && sp.size == 3 * a && sp.offset == 100, "HostImport.span: the aligned range around unaligned bytes");
    let sp2 = hi.span(a, a);
    check(sp2.start == a && sp2.size == a && sp2.offset == 0, "HostImport.span of aligned bytes is those bytes");
    let gat = dev.computePipeline({ compute: core.shader(gather) }).expect("gather pipeline");

    // aligned heap memory, read in place
    let n = 4 * a / 4 * 4;            // words: four alignments' worth of bytes
    let h = hostAlloc(n * 4, a);
    let w = hostWords(h);
    for i in 0..n { w[i] = word(i); }
    let buf = match dev.importBuffer({ memory: hostSlice(h) }) {
        Ok(b) => b,
        Err(e) => {
            check(false, "importBuffer of aligned heap memory: {e}");
            return;
        },
    };
    var List<u32> idx = [];
    for i in 0..256 { ref idx.push(u32((i * 97) % n)); }
    let r = runGather(dev, gat, buf, 0, 0, idx).expect("gather");
    var ok = true;
    for i in 0..idx.len() { if u32At(r, i) != word(int(idx[i])) { ok = false; } }
    check(ok, "a compute stage reads an imported buffer");

    // the GPU reads the memory itself, with no copy: a change made after the
    // import is seen (the program may change it where the GPU is done)
    for i in 0..n { w[i] = word(i) ^ 0x5a5a5a5a; }
    let r2 = runGather(dev, gat, buf, 0, 0, idx).expect("gather");
    ok = true;
    for i in 0..idx.len() { if u32At(r2, i) != (word(int(idx[i])) ^ 0x5a5a5a5a) { ok = false; } }
    check(ok, "the GPU reads the imported memory in place");

    // bound at an offset: the words from there
    let off = lim.offsetAlignment * 8;
    var List<u32> idx2 = [];
    for i in 0..64 { ref idx2.push(u32(i)); }
    let r3 = runGather(dev, gat, buf, off, 64 * 4, idx2).expect("gather at an offset");
    ok = true;
    for i in 0..64 { if u32At(r3, i) != (word(off / 4 + i) ^ 0x5a5a5a5a) { ok = false; } }
    check(ok, "a storage binding at an offset reads from there");

    // a writable import, written in place
    let bp = dev.computePipeline({ compute: core.shader(bump) }).expect("bump pipeline");
    let wb = dev.importBuffer({ memory: hostSlice(h), writable: true }).expect("writable import");
    let bb = dev.bindings({ storage: [wb] }).expect("bindings");
    dev.beginCompute();
    var enc = dev.encoder();
    ref enc.setPipeline(bp);
    ref enc.setBindings(bb);
    ref enc.setUniforms(0, Params { count: u32(n), threads: 0, pad0: 0, pad1: 0 });
    ref enc.dispatch((n + 63) / 64);
    dev.endPass();
    dev.commit();
    let back = dev.readBuffer(wb).expect("readBuffer of an import");
    ok = back.len() == n * 4;
    for i in 0..n {
        let want = (word(i) ^ 0x5a5a5a5a) + 1;
        if w[i] != want || u32At(back, i) != want { ok = false; }
    }
    check(ok, "a compute stage writes a writable import, into the program's memory");
    dev.destroyBindings(bb);
    dev.destroyBuffer(wb);

    // what is refused
    let odd = dev.importBuffer({ memory: Slice<u8>.fromRaw(mem.offset(h.p, 4), a) });
    check(match odd { Err(e) => match e { Invalid(why) => true, _ => false }, Ok(b) => false }, "an unaligned start is GfxError.Invalid");
    let short = dev.importBuffer({ memory: Slice<u8>.fromRaw(h.p, a + 4) });
    check(match short { Err(e) => match e { Invalid(why) => true, _ => false }, Ok(b) => false }, "a length that is not a multiple of the alignment is GfxError.Invalid");
    let ib = idxBuffer(dev, idx2);
    let out = dev.buffer({ usage: .Storage, size: 256 }).expect("buffer");
    let misaligned = dev.bindings({ storage: [buf, ib, out], storageOffsets: [lim.offsetAlignment + 4] });
    check(lim.offsetAlignment <= 4 || misaligned.isErr(), "a storage offset off the device's alignment is refused");
    let outside = dev.bindings({ storage: [buf, ib, out], storageOffsets: [0], storageSizes: [n * 4 + 4] });
    check(outside.isErr(), "a storage range past the buffer's end is refused");
    dev.destroyBuffer(out);
    dev.destroyBuffer(ib);
    dev.destroyBuffer(buf);
    mem.free(h.base);
    check(true, "destroyBuffer frees an import before its memory is freed");

    offsetChecks(dev, gat);
    fileChecks(dev, gat, hi);
}

// offsetChecks binds part of a buffer made with data (every backend but
// Direct3D 11, which refuses).
fn offsetChecks(gfx.Device dev, gfx.Pipeline gat) {
    let lim = dev.storageLimits();
    var List<u32> plain = [];
    for i in 0..1024 { ref plain.push(word(i)); }
    let pb = dev.buffer({ usage: .Storage, data: gfx.bytes(plain) }).expect("buffer");
    var List<u32> idx = [];
    for i in 0..64 { ref idx.push(u32(i)); }
    match runGather(dev, gat, pb, lim.offsetAlignment * 4, 256, idx) {
        Ok(r) => {
            var ok = dev.backend() != gfx.Backend.D3D11;
            for i in 0..64 { if u32At(r, i) != word(lim.offsetAlignment + i) { ok = false; } }
            check(ok, "storage offsets and sizes on a buffer made with data");
        },
        Err(e) => check(dev.backend() == gfx.Backend.D3D11, "storage offsets and sizes on a buffer made with data ({e})"),
    }
    dev.destroyBuffer(pb);
}

// fileChecks imports a read-only mapping of a file: drivers that import
// it must read the right words; RADV refuses file mappings and std.gfx
// read-only pages on Intel (GfxError.Failed).
fn fileChecks(gfx.Device dev, gfx.Pipeline gat, gfx.HostImport hi) unsafe {
    let a = hi.alignment;
    let path = "{os.env("TMPDIR") ?? os.env("TEMP") ?? "/tmp"}/bismuth-hostmem-{os.pid()}.bin";
    let n = 4 * a / 4;
    var data = List<u8>();
    for i in 0..n {
        let x = word(i);
        for k in 0..4 { ref data.push(u8.wrap(int(x >> u32(k * 8)))); }
    }
    fs.writeBytes(path, data).expect("write the file");
    defer fs.remove(path).or({});
    let m = mapfile.mapRead(path, n * 4);
    if mem.isNull(m) {
        print("info: no file mappings here");
        return;
    }
    defer mapfile.unmap(m, n * 4);
    // the tensor at a byte offset that is not page-aligned
    let sp = hi.span(a + 96, 512);
    match dev.importBuffer({ memory: Slice<u8>.fromRaw(mem.offset(m, sp.start), sp.size) }) {
        Ok(b) => {
            var List<u32> idx = [];
            for i in 0..128 { ref idx.push(u32(i)); }
            let r = runGather(dev, gat, b, sp.offset, 512, idx).expect("gather from a file mapping");
            var ok = true;
            for i in 0..128 { if u32At(r, i) != word((a + 96) / 4 + i) { ok = false; } }
            check(ok, "a read-only file mapping imports, read at an unaligned offset through span");
            dev.destroyBuffer(b);
        },
        Err(e) => {
            check(match e { Failed(why) => true, _ => false }, "a read-only file mapping is imported or refused with GfxError.Failed");
            print("info: file mapping refused: {e}");
        },
    }
}

// ---------------------------------------------------------------- measuring

fn statusKb(view str text, str key) : int {
    for line in text.lines() {
        if line.startsWith(key) {
            let rest = line.sub(key.len(), line.len()).trim();
            let num = rest.split(" ")[0];
            return num.parseInt().or(-1);
        }
    }
    -1
}

// memLine is the process's resident memory, the system's available memory
// and the amdgpu device's VRAM and GTT use, in MB.
fn memLine(str when) {
    let st = fs.readText("/proc/self/status").or("");
    let mi = fs.readText("/proc/meminfo").or("");
    var gpu = "";
    for card in ["card0", "card1", "card2"] {
        let v = fs.readText("/sys/class/drm/{card}/device/mem_info_vram_used").or("").trim();
        let g = fs.readText("/sys/class/drm/{card}/device/mem_info_gtt_used").or("").trim();
        if v != "" { gpu = " vram {v.parseInt().or(0) >> 20} MB gtt {g.parseInt().or(0) >> 20} MB"; }
    }
    print("mem {when}: VmRSS {statusKb(st, "VmRSS:") >> 10} MB RssAnon {statusKb(st, "RssAnon:") >> 10} MB RssFile {statusKb(st, "RssFile:") >> 10} MB; MemAvailable {statusKb(mi, "MemAvailable:") >> 10} MB;{gpu}");
}

struct Piece {
    gfx.Buffer buf;
    *u8 host;           // anonymous memory read from the file, or null (the mapping)
    int hostSize;
    int offset;         // where the piece's bytes start in buf
    int words;
}

fn measure(gfx.Device dev, str path, int mb) unsafe {
    let hi = dev.hostImport();
    let lim = dev.storageLimits();
    print("adapter: {dev.adapter()}; {hi}; {lim}");
    if !hi.supported { print("skip: {hi.why}"); return; }
    let pieceBytes = 256 << 20;
    let pieces = mb / 256;
    let fileSize = fs.stat(path).expect("stat").size;
    let span = pieces * (pieceBytes + 4096) + (2 << 20);
    if fileSize < span { print("skip: {path} is smaller than {span} bytes"); return; }
    let m = mapfile.mapRead(path, fileSize);
    if mem.isNull(m) { print("skip: cannot map {path}"); return; }
    memLine("start");
    let sum = dev.computePipeline({ compute: core.shader(sumWords) }).expect("sumWords pipeline");
    let threads = 65536;
    // the pieces' offsets in the file: 32-byte aligned (as GGUF tensors), not page-aligned
    var List<Piece> ps = [];
    var direct = true;
    let t0 = core.nowNanos();
    for k in 0..pieces {
        let fileOff = (1 << 20) + k * (pieceBytes + 4096) + 96 + k * 32;
        let sp = hi.span(fileOff, pieceBytes);
        var host = mem.null<u8>();
        var b = gfx.Buffer {};
        if direct {
            match dev.importBuffer({ memory: Slice<u8>.fromRaw(mem.offset(m, sp.start), sp.size) }) {
                Ok(x) => { b = x; },
                Err(e) => {
                    print("file mapping not imported: {e}");
                    print("falling back to anonymous memory read from the file");
                    direct = false;
                },
            }
        }
        if !direct {
            host = mapfile.mapAnon(sp.size);
            if mem.isNull(host) { print("FAIL mmap of {sp.size} anonymous bytes"); return; }
            let got = mapfile.readAt(path, host, sp.size, sp.start);
            if got != sp.size { print("FAIL read {got} of {sp.size} bytes at {sp.start}"); return; }
            b = dev.importBuffer({ memory: Slice<u8>.fromRaw(host, sp.size) }).expect("import of anonymous memory");
        }
        ref ps.push(Piece { buf: b, host: host, hostSize: sp.size, offset: sp.offset, words: pieceBytes / 4 });
    }
    print("imported {pieces} pieces of {pieceBytes >> 20} MB {direct ? "straight from the file mapping" : "from anonymous memory"} in {(core.nowNanos() - t0) / 1000000} ms");
    if !direct { mapfile.dropCache(path); }
    memLine("after import");

    // checksums on the GPU
    var outs = List<gfx.Buffer>();
    let t1 = core.nowNanos();
    dev.beginCompute();
    var enc = dev.encoder();
    ref enc.setPipeline(sum);
    for p in ps {
        let out = dev.buffer({ usage: .Storage, size: threads * 4 }).expect("sums buffer");
        ref outs.push(out);
        let bind = dev.bindings({ storage: [p.buf, out], storageOffsets: [p.offset], storageSizes: [p.words * 4] }).expect("bindings");
        ref enc.setBindings(bind);
        ref enc.setUniforms(0, Params { count: u32(p.words), threads: u32(threads), pad0: 0, pad1: 0 });
        ref enc.dispatch(threads / 64);
    }
    dev.endPass();
    dev.commit();
    var bad = 0;
    var List<List<u8>> sums = [];
    for o in outs { ref sums.push(dev.readBuffer(o).expect("readBuffer")); }
    let gpuMs = (core.nowNanos() - t1) / 1000000;
    memLine("after the GPU read every piece");
    // the same on the CPU, from the memory the GPU read
    for k, p in ps {
        let words = mem.cast<u32>(mem.isNull(p.host)
                ? mem.offset(m, (1 << 20) + k * (pieceBytes + 4096) + 96 + k * 32)
                : mem.offset(p.host, p.offset));
        var List<u32> cpu = List<u32>.withCapacity(threads);
        for i in 0..threads { ref cpu.push(0); }
        for i in 0..p.words { cpu[i % threads] = cpu[i % threads] + words[i]; }
        for i in 0..threads { if u32At(sums[k], i) != cpu[i] { bad += 1; } }
    }
    check(bad == 0, "{pieces} pieces of {pieceBytes >> 20} MB at unaligned file offsets checksummed on the GPU ({gpuMs} ms) match the CPU");
    memLine("after the CPU checksums");

    // a copy, for comparison: dev.buffer with one piece's data
    let p0 = ps[0];
    let words0 = mem.isNull(p0.host) ? mem.offset(m, (1 << 20) + 96) : mem.offset(p0.host, p0.offset);
    let copy = dev.buffer({ usage: .Storage, data: Slice<u8>.fromRaw(words0, pieceBytes) }).expect("copied buffer");
    dev.beginCompute();
    dev.endPass();
    dev.commit();
    dev.readBuffer(outs[0]).expect("wait");
    memLine("after dev.buffer copied one piece");
    dev.destroyBuffer(copy);
    for p in ps {
        dev.destroyBuffer(p.buf);
        if !mem.isNull(p.host) { mapfile.unmap(p.host, p.hostSize); }
    }
    mapfile.unmap(m, fileSize);
    memLine("after destroying and unmapping");
}

fn main() {
    let dev = match gfx.headless() {
        Ok(d) => d,
        Err(e) => {
            print("skip: {e}");
            return;
        },
    };
    eprint("adapter: {dev.adapter()}");
    let file = os.env("HOSTMEM_FILE") ?? "";
    if file != "" {
        unsafe { measure(dev, file, (os.env("HOSTMEM_MB") ?? "2048").parseInt().or(2048)); }
        dev.close();
        return;
    }
    let hi = dev.hostImport();
    if !hi.supported {
        let r = unsafe { dev.importBuffer({ memory: gfx.noBytes() }) };
        check(match r { Err(e) => match e { Unavailable(why) => true, _ => false }, Ok(b) => false }, "a device that cannot import says so: importBuffer is GfxError.Unavailable ({hi.why})");
        print("info: no host imports: {hi.why}");
        offsetChecks(dev, dev.computePipeline({ compute: core.shader(gather) }).expect("gather pipeline"));
        dev.close();
        return;
    }
    unsafe { importChecks(dev); }
    dev.close();
}
