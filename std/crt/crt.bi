// std.crt: the C runtime that `bic transpile --lang c` output calls.
//
// C translated faithfully (unsafe code over raw pointers) still calls libc:
// printf, malloc, strcmp, sin. This module is that libc, in Bismuth, with
// the signatures of the headers bic transpile bundles (compiler/mc/include):
// size_t is u64, int is i32, long is i64, char * is *i8, void * is *u8.
//
// Variadic C functions take their variadic arguments as an array of Va
// values and a count (`printf(fmt, args, n)`); va_list is VaList, a cursor
// over that array.

import std.io.fs;

// ---------------------------------------------------------------- varargs

// Va is one variadic argument: an integer, a pointer or a double, as 64 bits.
struct Va {
    u64 bits = 0;
}

fn vaOfI64(i64 v) : Va { Va { bits: core.bitcast<u64>(v) } }
fn vaOfF64(f64 v) : Va { Va { bits: core.bitcast<u64>(v) } }
fn vaOfPtr(*u8 p) : Va { Va { bits: core.bitcast<u64>(p) } }

// VaList is C's va_list: the arguments and the next one to read.
struct VaList {
    *Va args = mem.null<Va>();
    i64 n = 0;
    i64 i = 0;
}

fn vaNext(*VaList ap) : u64 unsafe {
    let i = ap[0].i;
    if i >= ap[0].n { return 0; }
    ap[0].i = i + 1;
    ap[0].args[i].bits
}

fn vaI64(*VaList ap) : i64 unsafe { core.bitcast<i64>(vaNext(ap)) }
fn vaF64(*VaList ap) : f64 unsafe { core.bitcast<f64>(vaNext(ap)) }
fn vaPtr(*VaList ap) : *u8 unsafe { core.bitcast<*u8>(vaNext(ap)) }

fn vaListOf(*Va args, i64 n) : VaList { VaList { args: args, n: n, i: 0 } }

// ---------------------------------------------------------------- process

// args gives C's argc and argv.
fn argc() : i32 unsafe { i32.wrap(core.rtState()[0]) }
fn argv() : **i8 unsafe { core.bitcast<**i8>(core.rtState()[1]) }

fn exit(i32 status) : never unsafe {
    flushAll();
    core.exit(status)
}

fn abort() : never unsafe {
    flushAll();
    core.abort()
}

fn __mc_assert_fail(*i8 expr, *i8 file, i32 line, *i8 func) : never unsafe {
    let msg = "{cstr(file)}:{line}: {cstr(func)}: Assertion `{cstr(expr)}' failed.\n";
    flushAll();
    let _ = core.write(2, msg.cstr(), msg.len());
    core.abort()
}

fn __mc_errno() : *i32 unsafe { core.static<i32>("crt.errno") }

fn getenv(*i8 name) : *i8 unsafe { mem.cast<i8>(core.getenv(mem.cast<u8>(name))) }

fn unreachable() : never { panic("C code reached __builtin_unreachable") }

fn frameAddress() : *u8 unsafe { mem.null<u8>() }

// alloca as a function: memory that lives until the process ends. bic
// c2bi writes core.stackAlloc for a call of alloca (the caller's own stack
// frame, released on return, which no function can hand out); this is
// what is left for C that takes alloca's address.
fn alloca(u64 n) : *u8 unsafe { malloc(n) }

// cstr copies a C string into a str.
fn cstr(*i8 s) : str unsafe {
    if mem.isNull(s) { return "(null)"; }
    let n = strlen(s);
    var b = StrBuf.new();
    var i = 0;
    let p = mem.cast<u8>(s);
    while u64(i) < n {
        ref b.writeByte(p[i]);
        i += 1;
    }
    b.str()
}

// ---------------------------------------------------------------- memory

fn malloc(u64 n) : *u8 unsafe { core.malloc(core.bitcast<int>(n == 0 ? u64(1) : n)) }

fn calloc(u64 n, u64 size) : *u8 unsafe {
    let total = n * size;
    let p = malloc(total);
    if !mem.isNull(p) { let _ = core.memset(p, 0i32, core.bitcast<int>(total)); }
    p
}

fn realloc(*u8 p, u64 n) : *u8 unsafe {
    if mem.isNull(p) { return malloc(n); }
    core.realloc(p, core.bitcast<int>(n == 0 ? u64(1) : n))
}

fn free(*u8 p) unsafe {
    if !mem.isNull(p) { core.free(p); }
}

fn malloc_usable_size(*u8 p) : u64 { 0 }

fn memcpy(*u8 d, *u8 s, u64 n) : *u8 unsafe {
    if n == 0 { return d; }
    core.memcpy(d, s, core.bitcast<int>(n))
}

fn memmove(*u8 d, *u8 s, u64 n) : *u8 unsafe {
    if n == 0 { return d; }
    core.memmove(d, s, core.bitcast<int>(n))
}

fn memset(*u8 d, i32 c, u64 n) : *u8 unsafe {
    if n == 0 { return d; }
    core.memset(d, c, core.bitcast<int>(n))
}

fn memcmp(*u8 a, *u8 b, u64 n) : i32 unsafe {
    if n == 0 { return 0; }
    core.memcmp(a, b, core.bitcast<int>(n))
}

fn memchr(*u8 s, i32 c, u64 n) : *u8 unsafe {
    let want = u8.wrap(c);
    var i = u64(0);
    while i < n {
        if s[i64(i)] == want { return mem.offset(s, i64(i)); }
        i += 1;
    }
    mem.null<u8>()
}

// ---------------------------------------------------------------- strings

fn strlen(*i8 s) : u64 unsafe {
    let p = mem.cast<u8>(s);
    var i = 0;
    while p[i] != 0 { i += 1; }
    u64(i)
}

fn strnlen(*i8 s, u64 n) : u64 unsafe {
    let p = mem.cast<u8>(s);
    var i = u64(0);
    while i < n && p[i64(i)] != 0 { i += 1; }
    i
}

fn strcmp(*i8 a, *i8 b) : i32 unsafe {
    let p = mem.cast<u8>(a);
    let q = mem.cast<u8>(b);
    var i = 0;
    loop {
        let x = p[i];
        let y = q[i];
        if x != y { return i32(x) - i32(y); }
        if x == 0 { return 0; }
        i += 1;
    }
}

fn strncmp(*i8 a, *i8 b, u64 n) : i32 unsafe {
    let p = mem.cast<u8>(a);
    let q = mem.cast<u8>(b);
    var i = 0;
    while u64(i) < n {
        let x = p[i];
        let y = q[i];
        if x != y { return i32(x) - i32(y); }
        if x == 0 { return 0; }
        i += 1;
    }
    0
}

fn strcpy(*i8 d, *i8 s) : *i8 unsafe {
    let n = strlen(s);
    let _ = memcpy(mem.cast<u8>(d), mem.cast<u8>(s), n + 1);
    d
}

fn strncpy(*i8 d, *i8 s, u64 n) : *i8 unsafe {
    let k = strnlen(s, n);
    let _ = memcpy(mem.cast<u8>(d), mem.cast<u8>(s), k);
    if k < n { let _ = memset(mem.offset(mem.cast<u8>(d), i64(k)), 0i32, n - k); }
    d
}

fn strcat(*i8 d, *i8 s) : *i8 unsafe {
    let _ = strcpy(mem.offset(d, i64(strlen(d))), s);
    d
}

fn strncat(*i8 d, *i8 s, u64 n) : *i8 unsafe {
    let dl = strlen(d);
    let k = strnlen(s, n);
    let _ = memcpy(mem.offset(mem.cast<u8>(d), i64(dl)), mem.cast<u8>(s), k);
    mem.offset(d, i64(dl + k))[0] = 0;
    d
}

fn strchr(*i8 s, i32 c) : *i8 unsafe {
    let p = mem.cast<u8>(s);
    let want = u8.wrap(c);
    var i = 0;
    loop {
        if p[i] == want { return mem.offset(s, i); }
        if p[i] == 0 { return mem.null<i8>(); }
        i += 1;
    }
}

