// rt: the runtime linked into every program the self-hosted compiler
// builds. It is Bismuth source compiled by that compiler alone: it runs on
// Linux system calls with no C library, and uses intrinsics only the
// runtime module may call (__load, __load8, __store, __store8, __syscall,
// __global, __bits). Every value is an 8-byte int here; strings are
// written between backticks because the source sits in a raw string.
//
// Layouts: a str points to [len: 8 bytes][bytes][0]; a List or StrBuf
// points to [data][len][cap]; a struct points to its fields, 8 bytes each.
// Globals: 0 heap cursor, 1 heap end, 2 argc, 3 argv, 8 + k the free
// list of blocks of 2^k bytes.
//
// Memory comes in power-of-two blocks of at least 16 bytes. free(p, n)
// returns a block to its size's free list (its first word links the
// list); alloc takes from there first, else carves a new block from 64 MB
// chunks mapped with mmap. Blocks are not zeroed: every caller writes what
// it reads. Strings are never freed:
// they are shared freely, without counts.

const SOURCE = r"
fn sizeClass(int n) : int {
    var k = 4;
    while (1 << k) < n { k += 1; }
    k
}

fn alloc(int n) : int {
    let k = sizeClass(n);
    let sz = 1 << k;
    let list = __global(8) + k * 8;
    let p = __load(list);
    if p != 0 {
        __store(list, __load(p));
        return p;
    }
    var cur = __load(__global(0));
    if cur + sz > __load(__global(1)) {
        var chunk = 67108864;
        if sz > chunk { chunk = sz; }
        cur = __syscall(9, 0, chunk, 3, 34, -1, 0);
        if cur < 0 && cur > -4096 {
            eprint(`out of memory`);
            exit(2);
        }
        __store(__global(1), cur + chunk);
    }
    __store(__global(0), cur + sz);
    cur
}

fn free(int p, int n) {
    if p == 0 { return; }
    let list = __global(8) + sizeClass(n) * 8;
    __store(p, __load(list));
    __store(list, p);
}

fn init(int sp) {
    __store(__global(2), __load(sp));
    __store(__global(3), sp + 8);
}

fn exit(int code) {
    __syscall(231, code);
}

fn copyBytes(int dst, int src, int n) {
    var i = 0;
    while i + 8 <= n {
        __store(dst + i, __load(src + i));
        i += 8;
    }
    while i < n {
        __store8(dst + i, __load8(src + i));
        i += 1;
    }
}

fn listNew() : int {
    let l = alloc(24);
    __store(l, 0);
    __store(l + 8, 0);
    __store(l + 16, 0);
    l
}

fn sbNew() : int { listNew() }

fn listWithCap(int n, int esize) : int {
    let l = listNew();
    if n > 0 {
        __store(l, alloc(n * esize));
        __store(l + 16, n);
    }
    l
}

fn grow(int l, int esize, int need) {
    var c = __load(l + 16) * 2;
    if c < 8 { c = 8; }
    if c < need { c = need; }
    let nd = alloc(c * esize);
    copyBytes(nd, __load(l), __load(l + 8) * esize);
    free(__load(l), __load(l + 16) * esize);
    __store(l, nd);
    __store(l + 16, c);
}

fn push8(int l, int v) {
    let n = __load(l + 8);
    if n == __load(l + 16) { grow(l, 8, n + 1); }
    __store(__load(l) + n * 8, v);
    __store(l + 8, n + 1);
}

fn push1(int l, int v) {
    let n = __load(l + 8);
    if n == __load(l + 16) { grow(l, 1, n + 1); }
    __store8(__load(l) + n, v);
    __store(l + 8, n + 1);
}

fn listCloneFlat(int l, int esize) : int {
    let r = listNew();
    let n = __load(l + 8);
    if n > 0 {
        let d = alloc(n * esize);
        copyBytes(d, __load(l), n * esize);
        __store(r, d);
        __store(r + 8, n);
        __store(r + 16, n);
    }
    r
}

fn truncate(int l, int n) {
    if n < 0 { panicIndex(n, __load(l + 8)); }
    if n < __load(l + 8) { __store(l + 8, n); }
}

fn newStr(int n) : int {
    let s = alloc(n + 9);
    __store(s, n);
    __store8(s + 8 + n, 0);
    s
}

fn strSub(int s, int a, int b) : int {
    let n = __load(s);
    if a < 0 || b > n || a > b {
        var sb = sbNew();
        sbWrite(sb, `slice [`);
        sbWriteInt(sb, a);
        sbWrite(sb, `, `);
        sbWriteInt(sb, b);
        sbWrite(sb, `) out of range for length `);
        sbWriteInt(sb, n);
        panic(sbStr(sb));
    }
    let r = newStr(b - a);
    copyBytes(r + 8, s + 8 + a, b - a);
    r
}

fn strEq(int a, int b) : int {
    if a == b { return 1; }
    let n = __load(a);
    if n != __load(b) { return 0; }
    var i = 0;
    while i + 8 <= n {
        if __load(a + 8 + i) != __load(b + 8 + i) { return 0; }
        i += 8;
    }
    while i < n {
        if __load8(a + 8 + i) != __load8(b + 8 + i) { return 0; }
        i += 1;
    }
    1
}

