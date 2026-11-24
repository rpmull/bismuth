// Sorted passes (PassDesc.sort), as bgfx sorts its draws: at endPass the
// pass's encoders are rewritten into new command streams in which the
// draws go in order of (sort key, pipeline, bindings), and recorded order
// within equal keys. Each draw carries the state it was recorded with
// (pipeline, bindings and the vertex and index buffers set in their
// place, uniform blocks, scissor, viewport, blend constant and the
// occlusion query counting); the new
// streams restate only what changes from one draw to the next, so a
// frame recorded with the pipeline changing on every draw is translated
// with as few pipeline and bindings changes as its keys allow.
//
// The backends translate the new streams instead of the encoders
// (passStreams/passStream in gfx.bi), with no change of their own. There
// are as many streams as the pass had encoders, each restating its state
// at its start, so a backend that translates encoders in parallel does
// the same with them.

// SortDraw is one draw of a sorted pass and the state it was recorded with.
struct SortDraw {
    *u32 draw;       // its OP_DRAW, OP_DRAW_INDEXED or OP_DRAW_INDIRECT command
    u32  pipe;
    u32  bind;
    *u32 scissor;    // the OP_SCISSOR command in force, or null (the whole target)
    *u32 viewport;   // the OP_VIEWPORT command in force, or null
    *u32 blendConst; // the OP_BLEND_CONSTANT command in force, or null (0, 0, 0, 0)
    int  unif;       // its uniform blocks: state unif of Sorter.unif, or -1
    int  vb;         // its setVertexBuffer/setIndexBuffer commands: state vb of Sorter.vbs, or -1
    u32  query;      // the occlusion query it counts into, or 0
}

// VB_SLOTS is the buffer commands a draw's vb state holds: one per
// vertex buffer slot, and the index buffer's last.
const VB_SLOTS = 9;

// Sorter is a device's scratch for sorted passes, reused every frame.
struct Sorter {
    **EncState streams;   // the sorted streams made so far; used this frame: 0..used-1
    int  nstreams;
    int  used;
    *SortDraw draws;
    *u64 keys;
    *u32 order;
    *u32 tmp;
    int  drawCap;
    **u32 unif;           // uniform states: nslots OP_UNIFORMS commands (or null) each
    int  unifCap;         // in pointers
    **u32 vbs;            // buffer states: VB_SLOTS OP_VERTEX_BUFFER/OP_INDEX_BUFFER commands (or null) each
    int  vbCap;
    *u32 counts;          // radixSort's 65536 buckets
}

fn newSorter() : Sorter unsafe {
    Sorter {
        streams: mem.null<*EncState>(), nstreams: 0, used: 0,
        draws: mem.null<SortDraw>(), keys: mem.null<u64>(), order: mem.null<u32>(), tmp: mem.null<u32>(), drawCap: 0,
        unif: mem.null<*u32>(), unifCap: 0, vbs: mem.null<*u32>(), vbCap: 0, counts: mem.null<u32>(),
    }
}

impl Sorter {
    fn release(ref self) unsafe {
        var i = 0;
        while i < self.nstreams {
            let e = self.streams[i];
            if !mem.isNull(e[0].words) { mem.free(e[0].words); }
            mem.free(e);
            i += 1;
        }
        if !mem.isNull(self.streams) { mem.free(self.streams); }
        if !mem.isNull(self.draws) {
            mem.free(self.draws);
            mem.free(self.keys);
            mem.free(self.order);
            mem.free(self.tmp);
        }
        if !mem.isNull(self.unif) { mem.free(self.unif); }
        if !mem.isNull(self.vbs) { mem.free(self.vbs); }
        self.vbs = mem.null<*u32>();
        self.vbCap = 0;
        if !mem.isNull(self.counts) { mem.free(self.counts); }
        self.counts = mem.null<u32>();
        self.streams = mem.null<*EncState>();
        self.nstreams = 0;
        self.draws = mem.null<SortDraw>();
        self.drawCap = 0;
        self.unif = mem.null<*u32>();
        self.unifCap = 0;
    }

    // stream hands out the next sorted stream of the frame, emptied.
    fn stream(ref self) : *EncState unsafe {
        if self.used == self.nstreams {
            let n = self.nstreams * 2 + 4;
            self.streams = mem.realloc(self.streams, n);
            var i = self.nstreams;
            while i < n {
                let e = mem.alloc<EncState>(1);
                mem.write(e, 0, EncState { words: mem.null<u32>(), len: 0, cap: 0, pass: 0, draws: 0, uniformBytes: 0 });
                self.streams[i] = e;
                i += 1;
            }
            self.nstreams = n;
        }
        let e = self.streams[self.used];
        self.used += 1;
        e[0].len = 0;
        e[0].draws = 0;
        e[0].uniformBytes = 0;
        e
    }