fn strrchr(*i8 s, i32 c) : *i8 unsafe {
    let p = mem.cast<u8>(s);
    let want = u8.wrap(c);
    var last = -1;
    var i = 0;
    loop {
        if p[i] == want { last = i; }
        if p[i] == 0 { break; }
        i += 1;
    }
    last < 0 ? mem.null<i8>() : mem.offset(s, last)
}

fn strstr(*i8 h, *i8 n) : *i8 unsafe {
    let nl = strlen(n);
    if nl == 0 { return h; }
    let hl = strlen(h);
    var i = u64(0);
    while i + nl <= hl {
        if memcmp(mem.offset(mem.cast<u8>(h), i64(i)), mem.cast<u8>(n), nl) == 0 { return mem.offset(h, i64(i)); }
        i += 1;
    }
    mem.null<i8>()
}

fn strdup(*i8 s) : *i8 unsafe {
    let n = strlen(s) + 1;
    let p = malloc(n);
    let _ = memcpy(p, mem.cast<u8>(s), n);
    mem.cast<i8>(p)
}

fn strspn(*i8 s, *i8 a) : u64 unsafe {
    var i = 0;
    while mem.cast<u8>(s)[i] != 0 && !mem.isNull(strchr(a, i32(mem.cast<u8>(s)[i]))) { i += 1; }
    u64(i)
}

fn strcspn(*i8 s, *i8 r) : u64 unsafe {
    var i = 0;
    while mem.cast<u8>(s)[i] != 0 && mem.isNull(strchr(r, i32(mem.cast<u8>(s)[i]))) { i += 1; }
    u64(i)
}

fn strerror(i32 e) : *i8 unsafe { mem.cast<i8>(core.strData("error\0")) }

// ---------------------------------------------------------------- ctype

fn isdigit(i32 c) : i32 { c >= 48 && c <= 57 ? 1 : 0 }
fn isupper(i32 c) : i32 { c >= 65 && c <= 90 ? 1 : 0 }
fn islower(i32 c) : i32 { c >= 97 && c <= 122 ? 1 : 0 }
fn isalpha(i32 c) : i32 { isupper(c) | islower(c) }
fn isalnum(i32 c) : i32 { isalpha(c) | isdigit(c) }
fn isspace(i32 c) : i32 { c == 32 || (c >= 9 && c <= 13) ? 1 : 0 }
fn isxdigit(i32 c) : i32 { isdigit(c) != 0 || (c >= 65 && c <= 70) || (c >= 97 && c <= 102) ? 1 : 0 }
fn isprint(i32 c) : i32 { c >= 32 && c < 127 ? 1 : 0 }
fn toupper(i32 c) : i32 { islower(c) != 0 ? c - 32 : c }
fn tolower(i32 c) : i32 { isupper(c) != 0 ? c + 32 : c }

// ---------------------------------------------------------------- numbers from text

fn digitVal(u8 c) : int {
    if c >= 48 && c <= 57 { return int(c) - 48; }
    if c >= 97 && c <= 122 { return int(c) - 87; }
    if c >= 65 && c <= 90 { return int(c) - 55; }
    99
}

// strtoBits parses an integer prefix: its magnitude (saturated), its sign,
// and whether it overflowed.
fn strtoBits(*i8 s0, **i8 end, i32 base0, ref bool neg, ref bool over) : u64 unsafe {
    let s = mem.cast<u8>(s0);
    var i = 0;
    while isspace(i32(s[i])) != 0 { i += 1; }
    neg = false;
    over = false;
    if s[i] == 43 { i += 1; } else if s[i] == 45 { neg = true; i += 1; }
    var base = int(base0);
    if (base == 0 || base == 16) && s[i] == 48 && (s[i + 1] == 120 || s[i + 1] == 88) && digitVal(s[i + 2]) < 16 {
        base = 16;
        i += 2;
    } else if base == 0 {
        base = s[i] == 48 ? 8 : 10;
    }
    let start = i;
    var u64 v = 0;
    loop {
        let d = digitVal(s[i]);
        if d >= base { break; }
        let (hi, lo) = core.mulWide(v, u64(base));
        if hi != 0 { over = true; }
        let nv = lo + u64(d);
        if nv < lo { over = true; }
        v = nv;
        i += 1;
    }
    if !mem.isNull(end) { end[0] = i == start ? s0 : mem.offset(s0, i); }
    over ? u64.max : v
}

fn strtoll(*i8 s, **i8 end, i32 base) : i64 unsafe {
    var neg = false;
    var over = false;
    let v = strtoBits(s, end, base, ref neg, ref over);
    if neg {
        if over || v > u64(9223372036854775808) { return i64.min; }
        return core.bitcast<i64>(0 - v);
    }
    if over || v > u64(i64.max) { return i64.max; }
    i64(v)
}

fn strtol(*i8 s, **i8 end, i32 base) : i64 unsafe { strtoll(s, end, base) }
fn strtoimax(*i8 s, **i8 end, i32 base) : i64 unsafe { strtoll(s, end, base) }

fn strtoull(*i8 s, **i8 end, i32 base) : u64 unsafe {
    var neg = false;
    var over = false;
    let v = strtoBits(s, end, base, ref neg, ref over);
    if over { return u64.max; }
    neg ? 0 - v : v
}

fn strtoul(*i8 s, **i8 end, i32 base) : u64 unsafe { strtoull(s, end, base) }
fn strtoumax(*i8 s, **i8 end, i32 base) : u64 unsafe { strtoull(s, end, base) }

fn atoi(*i8 s) : i32 unsafe { i32.wrap(strtoll(s, mem.null<*i8>(), 10i32)) }
fn atol(*i8 s) : i64 unsafe { strtoll(s, mem.null<*i8>(), 10i32) }

fn matchWord(*u8 s, int i, view str w) : bool unsafe {
    var k = 0;
    while k < w.len() {
        if tolower(i32(s[i + k])) != i32(w.byteAt(k)) { return false; }
        k += 1;
    }
    true
}

// strtod parses a decimal or hexadecimal float, "inf", "infinity" or "nan".
fn strtod(*i8 s0, **i8 end) : f64 unsafe {
    let s = mem.cast<u8>(s0);
    var i = 0;
    while isspace(i32(s[i])) != 0 { i += 1; }
    var neg = false;
    if s[i] == 43 { i += 1; } else if s[i] == 45 { neg = true; i += 1; }
    var f64 v = 0.0;
    var stop = -1;
    if matchWord(s, i, "infinity") {
        v = inf();
        stop = i + 8;
    } else if matchWord(s, i, "inf") {
        v = inf();
        stop = i + 3;
    } else if matchWord(s, i, "nan") {
        v = nan();
        stop = i + 3;
    } else if s[i] == 48 && (s[i + 1] == 120 || s[i + 1] == 88) && (digitVal(s[i + 2]) < 16 || (s[i + 2] == 46 && digitVal(s[i + 3]) < 16)) {
        // hexadecimal: 0x h.h p e
        var j = i + 2;
        var u64 m = 0;
        var e2 = 0;
        var seenDot = false;
        var lost = false;
        loop {
            let c = s[j];
            if c == 46 && !seenDot { seenDot = true; j += 1; continue; }
            let d = digitVal(c);
            if d >= 16 { break; }
            if m >> 60 == 0 {
                m = (m << 4) | u64(d);
                if seenDot { e2 -= 4; }
            } else {
                if d != 0 { lost = true; }
                if !seenDot { e2 += 4; }
            }
            j += 1;
        }
        if lost { m = m | 1; }
        if s[j] == 112 || s[j] == 80 {
            var k = j + 1;
            var eneg = false;
            if s[k] == 43 { k += 1; } else if s[k] == 45 { eneg = true; k += 1; }
            if isdigit(i32(s[k])) != 0 {
                var ev = 0;
                while isdigit(i32(s[k])) != 0 {
                    if ev < 100000 { ev = ev * 10 + int(s[k]) - 48; }
                    k += 1;
                }
                e2 += eneg ? -ev : ev;
                j = k;
            }
        }
        v = ldexp(f64(m), i32.wrap(e2));
        stop = j;
    } else {
        var j = i;
        var digits = 0;
        while isdigit(i32(s[j])) != 0 { j += 1; digits += 1; }
        if s[j] == 46 {
            j += 1;
            while isdigit(i32(s[j])) != 0 { j += 1; digits += 1; }
        }
        if digits > 0 {
            if s[j] == 101 || s[j] == 69 {
                var k = j + 1;
                if s[k] == 43 || s[k] == 45 { k += 1; }
                if isdigit(i32(s[k])) != 0 {
                    while isdigit(i32(s[k])) != 0 { k += 1; }
                    j = k;
                }
            }
            var f64 out = 0.0;
            if core.parseF64(mem.offset(s, i), j - i, ref out) {
                v = out;
            } else {
                v = slowParse(mem.offset(s, i), j - i);
            }
            stop = j;
        }
    }
    if stop < 0 {
        if !mem.isNull(end) { end[0] = s0; }
        return 0.0;
    }
    if !mem.isNull(end) { end[0] = mem.offset(s0, stop); }
    neg ? -v : v
}

