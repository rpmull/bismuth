// The runtime of a program that has the chip to itself: started by the
// bootloader, with a heap in the memory the program leaves, and the
// chip's serial port, and its USB port where it has one, for output.

// __bi_start is the first Bismuth code: the linker's memory map m has the
// end of the main stack, .bss, and the heap's two parts.
@cname("__bi_start") export c fn espStart(*u32 m) unsafe {
    let c = espCells();
    c[10] = int(m[7]);
    c[11] = int(m[0]);
    socInit();
    regionAdd(m[3], m[4]);
    regionAdd(m[5], m[6]);
}

fn sysInit() unsafe {
    let st = rtState();
    st[0] = 0;
    st[1] = 0;
}

fn errnoPtr() : *i32 unsafe { mem.cast<i32>(mem.addr(espCells()[1])) }

fn espEnter() : u32 unsafe { espIrqSave() }
fn espLeave(u32 s) unsafe { espIrqRestore(s); }

// ---------------------------------------------------------------- files

fn write(i32 fd, *u8 buf, int n) : int unsafe {
    for i in 0..n {
        if buf[i] == 10 && SOC_QEMU == 0 { socPut(13); }
        socPut(buf[i]);
    }
    socFlush();
    n
}

// read gives the console's bytes: it waits for the first.
fn read(i32 fd, *u8 buf, int n) : int unsafe {
    if n <= 0 { return 0; }
    var k = 0;
    while k < n {
        let c = socTake();
        if c < 0 {
            if k > 0 { return k; }
            if inTask() { sleep(5.ms); } else { espRound(5000000); }
            continue;
        }
        buf[k] = u8.wrap(c);
        k += 1;
    }
    k
}

fn isatty(i32 fd) : i32 { 1 }

@cname("getenv") export c fn espGetenv(*u8 name) : *u8 { mem.null<u8>() }

@cname("exit") export c fn espExit(i32 code) : never unsafe { socExit(code); }
@cname("abort") export c fn espAbort() : never unsafe { socExit(134); }

// ---------------------------------------------------------------- traps

// __bi_trap has the cause of an exception or interrupt and the registers
// it came between (compiler/mesp/rt.bi). std.esp's hook takes interrupts;
// the rest ends the program.
type EspTrapHook = extern c fn(u32, *u32) : i32;

@cname("__bi_trap") export c fn espTrap(u32 cause, *u32 regs) unsafe {
    if espEmulate(cause, regs) { return; }
    let h = espCells()[6];
    if h != 0 {
        if core.bitcast<EspTrapHook>(core.bitcast<*u8>(h))(cause, regs) != 0 { return; }
    }
    espDump(cause, regs);
    abort();
}

// espStackEnd tells of a main stack that ran out, sp being where it was.
fn espStackEnd(u32 sp) unsafe {
    let c = espCells();
    if int(sp) < c[10] + 64 && int(sp) > c[10] - 65536 { espSay("\nthe main stack ran out: it has {c[11] - c[10]} bytes (bic build --stack)"); }
}

// text without the heap, which may be what broke
fn espSay(view str s) unsafe { write(2, core.strData(s), core.strLen(s)); }

fn espHex(u32 v) unsafe {
    var [9]u8 b;
    for i in 0..8 {
        let d = u8.wrap((v >> u32.wrap(28 - 4 * i)) & 15);
        b[i] = d < 10 ? d + 48 : d + 87;
    }
    write(2, mem.addr(b[0]), 8);
}

fn espDumpRegs(*u32 regs, int n) unsafe {
    for i in 0..n {
        if i % 4 == 0 { espSay("\n "); }
        espSay(" ");
        espHex(regs[i]);
    }
    espSay("\n");
}

// ---------------------------------------------------------------- C strings

@cname("memcmp") export c fn espMemcmp(*u8 a, *u8 b, int n0) : i32 unsafe {
    let n = u32.wrap(n0);
    var u32 i = 0;
    while i < n {
        let x = i32(a[i]);
        let y = i32(b[i]);
        if x != y { return x - y; }
        i += 1;
    }
    0
}

