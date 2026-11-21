// Rows of cells and the scrollback ring.
//
// A row is a Line: a handle to one heap block holding a small header and
// the row's cells, contiguous. Copying a Line shares the block and counts
// it; the first write to a shared block copies it first. So copying a whole
// Screen (to diff against it later) costs a count per row, and rows that
// did not change since are recognised by their address.

// cell flags: the style bits, then the layout bits
const F_BOLD = 1;
const F_DIM = 2;
const F_ITALIC = 4;
const F_UNDERLINE = 8;
const F_BLINK = 16;
const F_INVERSE = 32;
const F_INVISIBLE = 64;
const F_STRIKE = 128;
const F_STYLE = 255;
const F_WIDE = 256;        // the left half of a 2-column character
const F_WIDE_CONT = 512;   // the right half: no character of its own
const F_EXT = 1024;        // combining marks follow the character: ext is their index

// colors: kind in the top byte, value in the low 24 bits
const C_DEFAULT = 0;
const C_IDX = 0x1000000;
const C_RGB = 0x2000000;
const C_KIND = 0xFF000000;

// RawCell is a cell as stored: 16 bytes. ch is 0 for an empty cell.
struct RawCell {
    u32 ch;
    u32 fg;
    u32 bg;
    u16 flags;
    u16 ext;
}

// LineBox heads a row's block; width cells follow it at lineHdr().
struct LineBox {
    int rc;
    int width;
    bool wrapped;      // the text goes on in the next row (autowrap broke it here)
    List<str> ext;     // combining marks of the cells flagged F_EXT
}

fn lineHdr() : int { (mem.size<LineBox>() + 15) / 16 * 16 }

fn cellsOf(*LineBox b) : *RawCell unsafe { mem.cast<RawCell>(mem.offset(mem.cast<u8>(b), lineHdr())) }

// fillBlank empties cells [a, b) with background bg.
fn fillBlank(*RawCell c, int a, int b, u32 bg) unsafe {
    if b <= a { return; }
    if bg == 0 {
        memset(mem.cast<u8>(mem.offset(c, a)), 0, (b - a) * 16);
        return;
    }
    var i = a;
    while i < b {
        c[i] = RawCell { ch: 0, fg: 0, bg: bg, flags: 0, ext: 0 };
        i += 1;
    }
}

fn newBox(int width, u32 bg) : *LineBox unsafe {
    let b = mem.cast<LineBox>(mem.alloc<u8>(lineHdr() + (width > 0 ? width : 1) * 16));
    mem.write(b, 0, LineBox { rc: 1, width: width, wrapped: false, ext: List<str>() });
    fillBlank(cellsOf(b), 0, width, bg);
    b
}

// copyBox copies a row into a new block of the given width, cutting it or
// filling it out with empty cells.
fn copyBox(*LineBox src, int width) : *LineBox unsafe {
    let b = newBox(width, 0);
    let n = src[0].width < width ? src[0].width : width;
    mem.copy(cellsOf(b), cellsOf(src), n);
    b[0].wrapped = src[0].wrapped;
    if src[0].ext.len() > 0 { b[0].ext = src[0].ext.clone(); }
    if width < src[0].width && width > 0 {
        // a wide character cut in half at the new edge
        let c = cellsOf(b);
        if (c[width - 1].flags & u16(F_WIDE)) != 0 { fillBlank(c, width - 1, width, c[width - 1].bg); }
    }
    b
}

fn releaseBox(*LineBox b) unsafe {
    if rcAdd(mem.cast<int>(b), -1) == 1 {
        mem.drop(b, 0);
        mem.free(b);
    }
}

// Line is a row: a counted, copy-on-write handle to its block.
struct Line {
    priv *LineBox p;
}

impl Line {
    fn new(int width, u32 bg) : Line unsafe { Line { p: newBox(width, bg) } }

    fn box(view self) : *LineBox { self.p }

    // mutBox is the block, made this Line's own first if it is shared.
    fn mutBox(ref self) : *LineBox unsafe {
        if self.p[0].rc != 1 {
            let n = copyBox(self.p, self.p[0].width);
            releaseBox(self.p);
            self.p = n;
        }
        self.p
    }