// slowParse: a decimal core.parseF64 refused (very long input): through str.
fn slowParse(*u8 p, int n) : f64 unsafe {
    var b = StrBuf.new();
    for i in 0..n { ref b.writeByte(p[i]); }
    b.str().parseFloat().or(0.0)
}

fn atof(*i8 s) : f64 unsafe { strtod(s, mem.null<*i8>()) }

// ---------------------------------------------------------------- integers

fn abs(i32 x) : i32 { x < 0 ? 0 - x : x }
fn labs(i64 x) : i64 { x < 0 ? 0 - x : x }
fn llabs(i64 x) : i64 { x < 0 ? 0 - x : x }

fn clz32(u32 x) : i32 {
    if x == 0 { return 32; }
    var n = 0i32;
    var v = x;
    while v & 0x80000000 == 0 { v = v << 1; n += 1; }
    n
}

fn clz64(u64 x) : i32 {
    if x == 0 { return 64; }
    var n = 0i32;
    var v = x;
    if v >> 32 == 0 { n += 32; v = v << 32; }
    while v & 0x8000000000000000 == 0 { v = v << 1; n += 1; }
    n
}

fn ctz32(u32 x) : i32 {
    if x == 0 { return 32; }
    var n = 0i32;
    var v = x;
    while v & 1 == 0 { v = v >> 1; n += 1; }
    n
}

fn ctz64(u64 x) : i32 {
    if x == 0 { return 64; }
    var n = 0i32;
    var v = x;
    if v & 0xffffffff == 0 { n += 32; v = v >> 32; }
    while v & 1 == 0 { v = v >> 1; n += 1; }
    n
}

fn popcount64(u64 x) : i32 {
    var v = x;
    var n = 0i32;
    while v != 0 { v = v & (v - 1); n += 1; }
    n
}

fn ffs64(u64 x) : i32 { x == 0 ? 0 : ctz64(x) + 1 }

fn bswap16(u16 x) : u16 { (x >> 8) | (x << 8) }
fn bswap32(u32 x) : u32 { (x >> 24) | ((x >> 8) & 0xff00) | ((x << 8) & 0xff0000) | (x << 24) }
fn bswap64(u64 x) : u64 { (u64(bswap32(u32.wrap(x))) << 32) | u64(bswap32(u32.wrap(x >> 32))) }

// ftoi_T: C's conversion of a double to an integer type. C leaves values
// out of range undefined; these saturate (NaN gives 0) instead of panicking.
fn ftoiRange(f64 v, f64 lo, f64 hi) : f64 {
    if v != v { return 0.0; }
    if v <= lo { return lo; }
    if v >= hi { return hi; }
    v
}

fn ftoi_i64(f64 v) : i64 {
    if v != v { return 0; }
    if v >= 9223372036854775807.0 { return i64.max; }
    if v <= -9223372036854775808.0 { return i64.min; }
    i64(v)
}

fn ftoi_u64(f64 v) : u64 {
    if v != v || v <= 0.0 { return v <= -1.0 ? core.bitcast<u64>(ftoi_i64(v)) : 0; }
    if v >= 18446744073709551615.0 { return u64.max; }
    if v >= 9223372036854775808.0 { return u64(ftoi_i64(v - 9223372036854775808.0)) + u64(9223372036854775808); }
    u64(ftoi_i64(v))
}

fn ftoi_i32(f64 v) : i32 { i32(ftoiRange(v, -2147483648.0, 2147483647.0)) }
fn ftoi_u32(f64 v) : u32 { u32.wrap(ftoi_i64(v)) }
fn ftoi_i16(f64 v) : i16 { i16.wrap(ftoi_i64(v)) }
fn ftoi_u16(f64 v) : u16 { u16.wrap(ftoi_i64(v)) }
fn ftoi_i8(f64 v) : i8 { i8.wrap(ftoi_i64(v)) }
fn ftoi_u8(f64 v) : u8 { u8.wrap(ftoi_i64(v)) }

// ---------------------------------------------------------------- random, sorting

fn rand() : i32 unsafe {
    let st = core.static<u64>("crt.rand");
    if st[0] == 0 { st[0] = 1; }
    st[0] = st[0] * 6364136223846793005 + 1442695040888963407;
    i32.wrap(st[0] >> 33)
}

fn srand(u32 seed) unsafe { core.static<u64>("crt.rand")[0] = u64(seed); }

// qsort: a merge sort through a scratch buffer (stable, n log n).
fn qsort(*u8 base, u64 n, u64 size, extern c fn(*u8, *u8) : i32 cmp) unsafe {
    if n < 2 { return; }
    let tmp = malloc(n * size);
    mergeSort(base, tmp, 0, n, size, cmp);
    free(tmp);
}

fn mergeSort(*u8 a, *u8 tmp, u64 lo, u64 hi, u64 size, extern c fn(*u8, *u8) : i32 cmp) unsafe {
    if hi - lo < 2 { return; }
    let mid = lo + (hi - lo) / 2;
    mergeSort(a, tmp, lo, mid, size, cmp);
    mergeSort(a, tmp, mid, hi, size, cmp);
    var i = lo;
    var j = mid;
    var k = lo;
    while i < mid || j < hi {
        var takeLeft = j >= hi;
        if i < mid && j < hi {
            takeLeft = cmp(mem.offset(a, i64(i * size)), mem.offset(a, i64(j * size))) <= 0;
        }
        if takeLeft {
            let _ = memcpy(mem.offset(tmp, i64(k * size)), mem.offset(a, i64(i * size)), size);
            i += 1;
        } else {
            let _ = memcpy(mem.offset(tmp, i64(k * size)), mem.offset(a, i64(j * size)), size);
            j += 1;
        }
        k += 1;
    }
    let _ = memcpy(mem.offset(a, i64(lo * size)), mem.offset(tmp, i64(lo * size)), (hi - lo) * size);
}

// ---------------------------------------------------------------- math