@cname("memchr") export c fn espMemchr(*u8 s, i32 c, int n0) : *u8 unsafe {
    let n = u32.wrap(n0);
    let b = u8.wrap(c);
    var u32 i = 0;
    while i < n {
        if s[i] == b { return mem.offset(s, int(i)); }
        i += 1;
    }
    mem.null<u8>()
}

@cname("strlen") export c fn espStrlen(*u8 s) : int unsafe {
    var u32 i = 0;
    while s[i] != 0 { i += 1; }
    int(i)
}

@cname("strerror") export c fn espStrerror(i32 e) : *u8 { (e == 38 ? "an ESP32 has no file system but an ESP-IDF project's" : "I/O error").cstr() }

// ---------------------------------------------------------------- heap

// The heap is good for hundreds of kilobytes: a block has 8 bytes before
// it, its size and the size of the block before it in memory, and free
// neighbours are joined at once. Free blocks are on lists by size, four to
// each power of two, and a map of 128 bits says which lists have any.
//
// A header: [0] the block's size with it, a multiple of 8; bit 0 set while
// it is in use. [1] the size of the block before, 0 at a region's start. A
// free block's next and previous on its list are at [2] and [3].
struct EspHeap {
    [4]u32 map;
    [128]u32 list;
    u32 total;
    u32 used;
    u32 high;
}

fn espHeap() : *EspHeap unsafe { core.static<EspHeap>("rt.espheap") }
fn espBlock(u32 a) : *u32 unsafe { core.bitcast<*u32>(int(a)) }

// binOf is the list a free block of n bytes is on.
fn binOf(u32 n) : u32 {
    if n < 64 { return n >> 3; }
    let l = 31 - u32.wrap(core.clz(n));
    (l - 4) * 4 + ((n >> (l - 2)) & 3)
}

fn binPut(*EspHeap h, u32 a, u32 n) unsafe {
    let b = binOf(n);
    let p = espBlock(a);
    let head = h[0].list[b];
    p[2] = head;
    p[3] = 0;
    if head != 0 { espBlock(head)[3] = a; }
    h[0].list[b] = a;
    h[0].map[b >> 5] = h[0].map[b >> 5] | (u32(1) << (b & 31));
}

fn binTake(*EspHeap h, u32 a) unsafe {
    let p = espBlock(a);
    let b = binOf(p[0]);
    if p[2] != 0 { espBlock(p[2])[3] = p[3]; }
    if p[3] != 0 { espBlock(p[3])[2] = p[2]; } else {
        h[0].list[b] = p[2];
        if p[2] == 0 { h[0].map[b >> 5] = h[0].map[b >> 5] & ~(u32(1) << (b & 31)); }
    }
}

// regionAdd gives the memory from a to end to the heap.
fn regionAdd(u32 a0, u32 end0) unsafe {
    let a = (a0 + 7) & ~u32(7);
    let end = end0 & ~u32(7);
    if end < a + 64 { return; }
    let h = espHeap();
    let n = end - a - 8;
    let p = espBlock(a);
    p[0] = n;
    p[1] = 0;
    // a block in use at the end: nothing joins past it
    let q = espBlock(a + n);
    q[0] = 9;
    q[1] = n;
    h[0].total += n;
    binPut(h, a, n);
}

// blockFind is a free block of at least n bytes, 0 when there is none.
fn blockFind(*EspHeap h, u32 n) : u32 unsafe {
    let b = binOf(n);
    // its own list may have one that fits
    var a = h[0].list[b];
    while a != 0 {
        if espBlock(a)[0] >= n { return a; }
        a = espBlock(a)[2];
    }
    // any on a longer list does
    let from = b + 1;
    var w = from >> 5;
    var bits = w < 4 ? h[0].map[w] & (u32(0xFFFFFFFF) << (from & 31)) : 0;
    loop {
        if bits != 0 { return h[0].list[w * 32 + u32.wrap(core.ctz(bits))]; }
        w += 1;
        if w >= 4 { return 0; }
        bits = h[0].map[w];
    }
}

// blockTrim cuts the block at a to n bytes, and frees the rest if it is a
// block's worth.
fn blockTrim(*EspHeap h, u32 a, u32 n) unsafe {
    let p = espBlock(a);
    let have = p[0] & ~u32(1);
    if have - n < 32 { return; }
    p[0] = n | 1;
    h[0].used -= have - n;
    blockJoin(h, a + n, have - n, n);
}