    fn reserveDraws(ref self, int n) unsafe {
        if n <= self.drawCap { return; }
        var c = self.drawCap * 2;
        if c < 1024 { c = 1024; }
        while c < n { c *= 2; }
        self.draws = mem.realloc(self.draws, c);
        self.keys = mem.realloc(self.keys, c);
        self.order = mem.realloc(self.order, c);
        self.tmp = mem.realloc(self.tmp, c);
        self.drawCap = c;
    }

    // newVbState adds a buffer state, a copy of cur, and returns its index.
    fn newVbState(ref self, int n, **u32 cur) : int unsafe {
        if (n + 1) * VB_SLOTS > self.vbCap {
            var c = self.vbCap * 2;
            if c < 256 { c = 256; }
            while c < (n + 1) * VB_SLOTS { c *= 2; }
            self.vbs = mem.realloc(self.vbs, c);
            self.vbCap = c;
        }
        let at = mem.offset(self.vbs, n * VB_SLOTS);
        for k in 0..VB_SLOTS { at[k] = cur[k]; }
        n
    }

    // newState adds a uniform state, a copy of cur, and returns its index.
    fn newState(ref self, int n, int stride, **u32 cur) : int unsafe {
        if (n + 1) * stride > self.unifCap {
            var c = self.unifCap * 2;
            if c < 1024 { c = 1024; }
            while c < (n + 1) * stride { c *= 2; }
            self.unif = mem.realloc(self.unif, c);
            self.unifCap = c;
        }
        let at = mem.offset(self.unif, n * stride);
        var k = 0;
        while k < stride {
            at[k] = cur[k];
            k += 1;
        }
        n
    }
}

// ensureWords makes room for n more words in a stream.
fn ensureWords(*EncState e, int n) unsafe {
    if e[0].len + n <= e[0].cap { return; }
    var c = e[0].cap * 2;
    if c < 1024 { c = 1024; }
    while c < e[0].len + n { c *= 2; }
    e[0].words = mem.realloc(e[0].words, c);
    e[0].cap = c;
}

// putWords appends n words from src to a stream.
fn putWords(*EncState e, *u32 src, int n) unsafe {
    ensureWords(e, n);
    mem.copy(mem.cast<u8>(mem.offset(e[0].words, e[0].len)), mem.cast<u8>(src), n * 4);
    e[0].len += n;
}

fn put2(*EncState e, int op, u32 x) unsafe {
    ensureWords(e, 2);
    let w = mem.offset(e[0].words, e[0].len);
    w[0] = u32.wrap(op);
    w[1] = x;
    e[0].len += 2;
}

fn putRect(*EncState e, int op, int x, int y, int w, int h) unsafe {
    ensureWords(e, 5);
    let p = mem.offset(e[0].words, e[0].len);
    p[0] = u32.wrap(op);
    p[1] = u32.wrap(x);
    p[2] = u32.wrap(y);
    p[3] = u32.wrap(w);
    p[4] = u32.wrap(h);
    e[0].len += 5;
}