@cname("acos") @link("libm.so.6") extern c fn mAcos(f64 x) : f64;
@cname("asin") @link("libm.so.6") extern c fn mAsin(f64 x) : f64;
@cname("atan") @link("libm.so.6") extern c fn mAtan(f64 x) : f64;
@cname("atan2") @link("libm.so.6") extern c fn mAtan2(f64 y, f64 x) : f64;
@cname("cos") @link("libm.so.6") extern c fn mCos(f64 x) : f64;
@cname("sin") @link("libm.so.6") extern c fn mSin(f64 x) : f64;
@cname("tan") @link("libm.so.6") extern c fn mTan(f64 x) : f64;
@cname("acosh") @link("libm.so.6") extern c fn mAcosh(f64 x) : f64;
@cname("asinh") @link("libm.so.6") extern c fn mAsinh(f64 x) : f64;
@cname("atanh") @link("libm.so.6") extern c fn mAtanh(f64 x) : f64;
@cname("cosh") @link("libm.so.6") extern c fn mCosh(f64 x) : f64;
@cname("sinh") @link("libm.so.6") extern c fn mSinh(f64 x) : f64;
@cname("tanh") @link("libm.so.6") extern c fn mTanh(f64 x) : f64;
@cname("exp") @link("libm.so.6") extern c fn mExp(f64 x) : f64;
@cname("exp2") @link("libm.so.6") extern c fn mExp2(f64 x) : f64;
@cname("expm1") @link("libm.so.6") extern c fn mExpm1(f64 x) : f64;
@cname("log") @link("libm.so.6") extern c fn mLog(f64 x) : f64;
@cname("log10") @link("libm.so.6") extern c fn mLog10(f64 x) : f64;
@cname("log1p") @link("libm.so.6") extern c fn mLog1p(f64 x) : f64;
@cname("log2") @link("libm.so.6") extern c fn mLog2(f64 x) : f64;
@cname("pow") @link("libm.so.6") extern c fn mPow(f64 x, f64 y) : f64;
@cname("cbrt") @link("libm.so.6") extern c fn mCbrt(f64 x) : f64;
@cname("hypot") @link("libm.so.6") extern c fn mHypot(f64 x, f64 y) : f64;
@cname("fmod") @link("libm.so.6") extern c fn mFmod(f64 x, f64 y) : f64;

fn acos(f64 x) : f64 { mAcos(x) }
fn asin(f64 x) : f64 { mAsin(x) }
fn atan(f64 x) : f64 { mAtan(x) }
fn atan2(f64 y, f64 x) : f64 { mAtan2(y, x) }
fn cos(f64 x) : f64 { mCos(x) }
fn sin(f64 x) : f64 { mSin(x) }
fn tan(f64 x) : f64 { mTan(x) }
fn acosh(f64 x) : f64 { mAcosh(x) }
fn asinh(f64 x) : f64 { mAsinh(x) }
fn atanh(f64 x) : f64 { mAtanh(x) }
fn cosh(f64 x) : f64 { mCosh(x) }
fn sinh(f64 x) : f64 { mSinh(x) }
fn tanh(f64 x) : f64 { mTanh(x) }
fn exp(f64 x) : f64 { mExp(x) }
fn exp2(f64 x) : f64 { mExp2(x) }
fn expm1(f64 x) : f64 { mExpm1(x) }
fn log(f64 x) : f64 { mLog(x) }
fn log10(f64 x) : f64 { mLog10(x) }
fn log1p(f64 x) : f64 { mLog1p(x) }
fn log2(f64 x) : f64 { mLog2(x) }
fn pow(f64 x, f64 y) : f64 { mPow(x, y) }
fn cbrt(f64 x) : f64 { mCbrt(x) }
fn hypot(f64 x, f64 y) : f64 { mHypot(x, y) }
fn fmod(f64 x, f64 y) : f64 { mFmod(x, y) }
fn powf(f32 x, f32 y) : f32 { f32(mPow(f64(x), f64(y))) }

fn sqrt(f64 x) : f64 { x.sqrt() }
fn sqrtf(f32 x) : f32 { x.sqrt() }
fn ceil(f64 x) : f64 { x.ceil() }
fn floor(f64 x) : f64 { x.floor() }
fn round(f64 x) : f64 { x.round() }
fn trunc(f64 x) : f64 { x.trunc() }
fn ceilf(f32 x) : f32 { x.ceil() }
fn floorf(f32 x) : f32 { x.floor() }
fn roundf(f32 x) : f32 { x.round() }
fn truncf(f32 x) : f32 { x.trunc() }
fn fabs(f64 x) : f64 { x.abs() }
fn fabsf(f32 x) : f32 { x.abs() }

// rint: round to nearest, ties to even (the default rounding mode).
fn rint(f64 x) : f64 {
    if x != x || x.abs() >= 4503599627370496.0 { return x; }
    let r = x.abs() + 4503599627370496.0 - 4503599627370496.0;
    copysign(r, x)
}

fn nearbyint(f64 x) : f64 { rint(x) }
fn lrint(f64 x) : i64 { ftoi_i64(rint(x)) }
fn llrint(f64 x) : i64 { ftoi_i64(rint(x)) }
fn lround(f64 x) : i64 { ftoi_i64(round(x)) }

fn fmax(f64 x, f64 y) : f64 {
    if x != x { return y; }
    if y != y { return x; }
    if x == 0.0 && y == 0.0 { return __mc_signbit(x) != 0 ? y : x; }
    x > y ? x : y
}

fn fmin(f64 x, f64 y) : f64 {
    if x != x { return y; }
    if y != y { return x; }
    if x == 0.0 && y == 0.0 { return __mc_signbit(x) != 0 ? x : y; }
    x < y ? x : y
}

fn fmaxf(f32 x, f32 y) : f32 { f32(fmax(f64(x), f64(y))) }
fn fminf(f32 x, f32 y) : f32 { f32(fmin(f64(x), f64(y))) }

fn copysign(f64 x, f64 y) : f64 {
    core.bitcast<f64>((core.bitcast<u64>(x) & 0x7fffffffffffffff) | (core.bitcast<u64>(y) & 0x8000000000000000))
}

fn inf() : f64 { core.bitcast<f64>(u64(0x7ff0000000000000)) }
fn nan() : f64 { core.bitcast<f64>(u64(0x7ff8000000000000)) }

fn __mc_isnan(f64 x) : i32 { x != x ? 1 : 0 }
fn __mc_isinf(f64 x) : i32 { x == inf() || x == -inf() ? 1 : 0 }
fn __mc_isfinite(f64 x) : i32 { x == x && x != inf() && x != -inf() ? 1 : 0 }
fn __mc_signbit(f64 x) : i32 { core.bitcast<u64>(x) >> 63 != 0 ? 1 : 0 }

// FP_NAN 0, FP_INFINITE 1, FP_ZERO 2, FP_SUBNORMAL 3, FP_NORMAL 4 (glibc)
fn __mc_fpclassify(f64 x) : i32 {
    let bits = core.bitcast<u64>(x);
    let e = (bits >> 52) & 0x7ff;
    let m = bits & 0xfffffffffffff;
    if e == 0x7ff { return m != 0 ? 0 : 1; }
    if e == 0 { return m == 0 ? 2 : 3; }
    4
}

// ldexp: x * 2^e, exactly (rounding once for a subnormal result).
fn ldexp(f64 x, i32 e) : f64 {
    var v = x;
    var n = int(e);
    if v == 0.0 || v != v || v == inf() || v == -inf() { return v; }
    while n > 1023 {
        v = v * 8.98846567431158e307;   // 2^1023
        n -= 1023;
        if v == inf() || v == -inf() { return v; }
    }
    while n < -1022 {
        // scale down in two steps so only the last one rounds
        if n < -1022 - 53 {
            v = v * 2.2250738585072014e-308;   // 2^-1022
            n += 1022;
            if v == 0.0 { return v; }
        } else {
            // n in [-1075, -1022): exact to a normal, then one rounding step
            v = v * core.bitcast<f64>(u64(1023 + n + 53) << 52);
            return v * core.bitcast<f64>(u64(970) << 52);   // 2^-53
        }
    }
    v * core.bitcast<f64>(u64(1023 + n) << 52)
}

fn scalbn(f64 x, i32 n) : f64 { ldexp(x, n) }