// blockJoin frees n bytes at a, joined with the block after when that is
// free; the block before has before bytes.
fn blockJoin(*EspHeap h, u32 a, u32 n0, u32 before) unsafe {
    var n = n0;
    let next = espBlock(a + n);
    if next[0] & 1 == 0 {
        binTake(h, a + n);
        n += next[0];
    }
    let p = espBlock(a);
    p[0] = n;
    p[1] = before;
    espBlock(a + n)[1] = n;
    binPut(h, a, n);
}

@cname("malloc") export c fn espMalloc(int n0) : *u8 unsafe {
    if n0 < 0 || n0 > 0x7FFFFFF0 { return mem.null<u8>(); }
    var n = (u32.wrap(n0) + 15) & ~u32(7);
    if n < 16 { n = 16; }
    let h = espHeap();
    let s = espEnter();
    let a = blockFind(h, n);
    if a == 0 {
        espLeave(s);
        return mem.null<u8>();
    }
    binTake(h, a);
    let p = espBlock(a);
    h[0].used += p[0];
    p[0] = p[0] | 1;
    blockTrim(h, a, n);
    if h[0].used > h[0].high { h[0].high = h[0].used; }
    espLeave(s);
    core.bitcast<*u8>(int(a + 8))
}

@cname("free") export c fn espFree(*u8 q) unsafe {
    if mem.isNull(q) { return; }
    let a0 = u32.wrap(core.bitcast<int>(q)) - 8;
    let p = espBlock(a0);
    let h = espHeap();
    let s = espEnter();
    if p[0] & 1 == 0 || p[0] < 16 {
        espLeave(s);
        espSay("fatal: free of memory that is not in use, or a write before a block\n");
        abort();
    }
    var a = a0;
    var n = p[0] & ~u32(1);
    var before = p[1];
    h[0].used -= n;
    if before != 0 {
        let q0 = espBlock(a - before);
        if q0[0] & 1 == 0 {
            binTake(h, a - before);
            a -= before;
            n += before;
            before = q0[1];
        }
    }
    blockJoin(h, a, n, before);
    espLeave(s);
}

@cname("calloc") export c fn espCalloc(int n, int size) : *u8 unsafe {
    let total = n * size;
    let p = espMalloc(total);
    if !mem.isNull(p) { memset(p, 0, total); }
    p
}

@cname("realloc") export c fn espRealloc(*u8 q, int n0) : *u8 unsafe {
    if mem.isNull(q) { return espMalloc(n0); }
    if n0 < 0 || n0 > 0x7FFFFFF0 { return mem.null<u8>(); }
    let a = u32.wrap(core.bitcast<int>(q)) - 8;
    let p = espBlock(a);
    var n = (u32.wrap(n0) + 15) & ~u32(7);
    if n < 16 { n = 16; }
    let h = espHeap();
    let s = espEnter();
    let have = p[0] & ~u32(1);
    if have < n {
        // the block after, when it is free and enough
        let next = espBlock(a + have);
        if next[0] & 1 == 0 && have + next[0] >= n {
            let more = next[0];
            binTake(h, a + have);
            h[0].used += more;
            p[0] = (have + more) | 1;
            espBlock(a + have + more)[1] = have + more;
        }
    }
    let now = p[0] & ~u32(1);
    if now >= n {
        blockTrim(h, a, n);
        if h[0].used > h[0].high { h[0].high = h[0].used; }
        espLeave(s);
        return q;
    }
    espLeave(s);
    let r = espMalloc(n0);
    if mem.isNull(r) { return r; }
    memcpy(r, q, int(have - 8));
    espFree(q);
    r
}

// what std.esp tells about the heap: bytes in all, in use, the most that
// ever were, and the largest block there is
fn espHeapInfo() : (int, int, int, int) unsafe {
    let h = espHeap();
    var u32 best = 0;
    let s = espEnter();
    var b = 127;
    while b >= 0 && best == 0 {
        var a = h[0].list[b];
        while a != 0 {
            best = max(best, espBlock(a)[0]);
            a = espBlock(a)[2];
        }
        b -= 1;
    }
    espLeave(s);
    (int(h[0].total), int(h[0].used), int(h[0].high), best == 0 ? 0 : int(best) - 8)
}