fn reserve(int sb, int extra) {
    let need = __load(sb + 8) + extra;
    if need > __load(sb + 16) { grow(sb, 1, need); }
}

fn sbWrite(int sb, int s) {
    let n = __load(s);
    reserve(sb, n);
    let len = __load(sb + 8);
    copyBytes(__load(sb) + len, s + 8, n);
    __store(sb + 8, len + n);
}

// intLen is the number of characters v prints as.
fn intLen(int v) : int {
    var n = 1;
    var t = v;
    if t < 0 {
        n = 2;
        if t <= -10 { t = t / 10; n = 3; }
        t = -t;
    }
    while t >= 10 {
        t = t / 10;
        n += 1;
    }
    n
}

// writeInt writes v's len characters at p.
fn writeInt(int p, int v, int len) {
    if v < 0 { __store8(p, 45); }
    var q = p + len - 1;
    var x = v;
    if x < 0 {
        // the last digit first, so -x cannot overflow
        var d = x % 10;
        __store8(q, 48 - d);
        q -= 1;
        x = -(x / 10);
        if x == 0 { return; }
    }
    while true {
        __store8(q, 48 + x % 10);
        x = x / 10;
        if x == 0 { return; }
        q -= 1;
    }
}

fn sbWriteInt(int sb, int v) {
    let n = intLen(v);
    reserve(sb, n);
    let len = __load(sb + 8);
    writeInt(__load(sb) + len, v, n);
    __store(sb + 8, len + n);
}

fn boolStr(int v) : int {
    if v != 0 { return __bits(`true`); }
    __bits(`false`)
}

fn sbWriteBool(int sb, int v) {
    if v != 0 { sbWrite(sb, `true`); } else { sbWrite(sb, `false`); }
}

fn sbFree(int sb) {
    free(__load(sb), __load(sb + 16));
    free(sb, 24);
}

fn sbStr(int sb) : int {
    let n = __load(sb + 8);
    let r = newStr(n);
    copyBytes(r + 8, __load(sb), n);
    r
}

fn writeAll(int fd, int p, int n) : int {
    var off = 0;
    while off < n {
        let w = __syscall(1, fd, p + off, n - off);
        if w <= 0 { return -1; }
        off += w;
    }
    0
}

fn print(int s) {
    let sb = sbNew();
    sbWrite(sb, s);
    push1(sb, 10);
    writeAll(1, __load(sb), __load(sb + 8));
    sbFree(sb);
}

fn eprint(int s) {
    let sb = sbNew();
    sbWrite(sb, s);
    push1(sb, 10);
    writeAll(2, __load(sb), __load(sb + 8));
    sbFree(sb);
}

fn panic(int msg) {
    let sb = sbNew();
    sbWrite(sb, `panic: `);
    sbWrite(sb, msg);
    eprint(sbStr(sb));
    exit(2);
}

fn panicIndex(int i, int n) {
    let sb = sbNew();
    sbWrite(sb, `index `);
    sbWriteInt(sb, i);
    sbWrite(sb, ` out of range for length `);
    sbWriteInt(sb, n);
    panic(sbStr(sb));
}

fn panicConv(int v) {
    let sb = sbNew();
    sbWriteInt(sb, v);
    sbWrite(sb, ` does not fit in u8`);
    panic(sbStr(sb));
}

fn matchFail() {
    panic(`no match arm matched`);
}

fn cstrLen(int p) : int {
    var n = 0;
    while __load8(p + n) != 0 { n += 1; }
    n
}

fn args() : int {
    let argc = __load(__global(2));
    let argv = __load(__global(3));
    let l = listNew();
    var i = 0;
    while i < argc {
        let p = __load(argv + i * 8);
        let n = cstrLen(p);
        let s = newStr(n);
        copyBytes(s + 8, p, n);
        push8(l, s);
        i += 1;
    }
    l
}

fn readText(int path) : int {
    let fd = __syscall(2, path + 8, 0, 0);
    if fd < 0 { return 0; }
    let sb = sbNew();
    reserve(sb, 65536);
    while true {
        let len = __load(sb + 8);
        if __load(sb + 16) - len < 4096 { reserve(sb, __load(sb + 16)); }
        let room = __load(sb + 16) - __load(sb + 8);
        let r = __syscall(0, fd, __load(sb) + __load(sb + 8), room);
        if r < 0 {
            __syscall(3, fd);
            return 0;
        }
        if r == 0 { break; }
        __store(sb + 8, __load(sb + 8) + r);
    }
    __syscall(3, fd);
    let text = sbStr(sb);
    sbFree(sb);
    text
}

fn writeBytes(int path, int data) : int {
    let fd = __syscall(2, path + 8, 577, 420);
    if fd < 0 { return -1; }
    let r = writeAll(fd, __load(data), __load(data + 8));
    __syscall(3, fd);
    r
}

fn setExecutable(int path) : int {
    if __syscall(90, path + 8, 493) < 0 { return -1; }
    0
}

fn exists(int path) : int {
    if __syscall(21, path + 8, 0) == 0 { return 1; }
    0
}
";