fn frexp(f64 x, *i32 e) : f64 unsafe {
    if x == 0.0 || x != x || x == inf() || x == -inf() {
        e[0] = 0;
        return x;
    }
    var bits = core.bitcast<u64>(x);
    var ex = int((bits >> 52) & 0x7ff);
    var adj = 0;
    if ex == 0 {
        // subnormal: normalize first
        let y = x * 18014398509481984.0;   // 2^54
        bits = core.bitcast<u64>(y);
        ex = int((bits >> 52) & 0x7ff);
        adj = -54;
    }
    e[0] = i32.wrap(ex - 1022 + adj);
    core.bitcast<f64>((bits & 0x800fffffffffffff) | (u64(1022) << 52))
}

fn modf(f64 x, *f64 ip) : f64 unsafe {
    let t = x.trunc();
    ip[0] = t;
    if x == inf() || x == -inf() { return copysign(0.0, x); }
    copysign(x - t, x)
}

fn nextafter(f64 x, f64 y) : f64 {
    if x != x || y != y { return x + y; }
    if x == y { return y; }
    if x == 0.0 { return copysign(core.bitcast<f64>(u64(1)), y); }
    let bits = core.bitcast<u64>(x);
    let up = (y > x) == (x > 0.0);
    core.bitcast<f64>(up ? bits + 1 : bits - 1)
}

fn fesetround(i32 mode) : i32 unsafe {
    core.static<i32>("crt.round")[0] = mode;
    mode == 0 ? 0 : 1
}

fn fegetround() : i32 { 0 }

// ---------------------------------------------------------------- 128-bit integers

struct U128 {
    u64 l = 0;
    u64 h = 0;
}

struct I128 {
    u64 l = 0;
    u64 h = 0;
}

impl U128 {
    fn of(I128 x) : U128 { U128 { l: x.l, h: x.h } }
    fn from(i64 v) : U128 { U128 { l: core.bitcast<u64>(v), h: v < 0 ? u64.max : 0 } }
    fn fromU64(u64 v) : U128 { U128 { l: v, h: 0 } }
    fn fromF64(f64 v) : U128 {
        if v < 18446744073709551616.0 { return U128 { l: ftoi_u64(v), h: 0 }; }
        let hi = (v / 18446744073709551616.0).trunc();
        U128 { l: ftoi_u64(v - hi * 18446744073709551616.0), h: ftoi_u64(hi) }
    }
    fn lo(view self) : u64 { self.l }
    fn toF64(view self) : f64 { f64(self.h) * 18446744073709551616.0 + f64(self.l) }
    fn isZero(view self) : bool { self.l == 0 && self.h == 0 }
    fn add(U128 a, U128 b) : U128 {
        let l = a.l + b.l;
        U128 { l: l, h: a.h + b.h + (l < a.l ? u64(1) : u64(0)) }
    }
    fn sub(U128 a, U128 b) : U128 {
        U128 { l: a.l - b.l, h: a.h - b.h - (a.l < b.l ? u64(1) : u64(0)) }
    }
    fn mul(U128 a, U128 b) : U128 {
        let (hi, lo) = core.mulWide(a.l, b.l);
        U128 { l: lo, h: hi + a.l * b.h + a.h * b.l }
    }
    fn and(U128 a, U128 b) : U128 { U128 { l: a.l & b.l, h: a.h & b.h } }
    fn or(U128 a, U128 b) : U128 { U128 { l: a.l | b.l, h: a.h | b.h } }
    fn xor(U128 a, U128 b) : U128 { U128 { l: a.l ^ b.l, h: a.h ^ b.h } }
    fn not(U128 a) : U128 { U128 { l: ~a.l, h: ~a.h } }
    fn neg(U128 a) : U128 { U128.sub(U128 {}, a) }
    fn shl(U128 a, int n) : U128 {
        let s = n & 127;
        if s == 0 { return a; }
        if s >= 64 { return U128 { l: 0, h: a.l << u64(s - 64) }; }
        U128 { l: a.l << u64(s), h: (a.h << u64(s)) | (a.l >> u64(64 - s)) }
    }
    fn shr(U128 a, int n) : U128 {
        let s = n & 127;
        if s == 0 { return a; }
        if s >= 64 { return U128 { l: a.h >> u64(s - 64), h: 0 }; }
        U128 { l: (a.l >> u64(s)) | (a.h << u64(64 - s)), h: a.h >> u64(s) }
    }
    fn cmp(U128 a, U128 b) : int {
        if a.h != b.h { return a.h < b.h ? -1 : 1; }
        if a.l != b.l { return a.l < b.l ? -1 : 1; }
        0
    }
    // divRem: a / b and a % b, by shift and subtract.
    fn divRem(U128 a, U128 b) : (U128, U128) {
        if b.isZero() { panic("128-bit division by zero"); }
        if a.h == 0 && b.h == 0 { return (U128 { l: a.l / b.l }, U128 { l: a.l % b.l }); }
        var q = U128 {};
        var r = U128 {};
        var i = 127;
        while i >= 0 {
            r = U128.shl(r, 1);
            let bit = i >= 64 ? (a.h >> u64(i - 64)) & 1 : (a.l >> u64(i)) & 1;
            r.l = r.l | bit;
            if U128.cmp(r, b) >= 0 {
                r = U128.sub(r, b);
                if i >= 64 { q.h = q.h | (u64(1) << u64(i - 64)); } else { q.l = q.l | (u64(1) << u64(i)); }
            }
            i -= 1;
        }
        (q, r)
    }
    fn div(U128 a, U128 b) : U128 { U128.divRem(a, b).0 }
    fn rem(U128 a, U128 b) : U128 { U128.divRem(a, b).1 }
}

impl I128 {
    fn of(U128 x) : I128 { I128 { l: x.l, h: x.h } }
    fn from(i64 v) : I128 { I128 { l: core.bitcast<u64>(v), h: v < 0 ? u64.max : 0 } }
    fn fromU64(u64 v) : I128 { I128 { l: v, h: 0 } }
    fn fromF64(f64 v) : I128 {
        if v < 0.0 { return I128.neg(I128.of(U128.fromF64(-v))); }
        I128.of(U128.fromF64(v))
    }
    fn lo(view self) : u64 { self.l }
    fn isNeg(view self) : bool { self.h >> 63 != 0 }
    fn toF64(view self) : f64 {
        if self.isNeg() { return -U128.of(I128.neg(self)).toF64(); }
        U128.of(self).toF64()
    }
    fn isZero(view self) : bool { self.l == 0 && self.h == 0 }
    fn add(I128 a, I128 b) : I128 { I128.of(U128.add(U128.of(a), U128.of(b))) }
    fn sub(I128 a, I128 b) : I128 { I128.of(U128.sub(U128.of(a), U128.of(b))) }
    fn mul(I128 a, I128 b) : I128 { I128.of(U128.mul(U128.of(a), U128.of(b))) }
    fn and(I128 a, I128 b) : I128 { I128 { l: a.l & b.l, h: a.h & b.h } }
    fn or(I128 a, I128 b) : I128 { I128 { l: a.l | b.l, h: a.h | b.h } }
    fn xor(I128 a, I128 b) : I128 { I128 { l: a.l ^ b.l, h: a.h ^ b.h } }
    fn not(I128 a) : I128 { I128 { l: ~a.l, h: ~a.h } }
    fn neg(I128 a) : I128 { I128.of(U128.neg(U128.of(a))) }
    fn shl(I128 a, int n) : I128 { I128.of(U128.shl(U128.of(a), n)) }
    fn shr(I128 a, int n) : I128 {
        let s = n & 127;
        if s == 0 { return a; }
        let fill = a.isNeg() ? u64.max : 0;
        if s >= 64 { return I128 { l: core.bitcast<u64>(core.bitcast<i64>(a.h) >> i64(s - 64)), h: fill }; }
        I128 { l: (a.l >> u64(s)) | (a.h << u64(64 - s)), h: core.bitcast<u64>(core.bitcast<i64>(a.h) >> i64(s)) }
    }
    fn cmp(I128 a, I128 b) : int {
        if a.h != b.h { return core.bitcast<i64>(a.h) < core.bitcast<i64>(b.h) ? -1 : 1; }
        if a.l != b.l { return a.l < b.l ? -1 : 1; }
        0
    }
    fn div(I128 a, I128 b) : I128 {
        let q = U128.div(U128.of(a.isNeg() ? I128.neg(a) : a), U128.of(b.isNeg() ? I128.neg(b) : b));
        a.isNeg() != b.isNeg() ? I128.neg(I128.of(q)) : I128.of(q)
    }
    fn rem(I128 a, I128 b) : I128 {
        let r = U128.rem(U128.of(a.isNeg() ? I128.neg(a) : a), U128.of(b.isNeg() ? I128.neg(b) : b));
        a.isNeg() ? I128.neg(I128.of(r)) : I128.of(r)
    }
}