    // reuse turns the row into an empty one of the given width, keeping its
    // block when nothing else holds it.
    fn reuse(ref self, int width, u32 bg) unsafe {
        if self.p[0].rc != 1 || self.p[0].width != width {
            releaseBox(self.p);
            self.p = newBox(width, bg);
            return;
        }
        fillBlank(cellsOf(self.p), 0, width, bg);
        self.p[0].wrapped = false;
        if self.p[0].ext.len() > 0 { ref self.p[0].ext.clear(); }
    }

    // resize changes the row's width, keeping the cells that still fit.
    fn resize(ref self, int width) unsafe {
        if self.p[0].width == width { return; }
        let n = copyBox(self.p, width);
        releaseBox(self.p);
        self.p = n;
    }

    fn clone(view self) : Line unsafe {
        rcAdd(mem.cast<int>(self.p), 1);
        Line { p: self.p }
    }

    fn drop(ref self) unsafe { releaseBox(self.p); }
}

// sameCells reports whether two rows show the same thing (the wrap flag
// aside): the same cells and the same combining marks.
fn sameCells(*LineBox a, *LineBox b) : bool unsafe {
    if a == b { return true; }
    let w = a[0].width;
    if w != b[0].width { return false; }
    let ca = cellsOf(a);
    let cb = cellsOf(b);
    if memcmp(mem.cast<u8>(ca), mem.cast<u8>(cb), w * 16) != 0 {
        if a[0].ext.len() == 0 && b[0].ext.len() == 0 { return false; }
        // the same marks may sit at other indexes
        var i = 0;
        while i < w {
            if !sameCell(a, ca[i], b, cb[i]) { return false; }
            i += 1;
        }
        return true;
    }
    if a[0].ext.len() == 0 && b[0].ext.len() == 0 { return true; }
    var i = 0;
    while i < w {
        if (ca[i].flags & u16(F_EXT)) != 0 && a[0].ext[int(ca[i].ext)] != b[0].ext[int(cb[i].ext)] { return false; }
        i += 1;
    }
    true
}

// sameCell compares one cell of row a with one of row b.
fn sameCell(*LineBox a, RawCell x, *LineBox b, RawCell y) : bool unsafe {
    if x.ch != y.ch || x.fg != y.fg || x.bg != y.bg || x.flags != y.flags { return false; }
    if (x.flags & u16(F_EXT)) == 0 { return true; }
    a[0].ext[int(x.ext)] == b[0].ext[int(y.ext)]
}

// ---------------------------------------------------------------- scrollback

// The scrollback is a ring of rows in chunks of CHUNK. A copy of the
// Screen shares the ring, and the first row pushed after that copies only
// the ring's chunk list and the chunk being written, so taking a copy of a
// screen with a long scrollback stays cheap.
const CHUNK = 64;

struct ChunkBox {
    int rc;
    List<Line> lines;   // up to CHUNK; positions past the live rows hold old ones to reuse
}

struct Chunk {
    priv *ChunkBox p;
}

impl Chunk {
    fn new() : Chunk unsafe {
        let b = mem.alloc<ChunkBox>(1);
        mem.write(b, 0, ChunkBox { rc: 1, lines: List<Line>.withCapacity(CHUNK) });
        Chunk { p: b }
    }

    // own is the chunk's block, made this handle's own first if shared.
    fn own(ref self) : *ChunkBox unsafe {
        if self.p[0].rc != 1 {
            let b = mem.alloc<ChunkBox>(1);
            mem.write(b, 0, ChunkBox { rc: 1, lines: self.p[0].lines.clone() });
            releaseChunk(self.p);
            self.p = b;
        }
        self.p
    }

    fn clone(view self) : Chunk unsafe {
        rcAdd(mem.cast<int>(self.p), 1);
        Chunk { p: self.p }
    }

    fn drop(ref self) unsafe { releaseChunk(self.p); }
}

fn releaseChunk(*ChunkBox b) unsafe {
    if rcAdd(mem.cast<int>(b), -1) == 1 {
        mem.drop(b, 0);
        mem.free(b);
    }
}