// sortPass rewrites a sorted pass's encoders into sorted streams and
// points the pass at them.
fn sortPass(*DevState s, *PassRec rec) unsafe {
    let so = mem.addr(s[0].sorter);
    // the uniform slots in use, and the draws
    var nslots = 0;
    var total = 0;
    for k in 0..rec[0].encCount {
        let e = passEncoder(s, rec[0].firstEnc + k);
        total += e[0].draws;
        let words = e[0].words;
        var i = 0;
        while i < e[0].len {
            if int(words[i] & 255) == OP_UNIFORMS {
                let slot = int(words[i] >> 8);
                if slot < 16 && slot + 1 > nslots { nslots = slot + 1; }
            }
            i += opWords(words, i);
        }
    }
    if total == 0 { return; }
    ref so[0].reserveDraws(total);

    // each draw with its state and key; whether they are in key order
    // already, and the key bits that differ between draws
    var [16]*u32 cur;
    var nstates = 0;
    var [9]*u32 vcur;
    var nvb = 0;
    var n = 0;
    var inOrder = true;
    var u64 prev = 0;
    var u64 anyBits = 0;
    var u64 allBits = 18446744073709551615;
    for k in 0..rec[0].encCount {
        let e = passEncoder(s, rec[0].firstEnc + k);
        let words = e[0].words;
        // an encoder starts from nothing, as its replay would
        var u32 pipe = 0;
        var u32 bind = 0;
        var u32 key = 0;
        var sc = mem.null<u32>();
        var vp = mem.null<u32>();
        var bc = mem.null<u32>();
        for j in 0..nslots { cur[j] = mem.null<u32>(); }
        for j in 0..VB_SLOTS { vcur[j] = mem.null<u32>(); }
        var state = -1;
        var dirty = nslots > 0;
        var vbState = -1;
        var vbDirty = false;
        var u32 query = 0;
        var i = 0;
        while i < e[0].len {
            let w = mem.offset(words, i);
            let op = int(w[0] & 255);
            if op == OP_DRAW || op == OP_DRAW_INDEXED || op == OP_DRAW_INDIRECT {
                if dirty {
                    state = ref so[0].newState(nstates, nslots, mem.cast<*u32>(mem.addr(cur)));
                    nstates += 1;
                    dirty = false;
                }
                if vbDirty {
                    vbState = ref so[0].newVbState(nvb, mem.cast<*u32>(mem.addr(vcur)));
                    nvb += 1;
                    vbDirty = false;
                }
                so[0].draws[n] = SortDraw { draw: w, pipe: pipe, bind: bind, scissor: sc, viewport: vp, blendConst: bc, unif: state, vb: vbState, query: query };
                let k = (u64(key) << 32) | (u64(pipe & 65535) << 16) | u64(bind & 65535);
                so[0].keys[n] = k;
                so[0].order[n] = u32.wrap(n);
                if k < prev { inOrder = false; }
                prev = k;
                anyBits = anyBits | k;
                allBits = allBits & k;
                n += 1;
            } else if op == OP_UNIFORMS {
                let slot = int(w[0] >> 8);
                if slot < 16 {
                    cur[slot] = w;
                    dirty = true;
                }
            } else if op == OP_PIPELINE {
                pipe = w[1];
            } else if op == OP_BINDINGS {
                bind = w[1];
                // the bindings' buffers again
                for j in 0..VB_SLOTS { vcur[j] = mem.null<u32>(); }
                vbState = -1;
                vbDirty = false;
            } else if op == OP_VERTEX_BUFFER {
                let slot = int(w[0] >> 8);
                if slot < 8 { vcur[slot] = w; }
                vbDirty = true;
            } else if op == OP_INDEX_BUFFER {
                vcur[8] = w;
                vbDirty = true;
            } else if op == OP_SCISSOR {
                sc = w;
            } else if op == OP_VIEWPORT {
                vp = w;
            } else if op == OP_BLEND_CONSTANT {
                bc = w;
            } else if op == OP_SORT_KEY {
                key = w[1];
            } else if op == OP_BEGIN_QUERY {
                if query != 0 { panic("gfx: beginQuery while another query counts; endQuery first"); }
                query = w[1];
            } else if op == OP_END_QUERY {
                queryEnd(ref query);
            } else if op == OP_DISPATCH || op == OP_DISPATCH_INDIRECT {
                panic("gfx: dispatch in a render pass");
            }
            i += opWords(words, i);
        }
        queryStreamEnd(query);
    }
    // drawn in order already: the encoders are translated as they are
    if inOrder { return; }
    if mem.isNull(so[0].counts) { so[0].counts = mem.alloc<u32>(65536); }
    radixSort(so[0].keys, so[0].order, so[0].tmp, so[0].counts, n, anyBits ^ allBits);

    // the sorted streams: as many as the pass had encoders, each restating
    // its state at its start
    var parts = rec[0].encCount;
    if parts > n { parts = n; }
    let per = (n + parts - 1) / parts;
    rec[0].sorted = so[0].used;
    rec[0].sortedCount = 0;
    var at = 0;
    while at < n {
        let end = at + per > n ? n : at + per;
        let out = ref so[0].stream();
        rec[0].sortedCount += 1;
        var u32 pipe = 0;
        var u32 bind = 0;
        var sc = mem.null<u32>();
        var vp = mem.null<u32>();
        var bc = mem.null<u32>();
        for j in 0..nslots { cur[j] = mem.null<u32>(); }
        for k in 0..VB_SLOTS { vcur[k] = mem.null<u32>(); }
        // a query counts the draws recorded in it: begun again (and
        // summed) wherever they land
        var u32 query = 0;
        var j = at;
        while j < end {
            let d = mem.offset(so[0].draws, int(so[0].order[j]));
            if d[0].pipe != pipe {
                put2(out, OP_PIPELINE, d[0].pipe);
                pipe = d[0].pipe;
            }
            // the buffers set in place of the bindings': restating the
            // bindings drops any the draw did not have
            let vst = d[0].vb >= 0 ? mem.offset(so[0].vbs, d[0].vb * VB_SLOTS) : mem.null<*u32>();
            var drop = false;
            for k in 0..VB_SLOTS {
                let want = mem.isNull(vst) ? mem.null<u32>() : vst[k];
                if mem.isNull(want) && !mem.isNull(vcur[k]) { drop = true; }
            }
            if d[0].bind != 0 && (d[0].bind != bind || drop) {
                put2(out, OP_BINDINGS, d[0].bind);
                bind = d[0].bind;
                for k in 0..VB_SLOTS { vcur[k] = mem.null<u32>(); }
            }
            if !mem.isNull(vst) {
                for k in 0..VB_SLOTS {
                    if !mem.isNull(vst[k]) && vst[k] != vcur[k] {
                        putWords(out, vst[k], 3);
                        vcur[k] = vst[k];
                    }
                }
            }
            if d[0].unif >= 0 {
                let st = mem.offset(so[0].unif, d[0].unif * nslots);
                for slot in 0..nslots {
                    let u = st[slot];
                    if !mem.isNull(u) && u != cur[slot] {
                        let size = int(u[1]);
                        putWords(out, u, 2 + (size + 3) / 4);
                        out[0].uniformBytes += (size + 255) & -256;
                        cur[slot] = u;
                    }
                }
            }
            if d[0].scissor != sc {
                if mem.isNull(d[0].scissor) { putRect(out, OP_SCISSOR, 0, 0, 1 << 30, 1 << 30); } else { putWords(out, d[0].scissor, 5); }
                sc = d[0].scissor;
            }
            if d[0].viewport != vp {
                if mem.isNull(d[0].viewport) { putRect(out, OP_VIEWPORT, 0, 0, rec[0].width, rec[0].height); } else { putWords(out, d[0].viewport, 5); }
                vp = d[0].viewport;
            }
            if d[0].blendConst != bc {
                if mem.isNull(d[0].blendConst) {
                    ensureWords(out, 5);
                    let p = mem.offset(out[0].words, out[0].len);
                    p[0] = u32.wrap(OP_BLEND_CONSTANT);
                    p[1] = 0;
                    p[2] = 0;
                    p[3] = 0;
                    p[4] = 0;
                    out[0].len += 5;
                } else {
                    putWords(out, d[0].blendConst, 5);
                }
                bc = d[0].blendConst;
            }
            if d[0].query != query {
                if query != 0 {
                    ensureWords(out, 1);
                    out[0].words[out[0].len] = u32.wrap(OP_END_QUERY);
                    out[0].len += 1;
                }
                if d[0].query != 0 { put2(out, OP_BEGIN_QUERY, d[0].query); }
                query = d[0].query;
            }
            putWords(out, d[0].draw, opWords(d[0].draw, 0));
            out[0].draws += 1;
            j += 1;
        }
        if query != 0 {
            ensureWords(out, 1);
            out[0].words[out[0].len] = u32.wrap(OP_END_QUERY);
            out[0].len += 1;
        }
        at = end;
    }
}