// ---------------------------------------------------------------- files

// File is C's FILE: a descriptor with an output buffer, or a file read
// whole into memory (fopen for reading).
struct File {
    i32 fd = -1;
    i32 err = 0;
    i32 eof = 0;
    *u8 buf = mem.null<u8>();
    i64 len = 0;
    i64 pos = 0;
    i64 cap = 0;
    bool reading = false;
    bool writing = false;
    *i8 path = mem.null<i8>();
}

const FILE_BUF = 4096;

fn stdFile(int fd) : *File unsafe {
    let files = core.static<[3]File>("crt.files");
    let done = core.static<u8>("crt.files.init");
    if done[0] == 0 {
        done[0] = 1;
        for i in 0..3 {
            files[0][i].fd = i32.wrap(i);
        }
    }
    mem.offset(mem.cast<File>(files), fd)
}

fn stdPtr(**File p, int fd) : **File unsafe {
    if mem.isNull(p[0]) { p[0] = stdFile(fd); }
    p
}

fn stdin() : **File unsafe { stdPtr(core.static<*File>("crt.stdin"), 0) }
fn stdout() : **File unsafe { stdPtr(core.static<*File>("crt.stdout"), 1) }
fn stderr() : **File unsafe { stdPtr(core.static<*File>("crt.stderr"), 2) }

fn writeAll(i32 fd, *u8 p, i64 n) : bool unsafe {
    var off = i64(0);
    while off < n {
        let k = core.write(fd, mem.offset(p, off), n - off);
        if k <= 0 { return false; }
        off += k;
    }
    true
}

fn fflush(*File f) : i32 unsafe {
    if mem.isNull(f) {
        flushAll();
        return 0;
    }
    if f[0].writing && f[0].fd >= 0 && f[0].len > 0 {
        if !writeAll(f[0].fd, f[0].buf, f[0].len) { f[0].err = 1; }
        f[0].len = 0;
    }
    0
}

fn flushAll() unsafe {
    let _ = fflush(stdFile(1));
    let _ = fflush(stdFile(2));
}

// fileWrite appends n bytes to f's output.
fn fileWrite(*File f, *u8 p, i64 n) unsafe {
    if n <= 0 { return; }
    if f[0].fd == 2 {
        let _ = fflush(stdFile(1));
        if !writeAll(2, p, n) { f[0].err = 1; }
        return;
    }
    if f[0].fd < 0 && !f[0].writing { f[0].err = 1; return; }
    f[0].writing = true;
    if mem.isNull(f[0].buf) {
        f[0].cap = FILE_BUF;
        f[0].buf = malloc(u64(FILE_BUF));
    }
    if f[0].fd >= 0 {
        if f[0].len + n > f[0].cap { let _ = fflush(f); }
        if n >= f[0].cap {
            if !writeAll(f[0].fd, p, n) { f[0].err = 1; }
            return;
        }
    } else if f[0].len + n > f[0].cap {
        // a file opened for writing: kept in memory until fclose
        var nc = f[0].cap * 2;
        while nc < f[0].len + n { nc *= 2; }
        f[0].buf = realloc(f[0].buf, u64(nc));
        f[0].cap = nc;
    }
    let _ = memcpy(mem.offset(f[0].buf, f[0].len), p, u64(n));
    f[0].len += n;
}

fn fwrite(*u8 p, u64 size, u64 n, *File f) : u64 unsafe {
    fileWrite(f, p, core.bitcast<i64>(size * n));
    n
}

fn fputc(i32 c, *File f) : i32 unsafe {
    var u8 b = u8.wrap(c);
    fileWrite(f, mem.addr(b), 1);
    i32(b)
}

fn putc(i32 c, *File f) : i32 unsafe { fputc(c, f) }
fn putchar(i32 c) : i32 unsafe { fputc(c, stdout()[0]) }

fn fputs(*i8 s, *File f) : i32 unsafe {
    fileWrite(f, mem.cast<u8>(s), core.bitcast<i64>(strlen(s)));
    0
}

fn puts(*i8 s) : i32 unsafe {
    let f = stdout()[0];
    let _ = fputs(s, f);
    let _ = fputc(10i32, f);
    0
}

fn perror(*i8 s) unsafe {
    let msg = "{cstr(s)}: error\n";
    let _ = fputs(mem.cast<i8>(msg.cstr()), stderr()[0]);
}

fn fopen(*i8 path, *i8 mode) : *File unsafe {
    let m = mem.cast<u8>(mode)[0];
    let f = mem.cast<File>(calloc(1, u64(sizeof(File))));
    f[0] = File {};
    let p = cstr(path);
    if m == 114 {
        let data = fs.read(p);
        match data {
            Ok(bytes) => {
                let n = bytes.len();
                f[0].buf = malloc(u64(n + 1));
                for i in 0..n { f[0].buf[i] = bytes[i]; }
                f[0].len = n;
                f[0].reading = true;
            },
            Err(e) => {
                free(mem.cast<u8>(f));
                return mem.null<File>();
            },
        }
    } else {
        f[0].writing = true;
        f[0].path = strdup(path);
        f[0].cap = FILE_BUF;
        f[0].buf = malloc(u64(FILE_BUF));
        if m == 97 {
            let data = fs.read(p);
            match data {
                Ok(bytes) => { fileWrite(f, mem.addr(bytes.asSlice()[0]), bytes.len()); },
                Err(e) => {},
            }
        }
    }
    f
}

fn fclose(*File f) : i32 unsafe {
    if mem.isNull(f) { return -1; }
    if f[0].fd >= 0 { return fflush(f); }
    var rc = 0i32;
    if f[0].writing && !mem.isNull(f[0].path) {
        var List<u8> out = List<u8>();
        for i in 0..f[0].len { ref out.push(f[0].buf[i]); }
        match fs.writeBytes(cstr(f[0].path), out) {
            Ok(v) => {},
            Err(e) => { rc = -1; },
        }
        free(mem.cast<u8>(f[0].path));
    }
    free(f[0].buf);
    free(mem.cast<u8>(f));
    rc
}

fn fread(*u8 p, u64 size, u64 n, *File f) : u64 unsafe {
    if size == 0 || !f[0].reading { return 0; }
    let want = core.bitcast<i64>(size * n);
    var got = f[0].len - f[0].pos;
    if got > want { got = want; }
    if got < want { f[0].eof = 1; }
    let _ = memcpy(p, mem.offset(f[0].buf, f[0].pos), u64(got));
    f[0].pos += got;
    u64(got) / size
}

fn fgetc(*File f) : i32 unsafe {
    if f[0].fd == 0 {
        var u8 b = 0;
        let k = core.read(0, mem.addr(b), 1);
        if k <= 0 { f[0].eof = 1; return -1; }
        return i32(b);
    }
    if !f[0].reading || f[0].pos >= f[0].len { f[0].eof = 1; return -1; }
    let c = f[0].buf[f[0].pos];
    f[0].pos += 1;
    i32(c)
}

fn getc(*File f) : i32 unsafe { fgetc(f) }
fn getchar() : i32 unsafe { fgetc(stdin()[0]) }