// RingBox holds the scrollback: count rows from position head on, oldest
// first, in a ring of cap positions (whole chunks, at least limit).
struct RingBox {
    int rc;
    int head;
    int count;
    int limit;
    int cap;
    List<Chunk> chunks;
}

fn newRingBox(int limit) : *RingBox unsafe {
    let lim = limit < 0 ? 0 : limit;
    let b = mem.alloc<RingBox>(1);
    mem.write(b, 0, RingBox { rc: 1, head: 0, count: 0, limit: lim, cap: (lim + CHUNK - 1) / CHUNK * CHUNK, chunks: List<Chunk>() });
    b
}

fn releaseRing(*RingBox b) unsafe {
    if rcAdd(mem.cast<int>(b), -1) == 1 {
        mem.drop(b, 0);
        mem.free(b);
    }
}

// Ring is the scrollback, shared between copies of a Screen until one of
// them changes it.
struct Ring {
    priv *RingBox p;
}

impl Ring {
    fn new(int limit) : Ring unsafe { Ring { p: newRingBox(limit) } }

    fn len(view self) : int unsafe { self.p[0].count }
    fn limit(view self) : int unsafe { self.p[0].limit }

    // at is row i, 0 the oldest.
    fn at(view self, int i) : *LineBox unsafe {
        let r = self.p;
        core.checkIndex(i, r[0].count);
        var pos = r[0].head + i;
        if pos >= r[0].cap { pos -= r[0].cap; }
        r[0].chunks[pos / CHUNK].p[0].lines[pos % CHUNK].p
    }

    priv fn own(ref self) unsafe {
        let r = self.p;
        if r[0].rc == 1 { return; }
        let b = mem.alloc<RingBox>(1);
        mem.write(b, 0, RingBox { rc: 1, head: r[0].head, count: r[0].count, limit: r[0].limit, cap: r[0].cap, chunks: r[0].chunks.clone() });
        releaseRing(r);
        self.p = b;
    }

    // push adds a row as the newest and returns an empty row of the given
    // width for the screen: one that left the ring earlier when nothing
    // else holds it, so scrolling a full ring allocates nothing.
    fn push(ref self, Line l, int width, u32 bg) : Line unsafe {
        ref self.own();
        let r = self.p;
        if r[0].limit == 0 {
            var same = mem.take(l);
            ref same.reuse(width, bg);
            return same;
        }
        var pos = r[0].head + r[0].count;
        if pos >= r[0].cap { pos -= r[0].cap; }
        let ci = pos / CHUNK;
        if ci == r[0].chunks.len() { ref r[0].chunks.push(Chunk.new()); }
        let cb = ref r[0].chunks.slot(ci)[0].own();
        if r[0].count == r[0].limit {
            r[0].head += 1;
            if r[0].head == r[0].cap { r[0].head = 0; }
        } else {
            r[0].count += 1;
        }
        let si = pos % CHUNK;
        if si < cb[0].lines.len() {
            let slot = cb[0].lines.slot(si);
            var old = mem.read(slot, 0);
            mem.write(slot, 0, mem.take(l));
            ref old.reuse(width, bg);
            return old;
        }
        ref cb[0].lines.push(mem.take(l));
        Line.new(width, bg)
    }

    // setLimit keeps at most limit rows, dropping the oldest.
    fn setLimit(ref self, int limit) unsafe {
        let old = self.p;
        let n = old[0].count;
        let b = newRingBox(limit);
        var keep = n < b[0].limit ? n : b[0].limit;
        var ring = Ring { p: b };
        for i in n - keep..n {
            let lb = self.at(i);
            rcAdd(mem.cast<int>(lb), 1);
            let spare = ref ring.push(Line { p: lb }, 1, 0);
        }
        swap(ref self.p, ref ring.p);
    }

    fn clear(ref self) unsafe {
        let b = newRingBox(self.p[0].limit);
        releaseRing(self.p);
        self.p = b;
    }

    fn clone(view self) : Ring unsafe {
        rcAdd(mem.cast<int>(self.p), 1);
        Ring { p: self.p }
    }

    fn drop(ref self) unsafe { releaseRing(self.p); }
}