// radixSort orders the indices in order (0..n-1 on entry) by their keys,
// keeping equal keys in index order: an LSD radix sort on 16-bit digits
// (counts has room for 65536), skipping the digits in which no key
// differs (varying has the bits that do), or an insertion sort when there
// are few.
fn radixSort(*u64 keys, *u32 order, *u32 tmp, *u32 counts, int n, u64 varying) unsafe {
    if n < 2 { return; }
    if n <= 64 {
        var i = 1;
        while i < n {
            let x = order[i];
            let kx = keys[int(x)];
            var j = i;
            while j > 0 && keys[int(order[j - 1])] > kx {
                order[j] = order[j - 1];
                j -= 1;
            }
            order[j] = x;
            i += 1;
        }
        return;
    }
    var src = order;
    var dst = tmp;
    var shift = 0;
    while shift < 64 {
        if ((varying >> u64(shift)) & 65535) == 0 {
            shift += 16;
            continue;
        }
        var k = 0;
        while k < 65536 {
            counts[k] = 0;
            k += 1;
        }
        var i = 0;
        while i < n {
            let dg = int((keys[int(src[i])] >> u64(shift)) & 65535);
            counts[dg] += 1;
            i += 1;
        }
        let first = int((keys[int(src[0])] >> u64(shift)) & 65535);
        if int(counts[first]) != n {
            var u32 sum = 0;
            k = 0;
            while k < 65536 {
                let c = counts[k];
                counts[k] = sum;
                sum += c;
                k += 1;
            }
            i = 0;
            while i < n {
                let x = src[i];
                let dg = int((keys[int(x)] >> u64(shift)) & 65535);
                dst[int(counts[dg])] = x;
                counts[dg] += 1;
                i += 1;
            }
            let t = src;
            src = dst;
            dst = t;
        }
        shift += 16;
    }
    if src != order { mem.copy(mem.cast<u8>(order), mem.cast<u8>(src), n * 4); }
}