fn fseek(*File f, i64 off, i32 whence) : i32 unsafe {
    if !f[0].reading { return -1; }
    var np = off;
    if whence == 1 { np = f[0].pos + off; } else if whence == 2 { np = f[0].len + off; }
    if np < 0 { return -1; }
    f[0].pos = np;
    f[0].eof = 0;
    0
}

fn ftell(*File f) : i64 unsafe { f[0].reading ? f[0].pos : f[0].len }
fn ferror(*File f) : i32 unsafe { f[0].err }
fn feof(*File f) : i32 unsafe { f[0].eof }

// ---------------------------------------------------------------- printf

// Out is where formatted text goes: a FILE, or a buffer of cap bytes.
struct Out {
    *File f = mem.null<File>();
    *u8 buf = mem.null<u8>();
    i64 cap = 0;
    i64 n = 0;
}

fn outBytes(ref Out o, *u8 p, i64 k) unsafe {
    if k <= 0 { return; }
    if !mem.isNull(o.f) {
        fileWrite(o.f, p, k);
    } else if !mem.isNull(o.buf) {
        var i = i64(0);
        while i < k {
            if o.n + i < o.cap - 1 { o.buf[o.n + i] = p[i]; }
            i += 1;
        }
    }
    o.n += k;
}

fn outByte(ref Out o, u8 c) unsafe {
    var b = c;
    outBytes(ref o, mem.addr(b), 1);
}

fn outRepeat(ref Out o, u8 c, i64 k) unsafe {
    var i = i64(0);
    while i < k { outByte(ref o, c); i += 1; }
}

fn outStr(ref Out o, view str s) unsafe { outBytes(ref o, s.cstr(), s.len()); }

fn outEnd(ref Out o) unsafe {
    if mem.isNull(o.f) && !mem.isNull(o.buf) && o.cap > 0 {
        let at = o.n < o.cap - 1 ? o.n : o.cap - 1;
        o.buf[at] = 0;
    }
}

// emitField writes body (its sign or 0x prefix in prefix) padded to width.
fn emitField(ref Out o, view str prefix, view str body, int width, bool left, bool zero) unsafe {
    let len = prefix.len() + body.len();
    let pad = width > len ? width - len : 0;
    if left {
        outStr(ref o, prefix);
        outStr(ref o, body);
        outRepeat(ref o, 32, pad);
    } else if zero {
        outStr(ref o, prefix);
        outRepeat(ref o, 48, pad);
        outStr(ref o, body);
    } else {
        outRepeat(ref o, 32, pad);
        outStr(ref o, prefix);
        outStr(ref o, body);
    }
}

fn digitsText(u64 v0, u64 base, bool upper) : str unsafe {
    if v0 == 0 { return "0"; }
    var [24]u8 tmp = [0; 24];
    var i = 24;
    var v = v0;
    if base == 10 {
        // its own loop: dividing by a constant is a multiplication, where
        // dividing by `base` is two divisions a digit
        while v != 0 {
            i -= 1;
            tmp[i] = u8.wrap(48 + v % 10);
            v = v / 10;
        }
    } else {
        let digs = upper ? "0123456789ABCDEF" : "0123456789abcdef";
        while v != 0 {
            i -= 1;
            tmp[i] = digs.byteAt(int(v % base));
            v = v / base;
        }
    }
    strFromBytes(mem.offset(mem.cast<u8>(mem.addr(tmp)), i), 24 - i)
}

// vformat is printf's engine: fmt with the arguments of ap, to o.
fn vformat(ref Out o, *i8 fmt0, *VaList ap) unsafe {
    let fmt = mem.cast<u8>(fmt0);
    var i = 0;
    loop {
        let c = fmt[i];
        if c == 0 { break; }
        if c != 37 {
            // a run of plain text
            var j = i;
            while fmt[j] != 0 && fmt[j] != 37 { j += 1; }
            outBytes(ref o, mem.offset(fmt, i), j - i);
            i = j;
            continue;
        }
        i += 1;
        var left = false;
        var plus = false;
        var space = false;
        var alt = false;
        var zero = false;
        loop {
            let f = fmt[i];
            if f == 45 { left = true; } else if f == 43 { plus = true; } else if f == 32 { space = true; } else if f == 35 { alt = true; } else if f == 48 { zero = true; } else { break; }
            i += 1;
        }
        var width = 0;
        if fmt[i] == 42 {
            width = int(i32.wrap(vaI64(ap)));
            if width < 0 { left = true; width = -width; }
            i += 1;
        } else {
            while isdigit(i32(fmt[i])) != 0 { width = width * 10 + int(fmt[i]) - 48; i += 1; }
        }
        var prec = -1;
        if fmt[i] == 46 {
            i += 1;
            prec = 0;
            if fmt[i] == 42 {
                prec = int(i32.wrap(vaI64(ap)));
                if prec < 0 { prec = -1; }
                i += 1;
            } else {
                while isdigit(i32(fmt[i])) != 0 { prec = prec * 10 + int(fmt[i]) - 48; i += 1; }
            }
        }
        // length: 1 hh, 2 h, 0 int, 8 l ll z j t L
        var size = 4;
        loop {
            let l = fmt[i];
            if l == 104 { size = size == 2 ? 1 : 2; } else if l == 108 || l == 122 || l == 106 || l == 116 || l == 76 || l == 113 { size = 8; } else { break; }
            i += 1;
        }
        let conv = fmt[i];
        if conv == 0 { break; }
        i += 1;
        match int(conv) {
            100 | 105 => {   // d i
                let raw = vaI64(ap);
                var i64 v = raw;
                if size == 1 { v = i64(i8.wrap(raw)); } else if size == 2 { v = i64(i16.wrap(raw)); } else if size == 4 { v = i64(i32.wrap(raw)); }
                let neg = v < 0;
                let mag = neg ? 0 - core.bitcast<u64>(v) : core.bitcast<u64>(v);
                var body = digitsText(mag, 10, false);
                if prec >= 0 {
                    if prec == 0 && mag == 0 { body = ""; }
                    while body.len() < prec { body = "0{body}"; }
                }
                let sign = neg ? "-" : (plus ? "+" : (space ? " " : ""));
                emitField(ref o, sign, body, width, left, zero && !left && prec < 0);
            },
            117 | 120 | 88 | 111 => {   // u x X o
                let raw = core.bitcast<u64>(vaI64(ap));
                var u64 v = raw;
                if size == 1 { v = raw & 0xff; } else if size == 2 { v = raw & 0xffff; } else if size == 4 { v = raw & 0xffffffff; }
                let base = conv == 111 ? u64(8) : (conv == 117 ? u64(10) : u64(16));
                var body = digitsText(v, base, conv == 88);
                if prec >= 0 {
                    if prec == 0 && v == 0 { body = ""; }
                    while body.len() < prec { body = "0{body}"; }
                }
                var prefix = "";
                if alt && v != 0 {
                    if conv == 120 { prefix = "0x"; } else if conv == 88 { prefix = "0X"; }
                }
                if alt && conv == 111 && !body.startsWith("0") { body = "0{body}"; }
                emitField(ref o, prefix, body, width, left, zero && !left && prec < 0);
            },
            99 => {   // c
                let ch = u8.wrap(vaI64(ap));
                if !left { outRepeat(ref o, 32, width - 1); }
                outByte(ref o, ch);
                if left { outRepeat(ref o, 32, width - 1); }
            },
            115 => {   // s
                var s = mem.cast<u8>(vaPtr(ap));
                if mem.isNull(s) { s = core.strData("(null)\0"); }
                var n = 0;
                while (prec < 0 || n < prec) && s[n] != 0 { n += 1; }
                if !left { outRepeat(ref o, 32, width - n); }
                outBytes(ref o, s, n);
                if left { outRepeat(ref o, 32, width - n); }
            },
            112 => {   // p
                let p = core.bitcast<u64>(vaPtr(ap));
                emitField(ref o, "0x", digitsText(p, 16, false), width, left, false);
            },
            102 | 70 | 101 | 69 | 103 | 71 | 97 | 65 => {
                let v = vaF64(ap);
                ref o.writeFloat(v, int(conv), prec, width, left, plus, space, alt, zero);
            },
            37 => { outByte(ref o, 37); },
            110 => {   // n: store the count so far
                let p = vaPtr(ap);
                if size == 8 { mem.cast<i64>(p)[0] = o.n; } else { mem.cast<i32>(p)[0] = i32.wrap(o.n); }
            },
            _ => {
                outByte(ref o, 37);
                outByte(ref o, conv);
            },
        }
    }
    outEnd(ref o);
}

impl Out {
    // writeFloat: %f %e %g (%a as %e), through core's exact float formatting.
    fn writeFloat(ref self, f64 v, int conv, int prec0, int width, bool left, bool plus, bool space, bool alt, bool zero) unsafe {
        let lower = conv | 32;
        let upper = conv != lower;
        let neg = __mc_signbit(v) != 0;
        let a = neg ? -v : v;
        var body = "";
        if a != a {
            body = upper ? "NAN" : "nan";
        } else if a == inf() {
            body = upper ? "INF" : "inf";
        } else {
            var prec = prec0 < 0 ? 6 : prec0;
            var k = lower;
            if k == 97 { k = 101; prec = prec0 < 0 ? 17 : prec0; }
            var spec = "%.*f\0";
            if k == 101 { spec = "%.*e\0"; } else if k == 103 { spec = "%.*g\0"; }
            var [64]u8 small = [0; 64];
            var n = int(core.fmtFloatC(mem.addr(small[0]), 64, core.strData(spec), i32.wrap(prec), a));
            var b = StrBuf.new();
            if n < 64 {
                for j in 0..n { ref b.writeByte(small[j]); }
            } else {
                let big = malloc(u64(n + 1));
                let _ = core.fmtFloatC(big, n + 1, core.strData(spec), i32.wrap(prec), a);
                for j in 0..n { ref b.writeByte(big[j]); }
                free(big);
            }
            body = b.str();
            if alt && !body.contains(".") && k != 103 {
                let e = body.find("e");
                if e != null { body = "{body.sub(0, e)}.{body.sub(e, body.len())}"; } else { body = "{body}."; }
            }
            if upper { body = body.toUpper(); }
        }
        let sign = neg ? "-" : (plus ? "+" : (space ? " " : ""));
        let finite = a == a && a != inf();
        emitField(ref self, sign, body, width, left, zero && !left && finite);
    }
}

fn fileOut(*File f) : Out { Out { f: f } }
fn bufOut(*i8 buf, u64 cap) : Out unsafe { Out { buf: mem.cast<u8>(buf), cap: core.bitcast<i64>(cap) } }

fn vfprintf(*File f, *i8 fmt, VaList ap0) : i32 unsafe {
    var ap = ap0;
    var o = fileOut(f);
    vformat(ref o, fmt, mem.addr(ap));
    i32.wrap(o.n)
}

fn vprintf(*i8 fmt, VaList ap) : i32 unsafe { vfprintf(stdout()[0], fmt, ap) }

fn vsnprintf(*i8 buf, u64 n, *i8 fmt, VaList ap0) : i32 unsafe {
    var ap = ap0;
    var o = bufOut(buf, n);
    vformat(ref o, fmt, mem.addr(ap));
    i32.wrap(o.n)
}

fn vsprintf(*i8 buf, *i8 fmt, VaList ap) : i32 unsafe { vsnprintf(buf, u64(i64.max), fmt, ap) }

fn printf(*i8 fmt, *Va args, i64 n) : i32 unsafe { vfprintf(stdout()[0], fmt, vaListOf(args, n)) }
fn fprintf(*File f, *i8 fmt, *Va args, i64 n) : i32 unsafe { vfprintf(f, fmt, vaListOf(args, n)) }
fn sprintf(*i8 buf, *i8 fmt, *Va args, i64 n) : i32 unsafe { vsprintf(buf, fmt, vaListOf(args, n)) }
fn snprintf(*i8 buf, u64 cap, *i8 fmt, *Va args, i64 n) : i32 unsafe { vsnprintf(buf, cap, fmt, vaListOf(args, n)) }

// ---------------------------------------------------------------- time

struct Timeval {
    i64 tv_sec = 0;
    i64 tv_usec = 0;
}

struct Timespec {
    i64 tv_sec = 0;
    i64 tv_nsec = 0;
}

struct Tm {
    i32 tm_sec = 0;
    i32 tm_min = 0;
    i32 tm_hour = 0;
    i32 tm_mday = 0;
    i32 tm_mon = 0;
    i32 tm_year = 0;
    i32 tm_wday = 0;
    i32 tm_yday = 0;
    i32 tm_isdst = 0;
    i64 tm_gmtoff = 0;
    *i8 tm_zone = mem.null<i8>();
}

fn gettimeofday(*Timeval tv, *u8 tz) : i32 unsafe {
    let ns = core.unixNanos();
    tv[0].tv_sec = ns / 1000000000;
    tv[0].tv_usec = (ns % 1000000000) / 1000;
    0
}

fn clock_gettime(i32 clk, *Timespec ts) : i32 unsafe {
    let ns = clk == 1 ? core.nowNanos() : core.unixNanos();
    ts[0].tv_sec = ns / 1000000000;
    ts[0].tv_nsec = ns % 1000000000;
    0
}

fn time(*i64 t) : i64 unsafe {
    let s = core.unixNanos() / 1000000000;
    if !mem.isNull(t) { t[0] = s; }
    s
}

fn clock() : i64 { core.nowNanos() / 1000 }

// daysToCivil: the proleptic Gregorian date of a day count from 1970-01-01.
fn gmtime_r(*i64 t, *Tm out) : *Tm unsafe {
    let s = t[0];
    var days = s / 86400;
    var rem = s % 86400;
    if rem < 0 { rem += 86400; days -= 1; }
    let z = days + 719468;
    let era = (z >= 0 ? z : z - 146096) / 146097;
    let doe = z - era * 146097;
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = mp < 10 ? mp + 3 : mp - 9;
    let y = yoe + era * 400 + (m <= 2 ? 1 : 0);
    var r = Tm {};
    r.tm_sec = i32.wrap(rem % 60);
    r.tm_min = i32.wrap((rem / 60) % 60);
    r.tm_hour = i32.wrap(rem / 3600);
    r.tm_mday = i32.wrap(d);
    r.tm_mon = i32.wrap(m - 1);
    r.tm_year = i32.wrap(y - 1900);
    var wd = (days + 4) % 7;
    if wd < 0 { wd += 7; }
    r.tm_wday = i32.wrap(wd);
    let leap = (y % 4 == 0 && y % 100 != 0) || y % 400 == 0;
    let cum = [0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334];
    r.tm_yday = i32.wrap(cum[m - 1] + d - 1 + (leap && m > 2 ? 1 : 0));
    r.tm_zone = mem.cast<i8>(core.strData("UTC\0"));
    out[0] = r;
    out
}

// localtime_r: the local time is UTC here (no time zone database yet).
fn localtime_r(*i64 t, *Tm out) : *Tm unsafe { gmtime_r(t, out) }

fn mktime(*Tm tm) : i64 unsafe {
    var y = i64(tm[0].tm_year) + 1900;
    var m = i64(tm[0].tm_mon) + 1;
    y += (m - 1) / 12;
    m = (m - 1) % 12 + 1;
    if m <= 0 { m += 12; y -= 1; }
    let yy = m <= 2 ? y - 1 : y;
    let era = (yy >= 0 ? yy : yy - 399) / 400;
    let yoe = yy - era * 400;
    let mp = m > 2 ? m - 3 : m + 9;
    let doy = (153 * mp + 2) / 5 + i64(tm[0].tm_mday) - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    let days = era * 146097 + doe - 719468;
    days * 86400 + i64(tm[0].tm_hour) * 3600 + i64(tm[0].tm_min) * 60 + i64(tm[0].tm_sec)
}
