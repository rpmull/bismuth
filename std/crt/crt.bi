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
import std.os;
import std.crypto;
import std.text.regex;
import std.io.compression.deflate as zdeflate;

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
    let n = core.static<i64>("crt.atexit.n");
    let fs = core.static<[32]u64>("crt.atexit");
    while n[0] > 0 {
        n[0] -= 1;
        let f = core.bitcast<extern c fn()>(fs[0][n[0]]);
        f();
    }
    flushAll();
    core.exit(status)
}

// _exit ends the process at once: no atexit functions, and what the streams
// hold is not written.
fn _exit(i32 status) : never unsafe { core.exit(status) }

// atexit keeps up to 32 functions; exit (and a return from main) calls
// them, the last first.
fn atexit(extern c fn() f) : i32 unsafe {
    let n = core.static<i64>("crt.atexit.n");
    if n[0] >= 32 { return -1; }
    core.static<[32]u64>("crt.atexit")[0][n[0]] = core.bitcast<u64>(f);
    n[0] += 1;
    0
}

fn abort() : never unsafe {
    flushAll();
    core.abort()
}

// setjmp.h: libc's own, called straight from the translated function (a
// function around _setjmp would have returned when longjmp comes back to
// it). On OSMX and UEFI bic links its own two. env is C's jmp_buf, 512
// bytes.
@cname("_setjmp") unsafe extern c fn _setjmp(*i64 env) : i32;
@cname("_longjmp") unsafe extern c fn longjmp(*i64 env, i32 val);

fn __mc_assert_fail(*i8 expr, *i8 file, i32 line, *i8 func) : never unsafe {
    let msg = "{cstr(file)}:{line}: {cstr(func)}: Assertion `{cstr(expr)}' failed.\n";
    flushAll();
    let _ = core.write(2, msg.cstr(), msg.len());
    core.abort()
}

fn __mc_errno() : *i32 unsafe { core.static<i32>("crt.errno") }

fn getenv(*i8 name) : *i8 unsafe { mem.cast<i8>(core.getenv(mem.cast<u8>(name))) }

fn setenv(*i8 name, *i8 value, i32 overwrite) : i32 unsafe {
    let k = cstr(name);
    if !os.envName(k) { return fail(22); }
    if overwrite == 0 && !mem.isNull(getenv(name)) { return 0; }
    os.setEnv(k, cstr(value)) ? 0 : fail(12)
}

fn unsetenv(*i8 name) : i32 unsafe {
    let k = cstr(name);
    if !os.envName(k) { return fail(22); }
    let _ = os.unsetEnv(k);
    0
}

// realpath writes into out, or into a new block when out is null.
fn realpath(*i8 path, *i8 out) : *i8 unsafe {
    let r = match fs.realPath(cstr(path)) {
        Ok(v) => v,
        Err(e) => {
            let _ = failOs();
            return mem.null<i8>();
        },
    };
    let k = r.len();
    var dst = out;
    if mem.isNull(dst) {
        dst = mem.cast<i8>(malloc(u64(k + 1)));
    } else if k >= 4096 {
        let _ = fail(36);
        return mem.null<i8>();
    }
    let b = r.bytes();
    let d = mem.cast<u8>(dst);
    for i in 0..k { d[i] = b[i]; }
    d[k] = 0;
    dst
}

// environ is C's extern char **environ: the environment as it was at the
// first use (setenv and getenv work on the process's own).
fn environ() : ***i8 unsafe {
    let p = core.static<**i8>("crt.environ");
    if mem.isNull(p[0]) {
        let vars = os.envVars();
        let list = mem.cast<*i8>(malloc(u64(8 * (vars.len() + 1))));
        for i, v in vars {
            let text = "{v.0}={v.1}\0";
            list[i] = strdup(mem.cast<i8>(core.strData(text)));
        }
        list[vars.len()] = mem.null<i8>();
        p[0] = list;
    }
    p
}

// higher is what __builtin_frame_address(0) gives: the higher of two
// locals of the calling function.
fn higher(*u8 a, *u8 b) : *u8 unsafe { core.bitcast<u64>(a) > core.bitcast<u64>(b) ? a : b }

fn unreachable() : never { panic("C code reached __builtin_unreachable") }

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

// Every block has a 16-byte header before it: the offset back to the
// start of the block core.malloc gave, and the size asked for. free and
// realloc thus take the blocks of posix_memalign too.
const MC_HDR = 16;

fn malloc(u64 n) : *u8 unsafe {
    let raw = core.malloc(core.bitcast<int>(n + u64(MC_HDR)));
    if mem.isNull(raw) { return raw; }
    let h = mem.cast<u64>(raw);
    h[0] = u64(MC_HDR);
    h[1] = n;
    mem.offset(raw, MC_HDR)
}

fn blockHdr(*u8 p) : *u64 unsafe { mem.cast<u64>(mem.offset(p, -MC_HDR)) }
fn blockRaw(*u8 p) : *u8 unsafe { mem.offset(p, -core.bitcast<int>(blockHdr(p)[0])) }

fn calloc(u64 n, u64 size) : *u8 unsafe {
    let total = n * size;
    let p = malloc(total);
    if !mem.isNull(p) { let _ = core.memset(p, 0i32, core.bitcast<int>(total)); }
    p
}

fn realloc(*u8 p, u64 n) : *u8 unsafe {
    if mem.isNull(p) { return malloc(n); }
    let h = blockHdr(p);
    if h[0] != u64(MC_HDR) {
        // an aligned block: a new plain block, and the bytes copied
        let q = malloc(n);
        if mem.isNull(q) { return q; }
        let _ = memcpy(q, p, h[1] < n ? h[1] : n);
        free(p);
        return q;
    }
    let raw = core.realloc(blockRaw(p), core.bitcast<int>(n + u64(MC_HDR)));
    if mem.isNull(raw) { return raw; }
    mem.cast<u64>(raw)[1] = n;
    mem.offset(raw, MC_HDR)
}

fn free(*u8 p) unsafe {
    if !mem.isNull(p) { core.free(blockRaw(p)); }
}

fn malloc_usable_size(*u8 p) : u64 unsafe { mem.isNull(p) ? u64(0) : blockHdr(p)[1] }

// posix_memalign gives a block aligned to align (a power of two, a
// multiple of the pointer size) that free and realloc take.
fn posix_memalign(**u8 out, u64 align, u64 size) : i32 unsafe {
    if align < 8 || (align & (align - 1)) != 0 { return 22; }
    if align <= u64(MC_HDR) {
        let p = malloc(size);
        if mem.isNull(p) { return 12; }
        out[0] = p;
        return 0;
    }
    let raw = core.malloc(core.bitcast<int>(size + align + u64(MC_HDR)));
    if mem.isNull(raw) { return 12; }
    let at = core.bitcast<u64>(raw);
    let a = (at + u64(MC_HDR) + align - 1) & ~(align - 1);
    let p = core.bitcast<*u8>(a);
    let h = blockHdr(p);
    h[0] = a - at;
    h[1] = size;
    out[0] = p;
    0
}

fn aligned_alloc(u64 align, u64 size) : *u8 unsafe {
    var p = mem.null<u8>();
    if posix_memalign(mem.addr(p), align < 8 ? u64(8) : align, size) != 0 {
        setErrno(12);
        return mem.null<u8>();
    }
    p
}

fn memalign(u64 align, u64 size) : *u8 unsafe { aligned_alloc(align, size) }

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
fn atoll(*i8 s) : i64 unsafe { strtoll(s, mem.null<*i8>(), 10i32) }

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

// rint: x as an integer, by the rounding mode fesetround set (to nearest,
// ties to even, unless it was called).
fn rint(f64 x) : f64 {
    let mode = fegetround();
    if mode != 0 {
        let r = mode == 0x800 ? x.ceil() : mode == 0x400 ? x.floor() : x.trunc();
        return copysign(r, x);
    }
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

// fma, fmaf: x * y + z rounded once
fn fma(f64 x, f64 y, f64 z) : f64 { x.fma(y, z) }
fn fmaf(f32 x, f32 y, f32 z) : f32 { x.fma(y, z) }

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

// fesetround: the mode printf rounds decimals by, and rint and its kin
// integers. Arithmetic always rounds to nearest, so for another mode the
// answer is 1: not wholly set.
fn fesetround(i32 mode) : i32 unsafe {
    if mode != 0 && mode != 0x400 && mode != 0x800 && mode != 0xc00 { return 1; }
    core.static<i32>("crt.round")[0] = mode;
    mode == 0 ? 0 : 1
}

fn fegetround() : i32 unsafe { core.static<i32>("crt.round")[0] }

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
// A stream has one buffer. While reading, buf[pos..len] is what was read
// ahead of the program; while writing, buf[0..len] waits to be written. A
// stream opened with + changes between the two by itself.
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
    bool canRead = false;
    bool canWrite = false;
    bool append = false;
    *File next = mem.null<File>();   // the open streams, for exit and fflush(NULL)
    **i8 memPtr = mem.null<*i8>();   // open_memstream: where fflush and fclose put the text
    *u64 memSize = mem.null<u64>();
}

const FILE_BUF = 8192;

fn stdFile(int fd) : *File unsafe {
    let files = core.static<[3]File>("crt.files");
    let done = core.static<u8>("crt.files.init");
    if done[0] == 0 {
        done[0] = 1;
        for i in 0..3 {
            files[0][i].fd = i32.wrap(i);
            files[0][i].canRead = i == 0;
            files[0][i].canWrite = i != 0;
        }
    }
    mem.offset(mem.cast<File>(files), fd)
}

// newFile is an open stream on fd for a mode of fopen's ("r", "w+", "ab").
fn newFile(i32 fd, i32 flags) : *File unsafe {
    let f = mem.cast<File>(calloc(1, u64(sizeof(File))));
    f[0] = File {
        fd: fd,
        canRead: (flags & 3) != 1,
        canWrite: (flags & 3) != 0,
        append: (flags & 1024) != 0,
    };
    let lock = core.static<int>("crt.streams.lock");
    let first = core.static<*File>("crt.streams");
    spinLock(lock);
    f[0].next = first[0];
    first[0] = f;
    spinUnlock(lock);
    f
}

fn forgetFile(*File f) unsafe {
    let lock = core.static<int>("crt.streams.lock");
    spinLock(lock);
    var at = core.static<*File>("crt.streams");
    while !mem.isNull(at[0]) && at[0] != f { at = mem.addr(at[0][0].next); }
    if !mem.isNull(at[0]) { at[0] = f[0].next; }
    spinUnlock(lock);
}

// modeFlags gives open's flags for a mode of fopen's, or -1.
fn modeFlags(*i8 mode) : i32 unsafe {
    let m = mem.cast<u8>(mode);
    var plus = false;
    var excl = false;
    var i = m[0] == 0 ? 0 : 1;
    while m[i] != 0 {
        if m[i] == 43 { plus = true; }
        if m[i] == 120 { excl = true; }
        i += 1;
    }
    let i32 made = excl ? 64 | 128 : 64;
    match m[0] {
        114 => plus ? 2 : 0,
        119 => (plus ? 2 : 1) | 512 | made,
        97 => (plus ? 2 : 1) | 1024 | made,
        _ => -1,
    }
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
        // write flushes stdout first, which is what this may be doing
        let k = fd <= 2 ? core.write(fd, mem.offset(p, off), n - off) : write(fd, mem.offset(p, off), u64(n - off));
        if k <= 0 {
            if fd <= 2 { let _ = failOs(); }
            return false;
        }
        off += k;
    }
    true
}

fn fflush(*File f) : i32 unsafe {
    if mem.isNull(f) {
        flushAll();
        return 0;
    }
    if !mem.isNull(f[0].memPtr) {
        memSync(f);
        return 0;
    }
    if f[0].writing {
        let n = f[0].len;
        f[0].len = 0;
        f[0].writing = false;
        if n > 0 && !writeAll(f[0].fd, f[0].buf, n) {
            f[0].err = 1;
            return -1;
        }
    } else if f[0].reading && f[0].pos < f[0].len {
        // the next one to read the file begins where the program is; a
        // pipe or a terminal has no such place and keeps what was read
        let at = core.errnoPtr()[0];
        if fs.c_lseek(f[0].fd, f[0].pos - f[0].len, 1) >= 0 {
            f[0].reading = false;
            f[0].pos = 0;
            f[0].len = 0;
        }
        core.errnoPtr()[0] = at;
    }
    0
}

fn flushStd() unsafe {
    let _ = fflush(stdFile(1));
    let _ = fflush(stdFile(2));
}

fn flushAll() unsafe {
    flushStd();
    let lock = core.static<int>("crt.streams.lock");
    spinLock(lock);
    var f = core.static<*File>("crt.streams")[0];
    while !mem.isNull(f) {
        if f[0].writing { let _ = fflush(f); }
        f = f[0].next;
    }
    spinUnlock(lock);
}

// fileWrite appends n bytes to f's output; false when they could not be
// written.
fn fileWrite(*File f, *u8 p, i64 n) : bool unsafe {
    if n <= 0 { return true; }
    if !f[0].canWrite {
        let _ = fail(9);
        f[0].err = 1;
        return false;
    }
    if f[0].fd == 2 {
        let _ = fflush(stdFile(1));
        if !writeAll(2, p, n) { f[0].err = 1; }
        return f[0].err == 0;
    }
    if !f[0].writing {
        if f[0].reading { let _ = fflush(f); }
        f[0].reading = false;
        f[0].writing = true;
        f[0].pos = 0;
        f[0].len = 0;
    }
    if mem.isNull(f[0].buf) {
        f[0].cap = FILE_BUF;
        f[0].buf = malloc(u64(FILE_BUF));
    }
    if f[0].len + n > f[0].cap {
        if mem.isNull(f[0].memPtr) {
            if fflush(f) != 0 { return false; }
            f[0].writing = true;
            if n >= f[0].cap {
                if writeAll(f[0].fd, p, n) { return true; }
                f[0].err = 1;
                return false;
            }
        } else {
            var nc = f[0].cap * 2;
            while nc < f[0].len + n { nc *= 2; }
            f[0].buf = realloc(f[0].buf, u64(nc));
            f[0].cap = nc;
        }
    }
    let _ = memcpy(mem.offset(f[0].buf, f[0].len), p, u64(n));
    f[0].len += n;
    true
}

// fileRead makes f ready to read and reads n bytes or fewer to p: their
// count, 0 at the end and after an error (which it notes in f).
fn fileRead(*File f, *u8 p, i64 n) : i64 unsafe {
    if !f[0].canRead {
        let _ = fail(9);
        f[0].err = 1;
        return 0;
    }
    if f[0].writing && fflush(f) != 0 { return 0; }
    f[0].reading = true;
    let k = read(f[0].fd, p, u64(n));
    if k == 0 { f[0].eof = 1; }
    if k < 0 { f[0].err = 1; }
    k > 0 ? k : 0
}

// fileFill reads the next bytes to f's empty buffer.
fn fileFill(*File f) : bool unsafe {
    if f[0].writing && fflush(f) != 0 { return false; }
    if mem.isNull(f[0].buf) {
        f[0].cap = FILE_BUF;
        f[0].buf = malloc(u64(FILE_BUF));
    }
    f[0].pos = 0;
    f[0].len = 0;
    f[0].len = fileRead(f, f[0].buf, f[0].cap);
    f[0].len > 0
}

fn fwrite(*u8 p, u64 size, u64 n, *File f) : u64 unsafe {
    fileWrite(f, p, core.bitcast<i64>(size * n)) ? n : 0
}

fn fputc(i32 c, *File f) : i32 unsafe {
    var u8 b = u8.wrap(c);
    fileWrite(f, mem.addr(b), 1) ? i32(b) : -1
}

fn putc(i32 c, *File f) : i32 unsafe { fputc(c, f) }
fn putchar(i32 c) : i32 unsafe { fputc(c, stdout()[0]) }

fn fputs(*i8 s, *File f) : i32 unsafe {
    fileWrite(f, mem.cast<u8>(s), core.bitcast<i64>(strlen(s))) ? 0 : -1
}

fn puts(*i8 s) : i32 unsafe {
    let f = stdout()[0];
    fputs(s, f) == 0 && fputc(10i32, f) >= 0 ? 0 : -1
}

fn perror(*i8 s) unsafe {
    let msg = "{cstr(s)}: error\n";
    let _ = fputs(mem.cast<i8>(msg.cstr()), stderr()[0]);
}

fn fopen(*i8 path, *i8 mode) : *File unsafe {
    let flags = modeFlags(mode);
    if flags < 0 {
        let _ = fail(22);
        return mem.null<File>();
    }
    let fd = fs.sysOpen(cstr(path), hostOpenFlags(flags), 438);   // 0666
    if fd < 0 {
        let _ = failOs();
        return mem.null<File>();
    }
    // a+ reads from the start and writes at the end
    if (flags & 3) == 1 && (flags & 1024) != 0 { let _ = fs.c_lseek(fd, 0, 2); }
    newFile(fd, flags)
}

// tmpfile: an open file with no name (on Windows its name stays).
fn tmpfile() : *File unsafe {
    let dir = os.env("TMPDIR") ?? os.env("TEMP") ?? "/tmp";
    let n = core.static<int>("crt.tmpfile.n");
    for i in 0..100 {
        n[0] += 1;
        let path = "{dir}/tmpf-{os.pid()}-{core.nowNanos()}-{n[0]}";
        let fd = fs.sysOpen(path, hostOpenFlags(2 | 64 | 128), 384);   // 0600
        if fd >= 0 {
            let _ = fs.sysUnlink(path);
            return newFile(fd, 2);
        }
    }
    let _ = failOs();
    mem.null<File>()
}

fn fclose(*File f) : i32 unsafe {
    if mem.isNull(f) { return -1; }
    if !mem.isNull(f[0].memPtr) {
        memSync(f);
        free(mem.cast<u8>(f));
        return 0;
    }
    let rc = fflush(f);
    for i in 0..3 {
        if f == stdFile(i) { return rc; }
    }
    forgetFile(f);
    let shut = close(f[0].fd);
    free(f[0].buf);
    free(mem.cast<u8>(f));
    rc != 0 ? rc : shut
}

fn fread(*u8 p, u64 size, u64 n, *File f) : u64 unsafe {
    let want = core.bitcast<i64>(size * n);
    if want <= 0 { return 0; }
    var got = i64(0);
    while got < want {
        let to = mem.offset(p, got);
        let held = f[0].reading ? f[0].len - f[0].pos : i64(0);
        if held > 0 {
            let k = held < want - got ? held : want - got;
            let _ = memcpy(to, mem.offset(f[0].buf, f[0].pos), u64(k));
            f[0].pos += k;
            got += k;
        } else if want - got >= FILE_BUF {
            // much: straight to the program
            if f[0].reading {
                f[0].pos = 0;
                f[0].len = 0;
            }
            let k = fileRead(f, to, want - got);
            if k == 0 { break; }
            got += k;
        } else if !fileFill(f) {
            break;
        }
    }
    u64(got) / size
}

fn fgetc(*File f) : i32 unsafe {
    if !(f[0].reading && f[0].pos < f[0].len) && !fileFill(f) { return -1; }
    let c = f[0].buf[f[0].pos];
    f[0].pos += 1;
    i32(c)
}

fn getc(*File f) : i32 unsafe { fgetc(f) }
fn getchar() : i32 unsafe { fgetc(stdin()[0]) }

fn fseek(*File f, i64 off, i32 whence) : i32 unsafe {
    if !mem.isNull(f[0].memPtr) { return fail(29); }
    if whence < 0 || whence > 2 || (whence == 0 && off < 0) { return fail(22); }
    var by = off;
    if f[0].reading && whence == 1 {
        let at = f[0].pos + off;
        if at >= 0 && at <= f[0].len {
            f[0].pos = at;
            f[0].eof = 0;
            return 0;
        }
        by += f[0].pos - f[0].len;
    } else if f[0].writing && fflush(f) != 0 {
        return -1;
    }
    if lseek(f[0].fd, by, whence) < 0 { return -1; }
    f[0].reading = false;
    f[0].pos = 0;
    f[0].len = 0;
    f[0].eof = 0;
    0
}

fn ftell(*File f) : i64 unsafe {
    if !mem.isNull(f[0].memPtr) { return f[0].len; }
    // what waits goes to the file's end, wherever the file is now
    if f[0].append && f[0].writing && fflush(f) != 0 { return -1; }
    let at = lseek(f[0].fd, 0, 1);
    if at < 0 { return -1; }
    if f[0].reading { return at - (f[0].len - f[0].pos); }
    f[0].writing ? at + f[0].len : at
}

// memSync gives an open_memstream's text, NUL-terminated, to its owner.
fn memSync(*File f) unsafe {
    if mem.isNull(f[0].buf) || f[0].cap < f[0].len + 1 {
        let nc = f[0].len + 1 > FILE_BUF ? f[0].len + 1 : FILE_BUF;
        f[0].buf = realloc(f[0].buf, u64(nc));
        f[0].cap = nc;
    }
    f[0].buf[f[0].len] = 0;
    f[0].memPtr[0] = mem.cast<i8>(f[0].buf);
    f[0].memSize[0] = u64(f[0].len);
}

fn open_memstream(**i8 ptr, *u64 size) : *File unsafe {
    let f = mem.cast<File>(calloc(1, u64(sizeof(File))));
    f[0] = File {};
    f[0].writing = true;
    f[0].canWrite = true;
    f[0].memPtr = ptr;
    f[0].memSize = size;
    f[0].cap = FILE_BUF;
    f[0].buf = malloc(u64(FILE_BUF));
    memSync(f);
    f
}

// fdopen makes a stream of an open descriptor; fclose closes it.
fn fdopen(i32 fd, *i8 mode) : *File unsafe {
    let flags = modeFlags(mode);
    if fd < 0 || flags < 0 {
        let _ = fail(fd < 0 ? i32(9) : 22);
        return mem.null<File>();
    }
    newFile(fd, flags)
}

// fileno gives a stream's descriptor; open_memstream's have none: -1 with
// EBADF.
fn fileno(*File f) : i32 unsafe { f[0].fd >= 0 ? f[0].fd : fail(9) }

// ---------------------------------------------------------------- zlib.h

// ZStream mirrors zlib.h's z_stream. zalloc, zfree and opaque are kept but
// not used: the state comes from malloc.
struct ZStream {
    *u8 next_in = mem.null<u8>();
    u32 avail_in = 0;
    u64 total_in = 0;
    *u8 next_out = mem.null<u8>();
    u32 avail_out = 0;
    u64 total_out = 0;
    *i8 msg = mem.null<i8>();
    *u8 state = mem.null<u8>();
    *u8 zalloc = mem.null<u8>();
    *u8 zfree = mem.null<u8>();
    *u8 opaque = mem.null<u8>();
    i32 data_type = 0;
    u64 adler = 0;
    u64 reserved = 0;
}

// ZState is a stream's state, in a malloc block. deflate keeps all the
// input and compresses it at Z_FINISH; inflate keeps the input until it
// holds the whole stream, then decodes it. Each gives its output in the
// pieces that avail_out lets through.
struct ZState {
    i32 kind = 0;      // 1 deflate, 2 inflate
    i32 level = 6;
    i32 format = 1;    // 0 raw, 1 zlib, 2 gzip, 3 zlib or gzip (inflate)
    i32 ended = 0;     // the output is made
    *u8 inBuf = mem.null<u8>();
    i64 inLen = 0;
    i64 inCap = 0;
    *u8 outBuf = mem.null<u8>();
    i64 outLen = 0;
    i64 outPos = 0;
}

const Z_OK = 0i32;
const Z_STREAM_END = 1i32;
const Z_STREAM_ERROR = -2i32;
const Z_DATA_ERROR = -3i32;
const Z_MEM_ERROR = -4i32;
const Z_BUF_ERROR = -5i32;

fn zState(*ZStream s) : *ZState unsafe { mem.isNull(s) ? mem.null<ZState>() : mem.cast<ZState>(s[0].state) }

fn zFormat(zdeflate.Format f) : i32 {
    match f {
        Raw => 0i32,
        Zlib => 1i32,
        Gzip => 2i32,
    }
}

fn zFormatOf(i32 f) : zdeflate.Format {
    f == 0 ? zdeflate.Format.Raw : f == 2 ? zdeflate.Format.Gzip : zdeflate.Format.Zlib
}

// zBytes copies n bytes at p into a list.
fn zBytes(*u8 p, i64 n) : List<u8> unsafe {
    var l = List<u8>.withCapacity(int(n));
    for i in 0..n { ref l.push(p[i]); }
    l
}

// zSetOut makes a list the state's output.
fn zSetOut(*ZState st, view List<u8> out) unsafe {
    free(st[0].outBuf);
    let n = out.len();
    st[0].outBuf = malloc(u64(n + 1));
    if n > 0 { let _ = memcpy(st[0].outBuf, out.asSlice().data(), u64(n)); }
    st[0].outLen = n;
    st[0].outPos = 0;
    st[0].ended = 1;
}

// zIn takes all of next_in into the state.
fn zIn(*ZState st, *ZStream s) unsafe {
    let n = i64(s[0].avail_in);
    if n == 0 { return; }
    if st[0].inLen + n > st[0].inCap {
        var c = st[0].inCap < 4096 ? i64(4096) : st[0].inCap;
        while c < st[0].inLen + n { c *= 2; }
        st[0].inBuf = realloc(st[0].inBuf, u64(c));
        st[0].inCap = c;
    }
    let _ = memcpy(mem.offset(st[0].inBuf, st[0].inLen), s[0].next_in, u64(n));
    st[0].inLen += n;
    s[0].next_in = mem.offset(s[0].next_in, n);
    s[0].avail_in = 0;
    s[0].total_in += u64(n);
}

// zOut gives as much output as avail_out takes; true when all is given.
fn zOut(*ZState st, *ZStream s) : bool unsafe {
    var n = st[0].outLen - st[0].outPos;
    if n > i64(s[0].avail_out) { n = i64(s[0].avail_out); }
    if n > 0 {
        let _ = memcpy(s[0].next_out, mem.offset(st[0].outBuf, st[0].outPos), u64(n));
        s[0].next_out = mem.offset(s[0].next_out, n);
        s[0].avail_out -= u32(n);
        s[0].total_out += u64(n);
        st[0].outPos += n;
    }
    st[0].outPos == st[0].outLen
}

fn zNew(*ZStream s, i32 kind, i32 level, i32 format) : i32 unsafe {
    if mem.isNull(s) { return Z_STREAM_ERROR; }
    let st = mem.cast<ZState>(calloc(1, u64(sizeof(ZState))));
    if mem.isNull(st) { return Z_MEM_ERROR; }
    st[0] = ZState { kind: kind, level: level, format: format };
    s[0].state = mem.cast<u8>(st);
    s[0].total_in = 0;
    s[0].total_out = 0;
    s[0].msg = mem.null<i8>();
    s[0].adler = format == 2 ? u64(0) : u64(1);
    Z_OK
}

fn zEnd(*ZStream s, i32 kind) : i32 unsafe {
    let st = zState(s);
    if mem.isNull(st) || st[0].kind != kind { return Z_STREAM_ERROR; }
    free(st[0].inBuf);
    free(st[0].outBuf);
    free(mem.cast<u8>(st));
    s[0].state = mem.null<u8>();
    Z_OK
}

fn zReset(*ZStream s, i32 kind) : i32 unsafe {
    let st = zState(s);
    if mem.isNull(st) || st[0].kind != kind { return Z_STREAM_ERROR; }
    st[0].inLen = 0;
    st[0].outLen = 0;
    st[0].outPos = 0;
    st[0].ended = 0;
    s[0].total_in = 0;
    s[0].total_out = 0;
    s[0].adler = st[0].format == 2 ? u64(0) : u64(1);
    Z_OK
}

// windowBits: 8..15 zlib, -8..-15 raw, 16 + n gzip, 32 + n (inflate) either.
fn zBits(i32 bits, bool inflating) : i32 {
    if bits < 0 { return bits >= -15 && bits <= -8 ? 0i32 : -1i32; }
    if bits >= 32 { return inflating && bits <= 47 ? 3i32 : -1i32; }
    if bits >= 16 { return bits <= 31 ? 2i32 : -1i32; }
    bits == 0 && inflating || bits >= 8 && bits <= 15 ? 1i32 : -1i32
}

fn deflateInit2(*ZStream s, i32 level, i32 method, i32 bits, i32 memLevel, i32 strategy) : i32 unsafe {
    let f = zBits(bits, false);
    if f < 0 || method != 8 || level < -1 || level > 9 || memLevel < 1 || memLevel > 9 { return Z_STREAM_ERROR; }
    zNew(s, 1, level < 0 ? 6i32 : level, f)
}

fn deflate(*ZStream s, i32 flush) : i32 unsafe {
    let st = zState(s);
    if mem.isNull(st) || st[0].kind != 1 { return Z_STREAM_ERROR; }
    if st[0].ended == 0 {
        zIn(st, s);
        if flush != 4 { return Z_OK; }   // only Z_FINISH makes output
        let data = zBytes(st[0].inBuf, st[0].inLen);
        zSetOut(st, zdeflate.compress(data, int(st[0].level), zFormatOf(st[0].format)));
        let p = st[0].inBuf;
        let n = int(st[0].inLen);
        if st[0].format == 1 { s[0].adler = u64(zdeflate.adler32Raw(1, p, n)); }
        if st[0].format == 2 { s[0].adler = u64(zdeflate.crc32Raw(0, p, n)); }
    }
    if zOut(st, s) { return Z_STREAM_END; }
    s[0].avail_out == 0 ? Z_OK : Z_BUF_ERROR
}

fn deflateEnd(*ZStream s) : i32 unsafe { zEnd(s, 1) }
fn deflateReset(*ZStream s) : i32 unsafe { zReset(s, 1) }

fn inflateInit2(*ZStream s, i32 bits) : i32 unsafe {
    let f = zBits(bits, true);
    if f < 0 { return Z_STREAM_ERROR; }
    zNew(s, 2, 0, f)
}

fn inflate(*ZStream s, i32 flush) : i32 unsafe {
    let st = zState(s);
    if mem.isNull(st) || st[0].kind != 2 { return Z_STREAM_ERROR; }
    if st[0].ended == 0 {
        let got = s[0].avail_in > 0;
        zIn(st, s);
        var f = st[0].format;
        if f == 3 { f = st[0].inLen >= 2 && st[0].inBuf[0] == 0x1f && st[0].inBuf[1] == 0x8b ? 2i32 : 1i32; }
        let data = zBytes(st[0].inBuf, st[0].inLen);
        match zdeflate.decompress(data, zFormatOf(f)) {
            Ok(out) => {
                zSetOut(st, out);
                let p = st[0].outBuf;
                let n = int(st[0].outLen);
                if f == 1 { s[0].adler = u64(zdeflate.adler32Raw(1, p, n)); }
                if f == 2 { s[0].adler = u64(zdeflate.crc32Raw(0, p, n)); }
            },
            Err(e) => {
                match e {
                    TooShort => { return got ? Z_OK : Z_BUF_ERROR; },
                    BadData => {
                        s[0].msg = mem.cast<i8>(core.strData("invalid compressed data\0"));
                        return Z_DATA_ERROR;
                    },
                }
            },
        }
    }
    if zOut(st, s) { return Z_STREAM_END; }
    s[0].avail_out == 0 ? Z_OK : Z_BUF_ERROR
}

fn inflateEnd(*ZStream s) : i32 unsafe { zEnd(s, 2) }
fn inflateReset(*ZStream s) : i32 unsafe { zReset(s, 2) }

fn compress2(*u8 dst, *u64 dstLen, *u8 src, u64 srcLen, i32 level) : i32 unsafe {
    if level < -1 || level > 9 { return Z_STREAM_ERROR; }
    let out = zdeflate.compress(zBytes(src, i64(srcLen)), level < 0 ? 6 : int(level), zdeflate.Format.Zlib);
    if u64(out.len()) > dstLen[0] { return Z_BUF_ERROR; }
    if out.len() > 0 { let _ = memcpy(dst, out.asSlice().data(), u64(out.len())); }
    dstLen[0] = u64(out.len());
    Z_OK
}

fn uncompress(*u8 dst, *u64 dstLen, *u8 src, u64 srcLen) : i32 unsafe {
    match zdeflate.decompress(zBytes(src, i64(srcLen)), zdeflate.Format.Zlib) {
        Ok(out) => {
            if u64(out.len()) > dstLen[0] { return Z_BUF_ERROR; }
            if out.len() > 0 { let _ = memcpy(dst, out.asSlice().data(), u64(out.len())); }
            dstLen[0] = u64(out.len());
            Z_OK
        },
        Err(e) => Z_DATA_ERROR,
    }
}

fn crc32_z(u64 crc, *u8 p, u64 n) : u64 unsafe {
    if mem.isNull(p) { return 0; }
    u64(zdeflate.crc32Raw(u32.wrap(crc), p, int(n)))
}

fn crc32(u64 crc, *u8 p, u32 n) : u64 unsafe { crc32_z(crc, p, u64(n)) }

fn adler32_z(u64 adler, *u8 p, u64 n) : u64 unsafe {
    if mem.isNull(p) { return 1; }
    u64(zdeflate.adler32Raw(u32.wrap(adler), p, int(n)))
}

fn adler32(u64 adler, *u8 p, u32 n) : u64 unsafe { adler32_z(adler, p, u64(n)) }

// GzFile is a gzip file. One opened for writing keeps what is written and
// writes it, as one gzip member, at gzclose; one opened for reading reads
// and decodes the whole file at once (a file that is not gzip is read as
// it is, as zlib does).
struct GzFile {
    i32 writing = 0;
    i32 append = 0;
    i32 fd = -1;
    i32 level = 6;
    i32 eof = 0;
    *i8 path = mem.null<i8>();
    *u8 buf = mem.null<u8>();
    i64 len = 0;
    i64 cap = 0;
    i64 pos = 0;
}

fn gzMode(*i8 mode, *GzFile g) unsafe {
    let m = mem.cast<u8>(mode);
    var i = 0;
    while m[i] != 0 {
        let c = m[i];
        if c == 119 { g[0].writing = 1; }
        if c == 97 { g[0].writing = 1; g[0].append = 1; }
        if c >= 48 && c <= 57 { g[0].level = i32(c - 48); }
        i += 1;
    }
}

// gzLoad takes the bytes read for a file, decoded when they are gzip.
fn gzLoad(*GzFile g, view List<u8> raw) : bool unsafe {
    var data = raw.clone();
    if raw.len() >= 2 && raw[0] == 0x1f && raw[1] == 0x8b {
        match zdeflate.decompress(raw, zdeflate.Format.Gzip) {
            Ok(v) => { data = v; },
            Err(e) => { return false; },
        }
    }
    let n = data.len();
    g[0].buf = malloc(u64(n + 1));
    if n > 0 { let _ = memcpy(g[0].buf, data.asSlice().data(), u64(n)); }
    g[0].len = n;
    true
}

fn gzopen(*i8 path, *i8 mode) : *GzFile unsafe {
    let g = mem.cast<GzFile>(calloc(1, u64(sizeof(GzFile))));
    g[0] = GzFile {};
    gzMode(mode, g);
    if g[0].writing != 0 {
        g[0].path = strdup(path);
        return g;
    }
    let ok = match fs.read(cstr(path)) {
        Ok(bytes) => gzLoad(g, bytes),
        Err(e) => {
            let _ = failOs();
            false
        },
    };
    if !ok {
        free(mem.cast<u8>(g));
        return mem.null<GzFile>();
    }
    g
}

fn gzdopen(i32 fd, *i8 mode) : *GzFile unsafe {
    if fd < 0 { return mem.null<GzFile>(); }
    let g = mem.cast<GzFile>(calloc(1, u64(sizeof(GzFile))));
    g[0] = GzFile {};
    gzMode(mode, g);
    g[0].fd = fd;
    if g[0].writing != 0 { return g; }
    var List<u8> raw = List<u8>();
    var [4096]u8 chunk = [0; 4096];
    loop {
        let k = read(fd, mem.addr(chunk), 4096);
        if k <= 0 { break; }
        for i in 0..k { ref raw.push(chunk[i]); }
    }
    let _ = close(fd);
    g[0].fd = -1;
    if !gzLoad(g, raw) {
        free(mem.cast<u8>(g));
        return mem.null<GzFile>();
    }
    g
}

fn gzwrite(*GzFile g, *u8 p, u32 n) : i32 unsafe {
    if mem.isNull(g) || g[0].writing == 0 { return 0; }
    let k = i64(n);
    if g[0].len + k > g[0].cap {
        var c = g[0].cap < 4096 ? i64(4096) : g[0].cap;
        while c < g[0].len + k { c *= 2; }
        g[0].buf = realloc(g[0].buf, u64(c));
        g[0].cap = c;
    }
    if k > 0 { let _ = memcpy(mem.offset(g[0].buf, g[0].len), p, u64(k)); }
    g[0].len += k;
    i32(n)
}

fn gzputs(*GzFile g, *i8 s) : i32 unsafe { gzwrite(g, mem.cast<u8>(s), u32(strlen(s))) }

fn gzputc(*GzFile g, i32 c) : i32 unsafe {
    var u8 b = u8.wrap(c);
    gzwrite(g, mem.addr(b), 1) == 1 ? i32(b) : -1i32
}

fn gzread(*GzFile g, *u8 p, u32 n) : i32 unsafe {
    if mem.isNull(g) || g[0].writing != 0 { return -1; }
    var k = g[0].len - g[0].pos;
    if k > i64(n) { k = i64(n); }
    if k > 0 { let _ = memcpy(p, mem.offset(g[0].buf, g[0].pos), u64(k)); }
    g[0].pos += k;
    if g[0].pos >= g[0].len { g[0].eof = 1; }
    i32(k)
}

fn gzgetc(*GzFile g) : i32 unsafe {
    var u8 b = 0;
    gzread(g, mem.addr(b), 1) == 1 ? i32(b) : -1i32
}

fn gzgets(*GzFile g, *i8 out, i32 n) : *i8 unsafe {
    if n <= 0 { return mem.null<i8>(); }
    let o = mem.cast<u8>(out);
    var i = 0;
    while i < int(n) - 1 {
        let c = gzgetc(g);
        if c < 0 { break; }
        o[i] = u8(c);
        i += 1;
        if c == 10 { break; }
    }
    if i == 0 { return mem.null<i8>(); }
    o[i] = 0;
    out
}

fn gzeof(*GzFile g) : i32 unsafe { g[0].eof }

// gzflush writes nothing yet: the data goes out at gzclose.
fn gzflush(*GzFile g, i32 flush) : i32 unsafe { mem.isNull(g) ? Z_STREAM_ERROR : Z_OK }

fn gzclose(*GzFile g) : i32 unsafe {
    if mem.isNull(g) { return Z_STREAM_ERROR; }
    var rc = Z_OK;
    if g[0].writing != 0 {
        let out = zdeflate.compress(zBytes(g[0].buf, g[0].len), int(g[0].level), zdeflate.Format.Gzip);
        if g[0].fd >= 0 {
            if !writeAll(g[0].fd, out.asSlice().data(), out.len()) { rc = -1; }
            let _ = close(g[0].fd);
        } else {
            var List<u8> all = List<u8>();
            if g[0].append != 0 {
                match fs.read(cstr(g[0].path)) {
                    Ok(v) => { all = v; },
                    Err(e) => {},
                }
            }
            for b in out { ref all.push(b); }
            match fs.writeBytes(cstr(g[0].path), all) {
                Ok(v) => {},
                Err(e) => { rc = -1; },
            }
            free(mem.cast<u8>(g[0].path));
        }
    }
    free(g[0].buf);
    free(mem.cast<u8>(g));
    rc
}

fn gzerror(*GzFile g, *i32 errnum) : *i8 unsafe {
    if !mem.isNull(errnum) { errnum[0] = 0; }
    mem.cast<i8>(core.strData("\0"))
}

// ---------------------------------------------------------------- scanf

// Scan is the input of the scanf family: a string, or the rest of a
// stream's buffer.
struct Scan {
    *u8 p = mem.null<u8>();
    i64 n = 0;
    i64 i = 0;
}

fn scanPeek(view Scan sc) : i32 unsafe { sc.i < sc.n ? i32(sc.p[sc.i]) : -1 }

fn scanSpace(ref Scan sc) unsafe {
    while sc.i < sc.n && isspace(i32(sc.p[sc.i])) != 0 { sc.i += 1; }
}

fn scanDigit(i32 c) : i32 {
    if c >= 48 && c <= 57 { return c - 48; }
    if c >= 97 && c <= 122 { return c - 87; }
    if c >= 65 && c <= 90 { return c - 55; }
    99
}

// scanStore writes v as an integer of the size the length modifier names.
fn scanStore(*u8 dst, i32 size, u64 v) unsafe {
    if size == 1 { dst[0] = u8.wrap(v); return; }
    if size == 2 { mem.cast<u16>(dst)[0] = u16.wrap(v); return; }
    if size == 4 { mem.cast<u32>(dst)[0] = u32.wrap(v); return; }
    mem.cast<u64>(dst)[0] = v;
}

// vscan is the scanf family's engine: %d %i %u %o %x %X %p %f %e %g %a %s
// %c %[set] %n %%, with widths, * and the hh h l ll j z t L modifiers.
fn vscan(ref Scan sc, *i8 fmt0, *VaList ap) : i32 unsafe {
    let fmt = mem.cast<u8>(fmt0);
    var k = 0;
    var count = 0i32;
    loop {
        let c = fmt[k];
        if c == 0 { break; }
        if isspace(i32(c)) != 0 {
            scanSpace(ref sc);
            k += 1;
            continue;
        }
        if c != 37 || fmt[k + 1] == 37 {
            if c == 37 { k += 1; scanSpace(ref sc); }
            if scanPeek(sc) != i32(fmt[k]) { return count == 0 && sc.i >= sc.n ? -1 : count; }
            sc.i += 1;
            k += 1;
            continue;
        }
        k += 1;
        var skip = false;
        if fmt[k] == 42 { skip = true; k += 1; }
        var width = i64(0);
        while fmt[k] >= 48 && fmt[k] <= 57 { width = width * 10 + i64(fmt[k] - 48); k += 1; }
        var size = 4i32;
        var isLong = false;
        loop {
            let m = fmt[k];
            if m == 104 { size = size == 2 ? 1i32 : 2i32; k += 1; continue; }
            if m == 108 || m == 106 || m == 122 || m == 116 || m == 76 || m == 113 { size = 8; isLong = true; k += 1; continue; }
            break;
        }
        let conv = fmt[k];
        k += 1;
        if conv == 110 {   // %n
            if !skip { scanStore(vaPtr(ap), size, u64(sc.i)); }
            continue;
        }
        if conv != 99 && conv != 91 { scanSpace(ref sc); }
        if sc.i >= sc.n { return count == 0 ? -1 : count; }
        let lim = width > 0 ? width : i64.max;
        if conv == 100 || conv == 105 || conv == 117 || conv == 111 || conv == 120 || conv == 88 || conv == 112 {
            var base = conv == 111 ? 8i32 : conv == 120 || conv == 88 || conv == 112 ? 16i32 : conv == 105 ? 0i32 : 10i32;
            let start = sc.i;
            var used = i64(0);
            var neg = false;
            let s0 = scanPeek(sc);
            if (s0 == 45 || s0 == 43) && used < lim { neg = s0 == 45; sc.i += 1; used += 1; }
            if (base == 16 || base == 0) && scanPeek(sc) == 48 && used + 1 < lim && sc.i + 1 < sc.n && (sc.p[sc.i + 1] | 32) == 120 {
                sc.i += 2;
                used += 2;
                base = 16;
            } else if base == 0 {
                base = scanPeek(sc) == 48 ? 8i32 : 10i32;
            }
            var v = u64(0);
            var any = false;
            while used < lim && sc.i < sc.n {
                let d = scanDigit(i32(sc.p[sc.i]));
                if d >= base { break; }
                v = v * u64(base) + u64(d);
                any = true;
                sc.i += 1;
                used += 1;
            }
            if !any && !(base == 16 && sc.i > start + 1) && !(base == 8 && sc.p[start] == 48) {
                sc.i = start;
                return count;
            }
            if neg { v = 0 - v; }
            if conv == 112 { size = 8; }
            if !skip {
                scanStore(vaPtr(ap), size, v);
                count += 1;
            }
            continue;
        }
        if conv == 102 || conv == 101 || conv == 103 || conv == 69 || conv == 71 || conv == 97 || conv == 70 || conv == 65 {
            var [64]u8 tmp = [0; 64];
            var t = 0;
            let maxw = lim < 63 ? lim : i64(63);
            while i64(t) < maxw && sc.i + i64(t) < sc.n {
                let ch = sc.p[sc.i + i64(t)];
                if isspace(i32(ch)) != 0 { break; }
                tmp[t] = ch;
                t += 1;
            }
            tmp[t] = 0;
            var end = mem.null<i8>();
            let v = strtod(mem.cast<i8>(mem.addr(tmp)), mem.addr(end));
            let took = core.bitcast<i64>(mem.cast<u8>(end)) - core.bitcast<i64>(mem.addr(tmp));
            if took <= 0 { return count; }
            sc.i += took;
            if !skip {
                let dst = vaPtr(ap);
                if isLong { mem.cast<f64>(dst)[0] = v; } else { mem.cast<f32>(dst)[0] = f32(v); }
                count += 1;
            }
            continue;
        }
        if conv == 115 || conv == 99 || conv == 91 {
            var List<bool> set = List<bool>();
            var negSet = false;
            if conv == 91 {
                for i in 0..256 { ref set.push(false); }
                if fmt[k] == 94 { negSet = true; k += 1; }
                if fmt[k] == 93 { set[93] = true; k += 1; }
                while fmt[k] != 0 && fmt[k] != 93 {
                    if fmt[k + 1] == 45 && fmt[k + 2] != 93 && fmt[k + 2] != 0 {
                        for ch in int(fmt[k])..=int(fmt[k + 2]) { set[ch] = true; }
                        k += 3;
                    } else {
                        set[int(fmt[k])] = true;
                        k += 1;
                    }
                }
                if fmt[k] == 93 { k += 1; }
            }
            let cap = conv == 99 ? (width > 0 ? width : i64(1)) : lim;
            let dst = skip ? mem.null<u8>() : vaPtr(ap);
            var t = i64(0);
            while t < cap && sc.i < sc.n {
                let ch = sc.p[sc.i];
                if conv == 115 && isspace(i32(ch)) != 0 { break; }
                if conv == 91 && set[int(ch)] == negSet { break; }
                if !skip { dst[t] = ch; }
                t += 1;
                sc.i += 1;
            }
            if t == 0 || (conv == 99 && t < cap) { return count; }
            if !skip {
                if conv != 99 { dst[t] = 0; }
                count += 1;
            }
            continue;
        }
        return count;
    }
    count
}

fn vsscanf(*i8 s, *i8 fmt, VaList ap0) : i32 unsafe {
    var ap = ap0;
    var sc = Scan { p: mem.cast<u8>(s), n: core.bitcast<i64>(strlen(s)) };
    vscan(ref sc, fmt, mem.addr(ap))
}

fn sscanf(*i8 s, *i8 fmt, *Va args, i64 n) : i32 unsafe { vsscanf(s, fmt, vaListOf(args, n)) }

// vfscanf reads ahead no more than the format takes, but for a buffer: when
// the text at hand ends inside it, it reads more and begins again.
fn vfscanf(*File f, *i8 fmt, VaList ap0) : i32 unsafe {
    if !(f[0].reading && f[0].pos < f[0].len) && !fileFill(f) { return -1; }
    loop {
        var ap = ap0;
        var sc = Scan { p: mem.offset(f[0].buf, f[0].pos), n: f[0].len - f[0].pos };
        let r = vscan(ref sc, fmt, mem.addr(ap));
        if sc.i < sc.n || f[0].eof != 0 || f[0].err != 0 {
            f[0].pos += sc.i;
            return r;
        }
        if f[0].pos > 0 {
            let _ = memmove(f[0].buf, mem.offset(f[0].buf, f[0].pos), u64(sc.n));
            f[0].pos = 0;
            f[0].len = sc.n;
        }
        if f[0].cap - f[0].len < FILE_BUF / 2 {
            f[0].cap *= 2;
            f[0].buf = realloc(f[0].buf, u64(f[0].cap));
        }
        f[0].len += fileRead(f, mem.offset(f[0].buf, f[0].len), f[0].cap - f[0].len);
    }
}

fn fscanf(*File f, *i8 fmt, *Va args, i64 n) : i32 unsafe { vfscanf(f, fmt, vaListOf(args, n)) }
fn ferror(*File f) : i32 unsafe { f[0].err }
fn feof(*File f) : i32 unsafe { f[0].eof }

fn clearerr(*File f) unsafe {
    f[0].err = 0;
    f[0].eof = 0;
}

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
        let _ = fileWrite(o.f, p, k);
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

// cFloat is a (finite, not negative) by the printf conversion spec, through
// core's exact float formatting.
fn cFloat(view str spec, int prec, f64 a) : str unsafe {
    var [64]u8 small = [0; 64];
    let n = int(core.fmtFloatC(mem.addr(small[0]), 64, core.strData(spec), i32.wrap(prec), a));
    if n < 64 { return strFromBytes(mem.addr(small[0]), n); }
    let big = malloc(u64(n + 1));
    let _ = core.fmtFloatC(big, n + 1, core.strData(spec), i32.wrap(prec), a);
    let s = strFromBytes(big, n);
    free(big);
    s
}

// cutDigits: the first n of the decimal digits ds (0 or fewer: none), one
// more in the last place when up and a digit after them is not 0. A carry
// out of the first digit makes the text a digit longer.
fn cutDigits(view str ds, int n, bool up) : str {
    var out = List<u8>();
    for i in 0..max(n, 0) { ref out.push(i < ds.len() ? ds.byteAt(i) : u8(48)); }
    var more = false;
    for i in max(n, 0)..ds.len() {
        if ds.byteAt(i) != 48 { more = true; break; }
    }
    if !up || !more { return digitText(out); }
    var i = out.len() - 1;
    while i >= 0 && out[i] == 57 { out[i] = 48; i -= 1; }
    if i >= 0 { out[i] += 1; } else { ref out.insert(0, 49); }
    digitText(out)
}

fn digitText(view List<u8> ds) : str unsafe { ds.len() == 0 ? "" : strFromBytes(ds.asSlice().data(), ds.len()) }

// directedFloat is a by %f, %e or %g (conv) in a rounding mode other than
// to nearest: up is away from zero, else toward it. Every digit of an f64
// is in its %.766e.
fn directedFloat(int conv, int prec, f64 a, bool up) : str {
    let all = cFloat("%.*e\0", 766, a);
    let e = all.find("e") ?? all.len();
    let ds = "{all.sub(0, 1)}{all.sub(2, e)}";
    let ex = all.sub(e + 1, all.len()).parseInt().or(0);
    if conv == 102 {
        // the digits before the point and prec after it; a number below the
        // last place has none, and is 0 or one unit there
        let k = cutDigits(ds, ex + 1 + prec, up);
        let t = k.len() <= prec ? "{"0".repeat(prec + 1 - k.len())}{k}" : k;
        let p = t.len() - prec;
        return prec == 0 ? t : "{t.sub(0, p)}.{t.sub(p, t.len())}";
    }
    let sig = conv == 103 ? max(prec, 1) : prec + 1;
    var k = cutDigits(ds, sig, up);
    var x = ex;
    if k.len() > sig {
        k = k.sub(0, sig);
        x += 1;
    }
    var body = "";
    if conv == 103 {
        if x >= -4 && x < sig {
            body = x < 0 ? "0.{"0".repeat(-x - 1)}{k}" : x + 1 == sig ? k : "{k.sub(0, x + 1)}.{k.sub(x + 1, sig)}";
            return trimZeros(body);
        }
        body = trimZeros(sig == 1 ? k : "{k.sub(0, 1)}.{k.sub(1, sig)}");
    } else {
        body = sig == 1 ? k : "{k.sub(0, 1)}.{k.sub(1, sig)}";
    }
    let ax = x.abs();
    "{body}e{x < 0 ? "-" : "+"}{ax < 10 ? "0" : ""}{ax}"
}

fn trimZeros(view str s) : str {
    if !s.contains(".") { return s; }
    var n = s.len();
    while s.byteAt(n - 1) == 48 { n -= 1; }
    if s.byteAt(n - 1) == 46 { n -= 1; }
    s.sub(0, n)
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
            let mode = fegetround();
            body = mode == 0 ? cFloat(spec, prec, a) : directedFloat(k, prec, a, mode == (neg ? i32(0x400) : i32(0x800)));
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
    let ns = clockNanos(clk);
    ts[0].tv_sec = ns / 1000000000;
    ts[0].tv_nsec = ns % 1000000000;
    0
}

// clockNanos reads clock clk: CLOCK_REALTIME (0, and its coarse form 5)
// is the time of day, every other clock the monotonic one.
fn clockNanos(i32 clk) : int unsafe { clk == 0 || clk == 5 ? core.unixNanos() : core.nowNanos() }

fn clock_getres(i32 clk, *Timespec ts) : i32 unsafe {
    if !mem.isNull(ts) {
        ts[0].tv_sec = 0;
        ts[0].tv_nsec = 1;
    }
    0
}

fn nanosleep(*Timespec req, *Timespec rem) : i32 unsafe {
    let ns = req[0].tv_sec * 1000000000 + req[0].tv_nsec;
    if ns > 0 { let _ = core.sleep(ns.ns); }
    if !mem.isNull(rem) {
        rem[0].tv_sec = 0;
        rem[0].tv_nsec = 0;
    }
    0
}

fn clock_nanosleep(i32 clk, i32 flags, *Timespec req, *Timespec rem) : i32 unsafe {
    var ns = req[0].tv_sec * 1000000000 + req[0].tv_nsec;
    if (flags & 1) != 0 { ns -= clockNanos(clk); }
    if ns > 0 { let _ = core.sleep(ns.ns); }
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

// ---------------------------------------------------------------- atomics

// The GCC __atomic and __sync builtins (and stdatomic.h on them), as bic
// c2bi writes them: on objects of 1, 2, 4 or 8 bytes, every one
// sequentially consistent. The machine's atomics work on aligned 8-byte
// words, so a smaller object is changed by swapping in its whole word,
// with its own bytes changed and the others as they were (the object is
// aligned, so it never spans two words). An operation is on the object's
// bytes as a u64 ("bits"): the low sizeof(T) bytes, zeros above.

const ATOMIC_XCHG = 6;

fn atomicMask(int sz) : u64 { sz >= 8 ? u64.max : (u64(1) << u64(sz * 8)) - u64(1) }

fn atomicToBits<T>(T v) : u64 unsafe {
    var u64 w = 0;
    mem.cast<T>(mem.addr(w))[0] = v;
    w
}

fn atomicFromBits<T>(u64 w) : T unsafe {
    var x = w;
    mem.cast<T>(mem.addr(x))[0]
}

// atomicApply: op (0 add, 1 sub, 2 and, 3 or, 4 xor, 5 nand, ATOMIC_XCHG)
// on old and v.
fn atomicApply(int op, u64 old, u64 v) : u64 {
    match op {
        0 => old + v,
        1 => old - v,
        2 => old & v,
        3 => old | v,
        4 => old ^ v,
        5 => ~(old & v),
        _ => v,
    }
}

fn atomicLoadBits(*u8 p, int sz) : u64 unsafe {
    if sz == 8 { return core.bitcast<u64>(core.atomicLoad(mem.cast<int>(p))); }
    let a = core.bitcast<int>(p);
    let w = core.bitcast<u64>(core.atomicLoad(core.bitcast<*int>(a & -8)));
    (w >> u64((a & 7) * 8)) & atomicMask(sz)
}

// atomicRmwBits sets the object to op(old, v) and returns old.
fn atomicRmwBits(*u8 p, int sz, int op, u64 v) : u64 unsafe {
    if sz == 8 {
        let q = mem.cast<int>(p);
        if op == ATOMIC_XCHG { return core.bitcast<u64>(core.atomicXchg(q, core.bitcast<int>(v))); }
        if op == 0 { return core.bitcast<u64>(core.atomicAdd(q, core.bitcast<int>(v))); }
        loop {
            let w = core.atomicLoad(q);
            let n = atomicApply(op, core.bitcast<u64>(w), v);
            if core.atomicCas(q, w, core.bitcast<int>(n)) { return core.bitcast<u64>(w); }
        }
    }
    let a = core.bitcast<int>(p);
    let word = core.bitcast<*int>(a & -8);
    let shift = u64((a & 7) * 8);
    let m = atomicMask(sz);
    loop {
        let w = core.bitcast<u64>(core.atomicLoad(word));
        let old = (w >> shift) & m;
        let n = atomicApply(op, old, v) & m;
        let nw = (w & ~(m << shift)) | (n << shift);
        if core.atomicCas(word, core.bitcast<int>(w), core.bitcast<int>(nw)) { return old; }
    }
}

// atomicCasBits sets the object to desired if it holds expect; otherwise
// it puts what it holds in seen.
fn atomicCasBits(*u8 p, int sz, u64 expect, u64 desired, *u64 seen) : bool unsafe {
    if sz == 8 {
        let q = mem.cast<int>(p);
        loop {
            if core.atomicCas(q, core.bitcast<int>(expect), core.bitcast<int>(desired)) { return true; }
            let w = core.bitcast<u64>(core.atomicLoad(q));
            if w != expect {
                seen[0] = w;
                return false;
            }
        }
    }
    let a = core.bitcast<int>(p);
    let word = core.bitcast<*int>(a & -8);
    let shift = u64((a & 7) * 8);
    let m = atomicMask(sz);
    loop {
        let w = core.bitcast<u64>(core.atomicLoad(word));
        let old = (w >> shift) & m;
        if old != (expect & m) {
            seen[0] = old;
            return false;
        }
        let nw = (w & ~(m << shift)) | ((desired & m) << shift);
        if core.atomicCas(word, core.bitcast<int>(w), core.bitcast<int>(nw)) { return true; }
    }
}

fn atomicFence() unsafe { let _ = core.atomicAdd(core.static<int>("crt.fence"), 0); }

fn atomicLoad<T>(*T p) : T unsafe { atomicFromBits<T>(atomicLoadBits(mem.cast<u8>(p), sizeof(T))) }

fn atomicLoadInto<T>(*T p, *T out) unsafe { out[0] = atomicLoad(p); }

fn atomicStore<T>(*T p, T v) unsafe {
    let _ = atomicRmwBits(mem.cast<u8>(p), sizeof(T), ATOMIC_XCHG, atomicToBits(v));
}

fn atomicStoreFrom<T>(*T p, *T v) unsafe { atomicStore(p, v[0]); }

fn atomicExchange<T>(*T p, T v) : T unsafe {
    atomicFromBits<T>(atomicRmwBits(mem.cast<u8>(p), sizeof(T), ATOMIC_XCHG, atomicToBits(v)))
}

fn atomicExchangeInto<T>(*T p, *T v, *T out) unsafe { out[0] = atomicExchange(p, v[0]); }

// atomicCompareExchange is __atomic_compare_exchange_n: 1 when it swapped;
// otherwise 0, and *expected is what the object holds.
fn atomicCompareExchange<T>(*T p, *T expected, T desired) : u8 unsafe {
    var u64 seen = 0;
    if atomicCasBits(mem.cast<u8>(p), sizeof(T), atomicToBits(expected[0]), atomicToBits(desired), mem.addr(seen)) {
        return 1;
    }
    expected[0] = atomicFromBits<T>(seen);
    0
}

fn atomicCompareExchangeFrom<T>(*T p, *T expected, *T desired) : u8 unsafe { atomicCompareExchange(p, expected, desired[0]) }

fn atomicCasBool<T>(*T p, T expect, T desired) : u8 unsafe {
    var u64 seen = 0;
    atomicCasBits(mem.cast<u8>(p), sizeof(T), atomicToBits(expect), atomicToBits(desired), mem.addr(seen)) ? 1 : 0
}

// atomicCasVal is __sync_val_compare_and_swap: the value before.
fn atomicCasVal<T>(*T p, T expect, T desired) : T unsafe {
    var u64 seen = 0;
    if atomicCasBits(mem.cast<u8>(p), sizeof(T), atomicToBits(expect), atomicToBits(desired), mem.addr(seen)) {
        return expect;
    }
    atomicFromBits<T>(seen)
}

// atomicFetchOp gives the value before, atomicOpFetch the value after.
// The operand is 64 bits: on a pointer it is not scaled (GCC's rule).
fn atomicFetchOp<T>(*T p, int op, u64 v) : T unsafe {
    atomicFromBits<T>(atomicRmwBits(mem.cast<u8>(p), sizeof(T), op, v))
}

fn atomicOpFetch<T>(*T p, int op, u64 v) : T unsafe {
    let old = atomicRmwBits(mem.cast<u8>(p), sizeof(T), op, v);
    atomicFromBits<T>(atomicApply(op, old, v) & atomicMask(sizeof(T)))
}

// ---------------------------------------------------------------- errno

fn setErrno(i32 e) unsafe { __mc_errno()[0] = e; }

// fail sets errno to e and gives -1.
fn fail(i32 e) : i32 unsafe {
    setErrno(e);
    -1
}

// failOs sets errno to the OS's last error and gives -1.
fn failOs() : i32 unsafe {
    let e = core.errnoPtr()[0];
    setErrno(e != 0 ? e : 5);
    -1
}

// ---------------------------------------------------------------- threads

// POSIX threads (pthread.h). Each pthread is an OS thread of its own
// (core.startThreadStack), outside the task scheduler, so C that blocks
// holds only its own thread. Mutexes, conditions and joins wait as
// Bismuth's task locks do: a task parks, a thread sleeps.
//
// pthread_self finds the calling thread by its stack: each thread started
// here records its stack's range, and any other caller (the program's
// main thread, a Bismuth task) is the main thread.

const PTHREAD_KEYS = 1024;
const PTHREAD_STACK_DEFAULT = 8388608;
const PTHREAD_STACK_LEAST = 262144;
const STACK_SLACK = 65536;

struct PThread {
    int start;          // the start routine, extern c fn(*u8) : *u8
    *u8 arg;
    *u8 result;
    int done;           // 1 once it finished
    int detached;
    int joinLock;       // spin lock over done, detached and joiners
    WaitQ joiners;
    int lo;             // its stack's range
    int hi;
    int stack;
    int id;
    *int keys;          // pthread_setspecific values, or null
    *PThread next;      // in the live list, or the start queue
}

struct Threads {
    int lock;           // spin lock over all of it
    *PThread live;
    *PThread pending;
    PThread main;
    int nextId;
    [1024]int dtors;    // per key: its destructor, or 0
    [1024]int used;     // per key: 1 while it exists
}

fn threads() : *Threads unsafe { core.static<Threads>("crt.threads") }

// threadOf is the calling thread's record.
fn threadOf() : *PThread unsafe {
    var int probe = 0;
    let a = core.bitcast<int>(mem.addr(probe));
    let st = threads();
    spinLock(mem.addr(st[0].lock));
    var t = st[0].live;
    while !mem.isNull(t) {
        if a >= t[0].lo && a < t[0].hi {
            spinUnlock(mem.addr(st[0].lock));
            return t;
        }
        t = t[0].next;
    }
    spinUnlock(mem.addr(st[0].lock));
    mem.addr(st[0].main)
}

fn pthread_self() : u64 unsafe { core.bitcast<u64>(threadOf()) }

fn pthread_equal(u64 a, u64 b) : i32 { a == b ? 1 : 0 }

struct PthreadAttr {
    i64 mc_stack = 0;
    i32 mc_detached = 0;
    i32 mc_pad = 0;
    [5]i64 mc_rest = [0, 0, 0, 0, 0];
}

fn pthread_attr_init(*PthreadAttr a) : i32 unsafe {
    let _ = memset(mem.cast<u8>(a), 0, u64(sizeof(PthreadAttr)));
    0
}

fn pthread_attr_destroy(*PthreadAttr a) : i32 { 0 }

fn pthread_attr_setstacksize(*PthreadAttr a, u64 n) : i32 unsafe {
    a[0].mc_stack = core.bitcast<i64>(n);
    0
}

fn pthread_attr_getstacksize(*PthreadAttr a, *u64 n) : i32 unsafe {
    n[0] = a[0].mc_stack > 0 ? core.bitcast<u64>(a[0].mc_stack) : u64(PTHREAD_STACK_DEFAULT);
    0
}

fn pthread_attr_setdetachstate(*PthreadAttr a, i32 s) : i32 unsafe {
    a[0].mc_detached = s;
    0
}

fn pthread_attr_getdetachstate(*PthreadAttr a, *i32 s) : i32 unsafe {
    s[0] = a[0].mc_detached;
    0
}

fn pthread_create(*u64 out, *PthreadAttr attr, extern c fn(*u8) : *u8 start, *u8 arg) : i32 unsafe {
    let t = mem.cast<PThread>(calloc(1, u64(sizeof(PThread))));
    if mem.isNull(t) { return 11; }
    t[0].start = core.bitcast<int>(start);
    t[0].arg = arg;
    var stack = PTHREAD_STACK_DEFAULT;
    if !mem.isNull(attr) {
        if attr[0].mc_stack > 0 { stack = max(attr[0].mc_stack, PTHREAD_STACK_LEAST); }
        if attr[0].mc_detached != 0 { t[0].detached = 1; }
    }
    t[0].stack = stack;
    let st = threads();
    spinLock(mem.addr(st[0].lock));
    st[0].nextId += 1;
    t[0].id = st[0].nextId;
    t[0].next = st[0].pending;
    st[0].pending = t;
    spinUnlock(mem.addr(st[0].lock));
    out[0] = core.bitcast<u64>(t);
    // the new thread takes one record off the start queue: whichever it
    // takes, each record gets a thread
    core.startThreadStack(pthreadMain, stack);
    0
}

fn pthreadMain() unsafe {
    let st = threads();
    var int probe = 0;
    let top = core.bitcast<int>(mem.addr(probe));
    spinLock(mem.addr(st[0].lock));
    let t = st[0].pending;
    st[0].pending = t[0].next;
    t[0].hi = top + STACK_SLACK;
    t[0].lo = top - t[0].stack + STACK_SLACK;
    t[0].next = st[0].live;
    st[0].live = t;
    spinUnlock(mem.addr(st[0].lock));
    let f = core.bitcast<extern c fn(*u8) : *u8>(t[0].start);
    let r = f(t[0].arg);
    pthreadFinish(t, r);
}

// pthreadFinish runs t's key destructors, takes it off the live list and
// hands its result to a joiner (or frees it, detached).
fn pthreadFinish(*PThread t, *u8 r) unsafe {
    runKeyDestructors(t);
    let st = threads();
    spinLock(mem.addr(st[0].lock));
    var pp = mem.addr(st[0].live);
    while !mem.isNull(pp[0]) {
        if pp[0] == t {
            pp[0] = t[0].next;
            break;
        }
        pp = mem.addr(pp[0][0].next);
    }
    spinUnlock(mem.addr(st[0].lock));
    let jl = mem.addr(t[0].joinLock);
    spinLock(jl);
    t[0].result = r;
    core.atomicStore(mem.addr(t[0].done), 1);
    waitqWakeAll(mem.addr(t[0].joiners), WAKE_OK);
    let detached = t[0].detached != 0;
    spinUnlock(jl);
    if detached { freeThread(t); }
}

fn freeThread(*PThread t) unsafe {
    if !mem.isNull(t[0].keys) { free(mem.cast<u8>(t[0].keys)); }
    free(mem.cast<u8>(t));
}

fn runKeyDestructors(*PThread t) unsafe {
    if mem.isNull(t[0].keys) { return; }
    let st = threads();
    var round = 0;
    while round < 4 {
        var any = false;
        for k in 0..PTHREAD_KEYS {
            let v = t[0].keys[k];
            let d = st[0].dtors[k];
            if v != 0 && d != 0 {
                t[0].keys[k] = 0;
                let f = core.bitcast<extern c fn(*u8)>(d);
                f(core.bitcast<*u8>(v));
                any = true;
            }
        }
        if !any { break; }
        round += 1;
    }
}

// waitOn parks the caller on q until woken or until deadline (a nowNanos
// time; 0 for none). lock is held on entry and not on return.
fn waitOn(*int lock, *WaitQ q, int deadline) : int unsafe {
    var Parker p;
    var Waiter w;
    w.p = mem.addr(p);
    parkerInit(mem.addr(p));
    waitqPush(q, mem.addr(w));
    let r = parkerWait(mem.addr(p), lock, deadline, false);
    if core.atomicLoad(mem.addr(w.linked)) != 0 {
        spinLock(lock);
        waitqRemove(q, mem.addr(w));
        spinUnlock(lock);
    }
    parkerDone(mem.addr(p));
    r
}

fn pthread_join(u64 th, **u8 result) : i32 unsafe {
    let t = core.bitcast<*PThread>(th);
    if t == threadOf() { return 35; }
    let jl = mem.addr(t[0].joinLock);
    loop {
        spinLock(jl);
        if core.atomicLoad(mem.addr(t[0].done)) != 0 {
            spinUnlock(jl);
            break;
        }
        let _ = waitOn(jl, mem.addr(t[0].joiners), 0);
    }
    if !mem.isNull(result) { result[0] = t[0].result; }
    freeThread(t);
    0
}

fn pthread_detach(u64 th) : i32 unsafe {
    let t = core.bitcast<*PThread>(th);
    let jl = mem.addr(t[0].joinLock);
    spinLock(jl);
    let done = core.atomicLoad(mem.addr(t[0].done)) != 0;
    t[0].detached = 1;
    spinUnlock(jl);
    if done { freeThread(t); }
    0
}

// pthread_exit ends a pthread's work: joiners get result. Its OS thread
// cannot unwind the C frames below, so it then sleeps for good. From the
// main thread it ends the process.
fn pthread_exit(*u8 result) : never unsafe {
    let t = threadOf();
    if t == mem.addr(threads()[0].main) { exit(0); }
    pthreadFinish(t, result);
    loop { let _ = core.sleep(3600.s); }
}

fn pthread_setname_np(u64 t, *i8 name) : i32 { 0 }

fn pthread_getname_np(u64 t, *i8 name, u64 n) : i32 unsafe {
    if n > 0 { name[0] = 0; }
    0
}

fn pthread_setcancelstate(i32 state, *i32 old) : i32 unsafe {
    if !mem.isNull(old) { old[0] = 0; }
    0
}

fn pthread_getcpuclockid(u64 t, *i32 clk) : i32 { 2 }

// -------- mutexes

// PthreadMutex is pthread_mutex_t: a TaskLock (lock, locked, waiters) and
// for a recursive or error-checking mutex its owner and depth. All zeros
// is an unlocked normal mutex.
struct PthreadMutex {
    i64 mc_lock = 0;
    i64 mc_locked = 0;
    *u8 mc_head = mem.null<u8>();
    *u8 mc_tail = mem.null<u8>();
    i64 mc_owner = 0;
    i32 mc_kind = 0;
    i32 mc_count = 0;
}

struct PthreadMutexattr {
    i32 mc_kind = 0;
    i32 mc_pad = 0;
}

fn mutexLock(*PthreadMutex m) : *TaskLock unsafe { mem.cast<TaskLock>(mem.addr(m[0].mc_lock)) }

fn threadId() : i64 unsafe { core.bitcast<i64>(threadOf()) }

fn pthread_mutexattr_init(*PthreadMutexattr a) : i32 unsafe {
    a[0] = PthreadMutexattr {};
    0
}

fn pthread_mutexattr_destroy(*PthreadMutexattr a) : i32 { 0 }

fn pthread_mutexattr_settype(*PthreadMutexattr a, i32 kind) : i32 unsafe {
    if kind < 0 || kind > 2 { return 22; }
    a[0].mc_kind = kind;
    0
}

fn pthread_mutexattr_gettype(*PthreadMutexattr a, *i32 kind) : i32 unsafe {
    kind[0] = a[0].mc_kind;
    0
}

fn pthread_mutex_init(*PthreadMutex m, *PthreadMutexattr a) : i32 unsafe {
    m[0] = PthreadMutex {};
    if !mem.isNull(a) { m[0].mc_kind = a[0].mc_kind; }
    0
}

fn pthread_mutex_destroy(*PthreadMutex m) : i32 { 0 }

fn pthread_mutex_lock(*PthreadMutex m) : i32 unsafe {
    if m[0].mc_kind == 0 {
        taskLockAcquire(mutexLock(m));
        return 0;
    }
    let me = threadId();
    // only this thread sets the owner to itself, so the read is safe
    if core.atomicLoad(mem.addr(m[0].mc_owner)) == me {
        if m[0].mc_kind != 1 { return 35; }
        m[0].mc_count += 1;
        return 0;
    }
    taskLockAcquire(mutexLock(m));
    core.atomicStore(mem.addr(m[0].mc_owner), me);
    m[0].mc_count = 1;
    0
}

fn pthread_mutex_trylock(*PthreadMutex m) : i32 unsafe {
    if m[0].mc_kind != 0 {
        let me = threadId();
        if core.atomicLoad(mem.addr(m[0].mc_owner)) == me {
            if m[0].mc_kind != 1 { return 16; }
            m[0].mc_count += 1;
            return 0;
        }
        if !taskLockTry(mutexLock(m)) { return 16; }
        core.atomicStore(mem.addr(m[0].mc_owner), me);
        m[0].mc_count = 1;
        return 0;
    }
    taskLockTry(mutexLock(m)) ? 0 : 16
}

fn pthread_mutex_timedlock(*PthreadMutex m, *Timespec abstime) : i32 unsafe {
    let deadline = deadlineOf(abstime, 0);
    loop {
        let r = pthread_mutex_trylock(m);
        if r != 16 { return r; }
        if core.nowNanos() >= deadline { return 110; }
        let _ = core.sleep(50.us);
    }
}

fn pthread_mutex_unlock(*PthreadMutex m) : i32 unsafe {
    if m[0].mc_kind != 0 {
        if core.atomicLoad(mem.addr(m[0].mc_owner)) != threadId() { return 1; }
        m[0].mc_count -= 1;
        if m[0].mc_count > 0 { return 0; }
        core.atomicStore(mem.addr(m[0].mc_owner), 0);
    }
    taskLockRelease(mutexLock(m));
    0
}

// deadlineOf: a nowNanos time for abstime on clock clk.
fn deadlineOf(*Timespec abstime, i32 clk) : int unsafe {
    let at = abstime[0].tv_sec * 1000000000 + abstime[0].tv_nsec;
    let now = core.nowNanos();
    let d = now + (at - clockNanos(clk));
    d > now ? d : now
}

// -------- conditions

// PthreadCond is pthread_cond_t: a spin lock, its waiters and the clock
// its timed waits use.
struct PthreadCond {
    i64 mc_lock = 0;
    *u8 mc_head = mem.null<u8>();
    *u8 mc_tail = mem.null<u8>();
    i64 mc_clock = 0;
}

struct PthreadCondattr {
    i32 mc_clock = 0;
    i32 mc_pad = 0;
}

fn condQ(*PthreadCond c) : *WaitQ unsafe { mem.cast<WaitQ>(mem.addr(c[0].mc_head)) }

fn pthread_condattr_init(*PthreadCondattr a) : i32 unsafe {
    a[0] = PthreadCondattr {};
    0
}

fn pthread_condattr_destroy(*PthreadCondattr a) : i32 { 0 }

fn pthread_condattr_setclock(*PthreadCondattr a, i32 clk) : i32 unsafe {
    a[0].mc_clock = clk;
    0
}

fn pthread_cond_init(*PthreadCond c, *PthreadCondattr a) : i32 unsafe {
    c[0] = PthreadCond {};
    if !mem.isNull(a) { c[0].mc_clock = i64(a[0].mc_clock); }
    0
}

fn pthread_cond_destroy(*PthreadCond c) : i32 { 0 }

// condWait lets go of m, waits on c until a signal or deadline (0: none),
// and takes m again; 110 (ETIMEDOUT) when the deadline passed.
fn condWait(*PthreadCond c, *PthreadMutex m, int deadline) : i32 unsafe {
    let lock = mem.addr(c[0].mc_lock);
    spinLock(lock);
    var Parker p;
    var Waiter w;
    w.p = mem.addr(p);
    parkerInit(mem.addr(p));
    waitqPush(condQ(c), mem.addr(w));
    let owner = m[0].mc_owner;
    let count = m[0].mc_count;
    if m[0].mc_kind != 0 {
        core.atomicStore(mem.addr(m[0].mc_owner), 0);
        m[0].mc_count = 0;
    }
    taskLockRelease(mutexLock(m));
    let r = parkerWait(mem.addr(p), lock, deadline, false);
    if core.atomicLoad(mem.addr(w.linked)) != 0 {
        spinLock(lock);
        waitqRemove(condQ(c), mem.addr(w));
        spinUnlock(lock);
    }
    parkerDone(mem.addr(p));
    taskLockAcquire(mutexLock(m));
    if m[0].mc_kind != 0 {
        core.atomicStore(mem.addr(m[0].mc_owner), owner);
        m[0].mc_count = count;
    }
    r == WAKE_TIMEOUT ? 110 : 0
}

fn pthread_cond_wait(*PthreadCond c, *PthreadMutex m) : i32 unsafe { condWait(c, m, 0) }

fn pthread_cond_timedwait(*PthreadCond c, *PthreadMutex m, *Timespec abstime) : i32 unsafe {
    condWait(c, m, deadlineOf(abstime, i32.wrap(c[0].mc_clock)))
}

fn pthread_cond_signal(*PthreadCond c) : i32 unsafe {
    let lock = mem.addr(c[0].mc_lock);
    spinLock(lock);
    let _ = waitqWakeOne(condQ(c), WAKE_OK);
    spinUnlock(lock);
    0
}

fn pthread_cond_broadcast(*PthreadCond c) : i32 unsafe {
    let lock = mem.addr(c[0].mc_lock);
    spinLock(lock);
    waitqWakeAll(condQ(c), WAKE_OK);
    spinUnlock(lock);
    0
}

// -------- read-write locks

// PthreadRwlock lets many readers or one writer in; readers come first
// (a reader may take it again while a writer waits, as with glibc's
// default).
struct PthreadRwlock {
    PthreadMutex mc_m = PthreadMutex {};
    PthreadCond mc_c = PthreadCond {};
    i64 mc_readers = 0;
    i64 mc_writer = 0;
    i64 mc_waiting = 0;
}

struct PthreadRwlockattr {
    i32 mc_kind = 0;
    i32 mc_pad = 0;
}

fn rwM(*PthreadRwlock l) : *PthreadMutex unsafe { mem.addr(l[0].mc_m) }
fn rwC(*PthreadRwlock l) : *PthreadCond unsafe { mem.addr(l[0].mc_c) }

fn pthread_rwlock_init(*PthreadRwlock l, *PthreadRwlockattr a) : i32 unsafe {
    l[0] = PthreadRwlock {};
    0
}

fn pthread_rwlock_destroy(*PthreadRwlock l) : i32 { 0 }

fn pthread_rwlock_rdlock(*PthreadRwlock l) : i32 unsafe {
    let _ = pthread_mutex_lock(rwM(l));
    while l[0].mc_writer != 0 { let _ = condWait(rwC(l), rwM(l), 0); }
    l[0].mc_readers += 1;
    let _ = pthread_mutex_unlock(rwM(l));
    0
}

fn pthread_rwlock_tryrdlock(*PthreadRwlock l) : i32 unsafe {
    let _ = pthread_mutex_lock(rwM(l));
    var r = 16;
    if l[0].mc_writer == 0 {
        l[0].mc_readers += 1;
        r = 0;
    }
    let _ = pthread_mutex_unlock(rwM(l));
    i32.wrap(r)
}

fn pthread_rwlock_wrlock(*PthreadRwlock l) : i32 unsafe {
    let _ = pthread_mutex_lock(rwM(l));
    l[0].mc_waiting += 1;
    while l[0].mc_writer != 0 || l[0].mc_readers > 0 { let _ = condWait(rwC(l), rwM(l), 0); }
    l[0].mc_waiting -= 1;
    l[0].mc_writer = 1;
    let _ = pthread_mutex_unlock(rwM(l));
    0
}

fn pthread_rwlock_trywrlock(*PthreadRwlock l) : i32 unsafe {
    let _ = pthread_mutex_lock(rwM(l));
    var r = 16;
    if l[0].mc_writer == 0 && l[0].mc_readers == 0 {
        l[0].mc_writer = 1;
        r = 0;
    }
    let _ = pthread_mutex_unlock(rwM(l));
    i32.wrap(r)
}

fn pthread_rwlock_unlock(*PthreadRwlock l) : i32 unsafe {
    let _ = pthread_mutex_lock(rwM(l));
    if l[0].mc_writer != 0 {
        l[0].mc_writer = 0;
    } else if l[0].mc_readers > 0 {
        l[0].mc_readers -= 1;
    }
    let _ = pthread_cond_broadcast(rwC(l));
    let _ = pthread_mutex_unlock(rwM(l));
    0
}

// -------- once, keys, spin locks

// pthread_once: 0 not run, 1 running, 2 done.
fn pthread_once(*i32 once, extern c fn() f) : i32 unsafe {
    let p = mem.cast<u8>(once);
    if atomicLoadBits(p, 4) == 2 { return 0; }
    var u64 seen = 0;
    if atomicCasBits(p, 4, 0, 1, mem.addr(seen)) {
        f();
        let _ = atomicRmwBits(p, 4, ATOMIC_XCHG, 2);
        return 0;
    }
    var n = 0;
    while atomicLoadBits(p, 4) != 2 {
        n += 1;
        if n > 100 { let _ = core.sleep(20.us); }
    }
    0
}

fn pthread_key_create(*u32 key, extern c fn(*u8) dtor) : i32 unsafe {
    let st = threads();
    spinLock(mem.addr(st[0].lock));
    for k in 0..PTHREAD_KEYS {
        if st[0].used[k] == 0 {
            st[0].used[k] = 1;
            st[0].dtors[k] = core.bitcast<int>(dtor);
            spinUnlock(mem.addr(st[0].lock));
            key[0] = u32.wrap(k);
            return 0;
        }
    }
    spinUnlock(mem.addr(st[0].lock));
    11
}

fn pthread_key_delete(u32 key) : i32 unsafe {
    if int(key) >= PTHREAD_KEYS { return 22; }
    let st = threads();
    spinLock(mem.addr(st[0].lock));
    st[0].used[int(key)] = 0;
    st[0].dtors[int(key)] = 0;
    spinUnlock(mem.addr(st[0].lock));
    0
}

fn pthread_getspecific(u32 key) : *u8 unsafe {
    let t = threadOf();
    if int(key) >= PTHREAD_KEYS || mem.isNull(t[0].keys) { return mem.null<u8>(); }
    core.bitcast<*u8>(t[0].keys[int(key)])
}

fn pthread_setspecific(u32 key, *u8 v) : i32 unsafe {
    if int(key) >= PTHREAD_KEYS { return 22; }
    let t = threadOf();
    if mem.isNull(t[0].keys) { t[0].keys = mem.cast<int>(calloc(u64(PTHREAD_KEYS), 8)); }
    t[0].keys[int(key)] = core.bitcast<int>(v);
    0
}

fn pthread_spin_init(*i32 l, i32 shared) : i32 unsafe {
    l[0] = 0;
    0
}

fn pthread_spin_destroy(*i32 l) : i32 { 0 }

fn pthread_spin_lock(*i32 l) : i32 unsafe {
    let p = mem.cast<u8>(l);
    var u64 seen = 0;
    while !atomicCasBits(p, 4, 0, 1, mem.addr(seen)) {}
    0
}

fn pthread_spin_trylock(*i32 l) : i32 unsafe {
    var u64 seen = 0;
    atomicCasBits(mem.cast<u8>(l), 4, 0, 1, mem.addr(seen)) ? 0 : 16
}

fn pthread_spin_unlock(*i32 l) : i32 unsafe {
    let _ = atomicRmwBits(mem.cast<u8>(l), 4, ATOMIC_XCHG, 0);
    0
}

fn sched_yield() : i32 unsafe {
    yieldNow();
    0
}

fn sched_getcpu() : i32 { 0 }

// ---------------------------------------------------------------- POSIX files

// File descriptors are the OS's (std.io.fs's): 0, 1 and 2 are the
// standard streams. Open flags come in with Linux's values (fcntl.h) and
// go to std.io.fs's for the target.

fn hostOpenFlags(i32 flags) : i32 {
    let acc = flags & 3;
    var i32 f = acc == 1 ? fs.O_WRONLY : (acc == 2 ? fs.O_RDWR : fs.O_RDONLY);
    if (flags & 64) != 0 { f |= fs.O_CREAT; }
    if (flags & 128) != 0 { f |= fs.O_EXCL; }
    if (flags & 512) != 0 { f |= fs.O_TRUNC; }
    if (flags & 1024) != 0 { f |= fs.O_APPEND; }
    f | fs.O_BINARY
}

fn open(*i8 path, i32 flags, *Va args, i64 n) : i32 unsafe {
    let mode = n > 0 ? i32.wrap(core.bitcast<i64>(args[0].bits)) : i32(0);
    let fd = fs.sysOpen(cstr(path), hostOpenFlags(flags), mode);
    if fd < 0 { return failOs(); }
    fd
}

fn openat(i32 dirfd, *i8 path, i32 flags, *Va args, i64 n) : i32 unsafe {
    if dirfd != -100 && mem.cast<u8>(path)[0] != 47 { return fail(38); }
    open(path, flags, args, n)
}

fn creat(*i8 path, u32 mode) : i32 unsafe {
    let fd = fs.sysOpen(cstr(path), hostOpenFlags(1 | 64 | 512), i32.wrap(i64(mode)));
    if fd < 0 { return failOs(); }
    fd
}

fn read(i32 fd, *u8 buf, u64 n) : i64 unsafe {
    if isMemfd(fd) { return memfdIo(fd, buf, n, false); }
    let r = fs.sysRead(fd, buf, core.bitcast<int>(n));
    if r < 0 { return i64(failOs()); }
    r
}

fn write(i32 fd, *u8 buf, u64 n) : i64 unsafe {
    if isMemfd(fd) { return memfdIo(fd, buf, n, true); }
    if fd == 1 || fd == 2 { flushStd(); }
    let r = core.write(fd, buf, core.bitcast<int>(n));
    if r < 0 { return i64(failOs()); }
    r
}

fn pread(i32 fd, *u8 buf, u64 n, i64 off) : i64 unsafe {
    let cur = fs.c_lseek(fd, 0, 1);
    if cur < 0 || fs.c_lseek(fd, off, 0) < 0 { return i64(failOs()); }
    let r = read(fd, buf, n);
    let _ = fs.c_lseek(fd, cur, 0);
    r
}

fn pwrite(i32 fd, *u8 buf, u64 n, i64 off) : i64 unsafe {
    let cur = fs.c_lseek(fd, 0, 1);
    if cur < 0 || fs.c_lseek(fd, off, 0) < 0 { return i64(failOs()); }
    let r = write(fd, buf, n);
    let _ = fs.c_lseek(fd, cur, 0);
    r
}

fn close(i32 fd) : i32 unsafe {
    if fd < 0 { return fail(9); }
    if fd <= 2 { return 0; }
    let m = crtMaps();
    spinLock(mem.addr(m[0].lock));
    if isMemfd(fd) {
        let f = memfdOf(m, fd);
        if !mem.isNull(f) {
            f[0].closed = true;
            memfdDrop(m, f);
        }
        spinUnlock(mem.addr(m[0].lock));
        return mem.isNull(f) ? fail(9) : 0;
    }
    var held = false;
    var sh = m[0].shared;
    while !mem.isNull(sh) {
        if sh[0].fd == fd {
            sh[0].closing = true;
            held = true;
        }
        sh = sh[0].next;
    }
    spinUnlock(mem.addr(m[0].lock));
    if held { return 0; }
    if fs.c_close(fd) != 0 { return failOs(); }
    0
}

fn lseek(i32 fd, i64 off, i32 whence) : i64 unsafe {
    if isMemfd(fd) {
        let m = crtMaps();
        spinLock(mem.addr(m[0].lock));
        let f = memfdOf(m, fd);
        var r = i64(-9);
        if !mem.isNull(f) {
            let at = whence == 0 ? off : whence == 1 ? f[0].pos + off : whence == 2 ? f[0].size + off : -1;
            r = at < 0 ? i64(-22) : at;
            if at >= 0 { f[0].pos = at; }
        }
        spinUnlock(mem.addr(m[0].lock));
        return r < 0 ? i64(fail(i32.wrap(-r))) : r;
    }
    let r = fs.c_lseek(fd, off, whence);
    if r < 0 { return i64(failOs()); }
    r
}

fn dup(i32 fd) : i32 unsafe { fail(38) }
fn dup2(i32 fd, i32 to) : i32 unsafe { fail(38) }
fn pipe(*i32 fds) : i32 unsafe { fail(38) }

fn fsync(i32 fd) : i32 unsafe {
    if fd <= 2 { return 0; }
    if fs.sysFsync(fd) != 0 { return failOs(); }
    0
}

fn fdatasync(i32 fd) : i32 unsafe { fsync(fd) }
fn ftruncate(i32 fd, i64 n) : i32 unsafe {
    if n < 0 { return fail(22); }
    if isMemfd(fd) {
        let m = crtMaps();
        spinLock(mem.addr(m[0].lock));
        let f = memfdOf(m, fd);
        let e = mem.isNull(f) ? i32(9) : memfdResize(f, n);
        spinUnlock(mem.addr(m[0].lock));
        return e == 0 ? 0 : fail(e);
    }
    if fs.sysFtruncate(fd, n) != 0 { return failOs(); }
    0
}

// posix_fallocate makes the file at least off + len bytes long, as
// glibc's copy does on a file system with no fallocate: the new bytes are
// zeros, and no space is held for them. It gives the error number.
fn posix_fallocate(i32 fd, i64 off, i64 len) : i32 unsafe {
    if off < 0 || len <= 0 { return 22; }
    if off > i64.max - len { return 27; }
    let cur = fs.c_lseek(fd, 0, 1);
    let end = cur < 0 ? cur : fs.c_lseek(fd, 0, 2);
    if cur >= 0 { let _ = fs.c_lseek(fd, cur, 0); }
    if end < 0 || (off + len > end && fs.sysFtruncate(fd, off + len) != 0) {
        let _ = failOs();
        return __mc_errno()[0];
    }
    0
}

fn truncate(*i8 path, i64 n) : i32 unsafe {
    if n < 0 { return fail(22); }
    let fd = fs.sysOpen(cstr(path), fs.O_WRONLY, 0);
    if fd < 0 { return failOs(); }
    let r = ftruncate(fd, n);
    let _ = fs.c_close(fd);
    r
}

fn isatty(i32 fd) : i32 unsafe {
    setErrno(25);
    0
}

fn access(*i8 path, i32 mode) : i32 unsafe {
    if fs.sysAccess(cstr(path)) != 0 { return failOs(); }
    0
}

fn unlink(*i8 path) : i32 unsafe {
    if fs.sysUnlink(cstr(path)) != 0 { return failOs(); }
    0
}

fn rmdir(*i8 path) : i32 unsafe {
    if fs.sysRmdir(cstr(path)) != 0 { return failOs(); }
    0
}

fn rename(*i8 from, *i8 to) : i32 unsafe {
    if fs.sysRename(cstr(from), cstr(to)) != 0 { return failOs(); }
    0
}

fn symlink(*i8 target, *i8 link) : i32 unsafe {
    if fs.sysSymlink(cstr(target), cstr(link)) != 0 { return failOs(); }
    0
}

fn readlink(*i8 path, *i8 buf, u64 n) : i64 unsafe {
    let s = fs.sysReadLink(cstr(path));
    if s == null { return i64(failOs()); }
    let k = min(s.len(), core.bitcast<int>(n));
    let _ = memcpy(mem.cast<u8>(buf), s.cstr(), u64(k));
    k
}

fn getcwd(*i8 buf, u64 n) : *i8 unsafe {
    match os.currentDir() {
        Ok(d) => {
            if u64(d.len() + 1) > n {
                setErrno(34);
                return mem.null<i8>();
            }
            let _ = memcpy(mem.cast<u8>(buf), d.cstr(), u64(d.len()));
            buf[d.len()] = 0;
            buf
        },
        Err(e) => {
            setErrno(2);
            mem.null<i8>()
        },
    }
}

fn chdir(*i8 path) : i32 unsafe {
    match os.setCurrentDir(cstr(path)) {
        Ok(v) => 0,
        Err(e) => fail(2),
    }
}

fn mkdir(*i8 path, u32 mode) : i32 unsafe {
    if fs.sysMkdir(cstr(path), i32.wrap(i64(mode))) != 0 { return failOs(); }
    0
}

fn chmod(*i8 path, u32 mode) : i32 unsafe {
    if fs.sysChmod(cstr(path), i32.wrap(i64(mode)), (mode & 64) != 0) != 0 { return failOs(); }
    0
}

fn fchmod(i32 fd, u32 mode) : i32 unsafe { fail(38) }

fn umask(u32 mask) : u32 { 18 }

// Stat is struct stat as on Linux x86-64.
struct Stat {
    u64 st_dev = 0;
    u64 st_ino = 0;
    u64 st_nlink = 0;
    u32 st_mode = 0;
    u32 st_uid = 0;
    u32 st_gid = 0;
    i32 mc_pad0 = 0;
    u64 st_rdev = 0;
    i64 st_size = 0;
    i64 st_blksize = 0;
    i64 st_blocks = 0;
    Timespec st_atim = Timespec {};
    Timespec st_mtim = Timespec {};
    Timespec st_ctim = Timespec {};
    [3]i64 mc_unused = [0, 0, 0];
}

fn statFrom(view fs.FileInfo fi, *Stat st) unsafe {
    var u32 kind = 32768;
    match fi.kind {
        dir => { kind = 16384; },
        symlink => { kind = 40960; },
        other => { kind = 8192; },
        _ => {},
    }
    var r = Stat {};
    r.st_dev = u64.wrap(fi.device);
    r.st_ino = u64.wrap(fi.inode);
    r.st_nlink = u64.wrap(fi.nlink);
    r.st_mode = kind | u32.wrap(fi.mode & 4095);
    r.st_uid = u32.wrap(fi.uid);
    r.st_gid = u32.wrap(fi.gid);
    r.st_size = fi.size;
    r.st_blksize = 4096;
    r.st_blocks = (fi.size + 511) / 512;
    r.st_atim = Timespec { tv_sec: fi.atimeNanos / 1000000000, tv_nsec: fi.atimeNanos % 1000000000 };
    r.st_mtim = Timespec { tv_sec: fi.mtimeNanos / 1000000000, tv_nsec: fi.mtimeNanos % 1000000000 };
    r.st_ctim = r.st_mtim;
    st[0] = r;
}

fn stat(*i8 path, *Stat st) : i32 unsafe {
    var fi = fs.FileInfo {};
    if !fs.sysStat(cstr(path), true, ref fi) { return failOs(); }
    statFrom(fi, st);
    0
}

fn lstat(*i8 path, *Stat st) : i32 unsafe {
    var fi = fs.FileInfo {};
    if !fs.sysStat(cstr(path), false, ref fi) { return failOs(); }
    statFrom(fi, st);
    0
}

// fstat knows only a descriptor's size: a file that can seek is regular,
// anything else a character device.
fn fstat(i32 fd, *Stat st) : i32 unsafe {
    var r = Stat {};
    if isMemfd(fd) {
        let m = crtMaps();
        spinLock(mem.addr(m[0].lock));
        let f = memfdOf(m, fd);
        if !mem.isNull(f) { r.st_size = f[0].size; }
        spinUnlock(mem.addr(m[0].lock));
        if mem.isNull(f) { return fail(9); }
        r.st_mode = 33152;
        r.st_blocks = (r.st_size + 511) / 512;
        r.st_blksize = 4096;
        r.st_nlink = 1;
        st[0] = r;
        return 0;
    }
    let cur = fd > 2 ? fs.c_lseek(fd, 0, 1) : -1;
    if cur >= 0 {
        let end = fs.c_lseek(fd, 0, 2);
        let _ = fs.c_lseek(fd, cur, 0);
        r.st_mode = 33188;
        r.st_size = end;
        r.st_blocks = (end + 511) / 512;
    } else {
        r.st_mode = 8592;
    }
    r.st_blksize = 4096;
    r.st_nlink = 1;
    st[0] = r;
    0
}

fn fstatat(i32 dirfd, *i8 path, *Stat st, i32 flags) : i32 unsafe {
    if dirfd != -100 && mem.cast<u8>(path)[0] != 47 { return fail(38); }
    (flags & 256) != 0 ? lstat(path, st) : stat(path, st)
}

// ---------------------------------------------------------------- directories

// Dirent and Dir mirror dirent.h. opendir reads all the names at once
// into one buffer of NUL-terminated names; d_type is DT_UNKNOWN.
struct Dirent {
    u64 d_ino;
    i64 d_off;
    u16 d_reclen;
    u8 d_type;
    [256]i8 d_name;
}

struct Dir {
    *u8 mc_buf;
    i64 mc_n;
    i64 mc_i;
    i64 mc_at;
    Dirent mc_ent;
}

fn opendir(*i8 path) : *Dir unsafe {
    let names = match fs.listDir(cstr(path)) {
        Ok(v) => v,
        Err(e) => {
            let _ = failOs();
            return mem.null<Dir>();
        },
    };
    var u64 total = 0;
    for n in names { total += u64(n.len()) + 1; }
    let buf = malloc(total + 1);
    var at = 0;
    for n in names {
        let k = n.len();
        let b = n.bytes();
        for i in 0..k { buf[at + i] = b[i]; }
        buf[at + k] = 0;
        at += k + 1;
    }
    let d = mem.cast<Dir>(calloc(1, u64(sizeof(Dir))));
    d[0].mc_buf = buf;
    d[0].mc_n = names.len();
    d
}

fn fdopendir(i32 fd) : *Dir unsafe {
    let _ = fail(38);
    mem.null<Dir>()
}

fn readdir(*Dir d) : *Dirent unsafe {
    if d[0].mc_i >= d[0].mc_n { return mem.null<Dirent>(); }
    let ent = mem.cast<Dirent>(mem.addr(d[0].mc_ent));
    let name = mem.cast<u8>(mem.addr(ent[0].d_name));
    var k = 0;
    loop {
        let c = d[0].mc_buf[d[0].mc_at + k];
        if k < 255 { name[k] = c; }
        if c == 0 { break; }
        k += 1;
    }
    name[min(k, 255)] = 0;
    d[0].mc_i += 1;
    d[0].mc_at += k + 1;
    ent[0].d_ino = u64.wrap(d[0].mc_i);
    ent[0].d_off = d[0].mc_i;
    ent[0].d_reclen = u16(sizeof(Dirent));
    ent[0].d_type = 0;
    ent
}

fn rewinddir(*Dir d) unsafe {
    d[0].mc_i = 0;
    d[0].mc_at = 0;
}

fn closedir(*Dir d) : i32 unsafe {
    if mem.isNull(d) { return fail(9); }
    free(d[0].mc_buf);
    free(mem.cast<u8>(d));
    0
}

fn dirfd(*Dir d) : i32 unsafe { fail(38) }

// ---------------------------------------------------------------- regex.h

// RegexT and RegmatchT mirror regex.h. regcomp keeps a copy of the pattern,
// changed to std.text.regex syntax; regexec compiles it again for each call.
// Matching is leftmost-first (std.text.regex), not POSIX leftmost-longest,
// and back-references are refused (REG_BADPAT).
struct RegexT {
    u64 re_nsub = 0;
    *u8 mc_pat = mem.null<u8>();
    i32 mc_cflags = 0;
}

struct RegmatchT {
    i32 rm_so = 0;
    i32 rm_eo = 0;
}

// reTranslate changes a POSIX pattern (ERE, or BRE without REG_EXTENDED)
// to std.text.regex syntax. In a bracket expression a backslash is a
// literal, and a ] first in it is a literal.
fn reTranslate(view str p, i32 cflags) : str unsafe {
    var b = StrBuf.new();
    if (cflags & 2) != 0 { ref b.write("(?i)"); }
    ref b.write((cflags & 4) != 0 ? "(?m)" : "(?s)");
    let ere = (cflags & 1) != 0;
    let n = p.len();
    var i = 0;
    var first = true;   // at the start of the pattern or of a group: BRE * is a literal there
    while i < n {
        let c = p.byteAt(i);
        if c == 91 {   // [
            ref b.writeByte(91);
            i += 1;
            if i < n && p.byteAt(i) == 94 { ref b.writeByte(94); i += 1; }
            if i < n && p.byteAt(i) == 93 { ref b.write("\\]"); i += 1; }
            while i < n && p.byteAt(i) != 93 {
                let d = p.byteAt(i);
                if d == 91 && i + 1 < n && (p.byteAt(i + 1) == 58 || p.byteAt(i + 1) == 46 || p.byteAt(i + 1) == 61) {
                    let k = p.byteAt(i + 1);
                    var j = i + 2;
                    while j + 1 < n && !(p.byteAt(j) == k && p.byteAt(j + 1) == 93) { j += 1; }
                    if k == 58 {
                        ref b.write(p.sub(i, min(j + 2, n)));
                    } else {
                        for q in (i + 2)..j {   // [.c.] and [=c=]: the characters themselves
                            let e = p.byteAt(q);
                            if e == 92 || e == 91 || e == 93 || e == 94 || e == 45 { ref b.writeByte(92); }
                            ref b.writeByte(e);
                        }
                    }
                    i = min(j + 2, n);
                    continue;
                }
                if d == 92 || d == 91 { ref b.writeByte(92); }
                ref b.writeByte(d);
                i += 1;
            }
            ref b.writeByte(93);
            i += 1;
            first = false;
            continue;
        }
        if ere {
            if c == 92 && i + 1 < n {
                let d = p.byteAt(i + 1);
                if d >= 49 && d <= 57 { return ""; }   // back-reference
                ref b.writeByte(92);
                ref b.writeByte(d);
                i += 2;
            } else {
                ref b.writeByte(c);
                i += 1;
            }
            continue;
        }
        // BRE: \( \) \{ \} \| \+ \? are the operators; ( ) { } | + ? are literals.
        if c == 92 && i + 1 < n {
            let d = p.byteAt(i + 1);
            if d >= 49 && d <= 57 { return ""; }
            if d == 40 || d == 41 || d == 123 || d == 125 || d == 124 || d == 43 || d == 63 {
                ref b.writeByte(d);
            } else {
                ref b.writeByte(92);
                ref b.writeByte(d);
            }
            first = d == 40 || d == 124;
            i += 2;
            continue;
        }
        if c == 40 || c == 41 || c == 123 || c == 125 || c == 124 || c == 43 || c == 63 {
            ref b.writeByte(92);
        } else if c == 42 && first {
            ref b.writeByte(92);
        } else if c == 94 && !first {
            ref b.writeByte(92);
        } else if c == 36 && i + 1 < n && !(i + 2 < n && p.byteAt(i + 1) == 92 && (p.byteAt(i + 2) == 41 || p.byteAt(i + 2) == 124)) {
            ref b.writeByte(92);
        }
        ref b.writeByte(c);
        first = c == 94 && first;
        i += 1;
    }
    b.str()
}

fn regcomp(*RegexT re, *i8 pattern, i32 cflags) : i32 unsafe {
    let pat = reTranslate(cstr(pattern), cflags);
    if pat == "" { return 2; }   // REG_BADPAT
    match regex.compile(pat) {
        Ok(r) => {
            let k = pat.len();
            let buf = malloc(u64(k + 1));
            let bs = pat.bytes();
            for i in 0..k { buf[i] = bs[i]; }
            buf[k] = 0;
            re[0].re_nsub = u64(r.groupCount());
            re[0].mc_pat = buf;
            re[0].mc_cflags = cflags;
            0
        },
        Err(e) => 2,
    }
}

// regexec flags: REG_NOTBOL (1) and REG_NOTEOL (2) are not supported;
// REG_STARTEND (4) takes the range from pmatch[0].
fn regexec(*RegexT re, *i8 s, u64 nmatch, *RegmatchT pmatch, i32 eflags) : i32 unsafe {
    if mem.isNull(re[0].mc_pat) { return 2; }
    let r = match regex.compile(cstr(mem.cast<i8>(re[0].mc_pat))) {
        Ok(v) => v,
        Err(e) => {
            return 2;
        },
    };
    var hay = cstr(s);
    var base = 0;
    if (eflags & 4) != 0 && !mem.isNull(pmatch) {
        base = int(pmatch[0].rm_so);
        hay = hay.sub(base, min(int(pmatch[0].rm_eo), hay.len()));
    }
    let want = (re[0].mc_cflags & 8) != 0 || mem.isNull(pmatch) ? 0 : int(nmatch);
    let caps = r.captures(hay);
    if caps == null { return 1; }   // REG_NOMATCH
    for i in 0..want {
        let a = caps.start(i);
        let z = caps.end(i);
        pmatch[i].rm_so = a < 0 ? -1 : i32(a + base);
        pmatch[i].rm_eo = z < 0 ? -1 : i32(z + base);
    }
    0
}

fn regfree(*RegexT re) unsafe {
    if !mem.isNull(re[0].mc_pat) { free(re[0].mc_pat); }
    re[0].mc_pat = mem.null<u8>();
}

const REG_MESSAGES = [
    "Success", "No match", "Invalid regular expression", "Invalid collation character",
    "Invalid character class name", "Trailing backslash", "Invalid back reference", "Unmatched [, [^, [:, [., or [=",
    "Unmatched ( or \\(", "Unmatched \\\{", "Invalid content of \\\{\\\}", "Invalid range end", "Memory exhausted",
    "Invalid preceding regular expression", "Premature end of regular expression", "Regular expression too big",
    "Unmatched ) or \\)",
];

fn regerror(i32 code, *RegexT re, *i8 buf, u64 size) : u64 unsafe {
    let msg = code >= 0 && int(code) < REG_MESSAGES.len ? REG_MESSAGES[int(code)] : "Unknown error";
    let k = msg.len();
    if size > 0 && !mem.isNull(buf) {
        let m = min(k, int(size) - 1);
        let bs = msg.bytes();
        let o = mem.cast<u8>(buf);
        for i in 0..m { o[i] = bs[i]; }
        o[m] = 0;
    }
    u64(k + 1)
}

// __mc_progname backs program_invocation_name: the program's path (argv[0]),
// made on first use and kept.
fn __mc_progname() : **i8 unsafe {
    let p = core.static<*i8>("crt.progname");
    if mem.isNull(p[0]) {
        let args = os.args();
        let a = args.len() > 0 ? args[0] : "";
        let k = a.len();
        let buf = malloc(u64(k + 1));
        let b = a.bytes();
        for i in 0..k { buf[i] = b[i]; }
        buf[k] = 0;
        p[0] = mem.cast<i8>(buf);
    }
    p
}

// ---------------------------------------------------------------- memory maps

// mmap gives page-aligned heap memory: zeroed for an anonymous mapping, a
// copy of the file's bytes for a file mapping. MAP_FIXED maps into memory
// that an earlier mmap gave (a reservation made with PROT_NONE, say). A
// writable MAP_SHARED file mapping keeps a snapshot of its bytes: msync
// and munmap write the bytes that changed since back to the file, and
// close keeps the file open until munmap. Other processes, and read() in
// this one, see the changes only then. munmap frees an allocation when it
// covers all of it.

// CrtOwner is the heap allocation behind a mapping.
struct CrtOwner {
    int base;
    int n;
    int raw;
}

// CrtShared is a writable MAP_SHARED file mapping.
struct CrtShared {
    int base;
    int n;
    i32 fd;
    i64 off;
    *u8 snap;       // the bytes as the file had them at the last write-back
    bool closing;   // close() came while it was mapped
    *CrtShared next;
}

struct CrtMaps {
    int lock;       // spin lock over all of it
    *CrtOwner owners;   // open addressing by base; base 0 is an empty slot
    int cap;        // a power of two, or 0
    int count;
    *CrtShared shared;
    *CrtMemfd memfds;   // the anonymous files of memfd_create
    int memfdCount;     // the memfds made so far
    int memfdAlloc;     // memfdMemory's functions, 0 for the heap
    int memfdFree;
}

fn crtMaps() : *CrtMaps unsafe { core.static<CrtMaps>("crt.maps") }

fn mapHome(*CrtMaps m, int base) : int unsafe { ((base >> 12) ^ (base >> 24)) & (m[0].cap - 1) }

// mapSlot is base's slot, or the empty slot where it goes.
fn mapSlot(*CrtMaps m, int base) : int unsafe {
    var i = mapHome(m, base);
    while m[0].owners[i].base != base && m[0].owners[i].base != 0 {
        i = (i + 1) & (m[0].cap - 1);
    }
    i
}

fn mapAdd(*CrtMaps m, CrtOwner o) : bool unsafe {
    if (m[0].count + 1) * 2 > m[0].cap {
        let old = m[0].owners;
        let oldCap = m[0].cap;
        let cap = oldCap == 0 ? 64 : oldCap * 2;
        let t = mem.cast<CrtOwner>(calloc(u64(cap), u64(sizeof(CrtOwner))));
        if mem.isNull(t) { return false; }
        m[0].owners = t;
        m[0].cap = cap;
        for i in 0..oldCap {
            if old[i].base != 0 { m[0].owners[mapSlot(m, old[i].base)] = old[i]; }
        }
        if oldCap > 0 { free(mem.cast<u8>(old)); }
    }
    m[0].owners[mapSlot(m, o.base)] = o;
    m[0].count += 1;
    true
}

// mapRemove empties slot i, moving later entries of its run back.
fn mapRemove(*CrtMaps m, int i) unsafe {
    let mask = m[0].cap - 1;
    var hole = i;
    var j = (i + 1) & mask;
    while m[0].owners[j].base != 0 {
        let home = mapHome(m, m[0].owners[j].base);
        let stays = hole <= j ? home > hole && home <= j : home > hole || home <= j;
        if !stays {
            m[0].owners[hole] = m[0].owners[j];
            hole = j;
        }
        j = (j + 1) & mask;
    }
    m[0].owners[hole] = CrtOwner { base: 0, n: 0, raw: 0 };
    m[0].count -= 1;
}

// mapInside tells if [a, a+n) is in one allocation that mmap gave.
fn mapInside(*CrtMaps m, int a, int n) : bool unsafe {
    for i in 0..m[0].cap {
        let o = m[0].owners[i];
        if o.base != 0 && a >= o.base && a + n <= o.base + o.n { return true; }
    }
    false
}

// mapWriteBack writes the bytes of s that changed to its file.
fn mapWriteBack(*CrtShared s) unsafe {
    let p = core.bitcast<*u8>(s[0].base);
    let q = s[0].snap;
    let n = s[0].n;
    var i = 0;
    while i < n {
        if p[i] == q[i] {
            i += 1;
            continue;
        }
        var last = i;
        var j = i + 1;
        while j < n && j - last <= 64 {
            if p[j] != q[j] { last = j; }
            j += 1;
        }
        let _ = pwrite(s[0].fd, mem.offset(p, i), u64(last + 1 - i), s[0].off + i);
        for k in i..=last { q[k] = p[k]; }
        i = last + 1;
    }
}

// mapRelease writes back the shared mappings that [a, a+n) overlaps and
// forgets those it covers, closing a file that close() left open.
fn mapRelease(*CrtMaps m, int a, int n, bool sync) unsafe {
    var prev = mem.null<CrtShared>();
    var s = m[0].shared;
    while !mem.isNull(s) {
        let next = s[0].next;
        let lo = s[0].base;
        let hi = lo + s[0].n;
        if lo < a + n && a < hi {
            mapWriteBack(s);
            if !sync && a <= lo && hi <= a + n {
                if mem.isNull(prev) { m[0].shared = next; } else { prev[0].next = next; }
                let fd = s[0].fd;
                let closing = s[0].closing;
                free(s[0].snap);
                free(mem.cast<u8>(s));
                if closing && !mapHoldsFd(m, fd) { let _ = fs.c_close(fd); }
                s = next;
                continue;
            }
        }
        prev = s;
        s = next;
    }
}

fn mapHoldsFd(*CrtMaps m, i32 fd) : bool unsafe {
    var s = m[0].shared;
    while !mem.isNull(s) {
        if s[0].fd == fd { return true; }
        s = s[0].next;
    }
    false
}

fn mmap(*u8 addr, u64 n, i32 prot, i32 flags, i32 fd, i64 off) : *u8 unsafe {
    let failed = core.bitcast<*u8>(-1);
    if n == 0 {
        setErrno(22);
        return failed;
    }
    let want = core.bitcast<int>(n);
    let anon = (flags & 32) != 0;
    let fixed = (flags & 16) != 0;
    if !anon && isMemfd(fd) { return memfdMap(addr, n, prot, flags, fd, off); }
    let m = crtMaps();
    var p = addr;
    if fixed {
        let a = core.bitcast<int>(addr);
        spinLock(mem.addr(m[0].lock));
        let inside = (a & 4095) == 0 && mapInside(m, a, want);
        if inside { mapRelease(m, a, want, false); }
        spinUnlock(mem.addr(m[0].lock));
        if !inside {
            setErrno(22);
            return failed;
        }
        memset(p, 0, n);
    } else {
        let raw = calloc(1, n + 4096);
        if mem.isNull(raw) {
            setErrno(12);
            return failed;
        }
        let a = (core.bitcast<int>(raw) + 4095) & -4096;
        p = core.bitcast<*u8>(a);
        spinLock(mem.addr(m[0].lock));
        let ok = mapAdd(m, CrtOwner { base: a, n: want, raw: core.bitcast<int>(raw) });
        spinUnlock(mem.addr(m[0].lock));
        if !ok {
            free(raw);
            setErrno(12);
            return failed;
        }
    }
    if !anon {
        let cur = fs.c_lseek(fd, 0, 1);
        if cur < 0 || fs.c_lseek(fd, off, 0) < 0 {
            let _ = failOs();
            if !fixed { let _ = munmap(p, n); }
            return failed;
        }
        var got = 0;
        while got < want {
            let k = fs.sysRead(fd, mem.offset(p, got), want - got);
            if k <= 0 { break; }
            got += k;
        }
        let _ = fs.c_lseek(fd, cur, 0);
        if (flags & 1) != 0 && (prot & 2) != 0 {
            let snap = malloc(n);
            let s = mem.cast<CrtShared>(calloc(1, u64(sizeof(CrtShared))));
            if mem.isNull(snap) || mem.isNull(s) {
                free(snap);
                free(mem.cast<u8>(s));
                if !fixed { let _ = munmap(p, n); }
                setErrno(12);
                return failed;
            }
            memcpy(snap, p, n);
            s[0].base = core.bitcast<int>(p);
            s[0].n = want;
            s[0].fd = fd;
            s[0].off = off;
            s[0].snap = snap;
            spinLock(mem.addr(m[0].lock));
            s[0].next = m[0].shared;
            m[0].shared = s;
            spinUnlock(mem.addr(m[0].lock));
        }
    }
    p
}

fn munmap(*u8 addr, u64 n) : i32 unsafe {
    if mem.isNull(addr) || n == 0 { return fail(22); }
    let a = core.bitcast<int>(addr);
    let k = core.bitcast<int>(n);
    let m = crtMaps();
    var raw = 0;
    spinLock(mem.addr(m[0].lock));
    let f = memfdAt(m, a);
    if !mem.isNull(f) {
        if f[0].maps > 0 { f[0].maps -= 1; }
        memfdDrop(m, f);
        spinUnlock(mem.addr(m[0].lock));
        return 0;
    }
    mapRelease(m, a, k, false);
    if m[0].cap > 0 {
        let i = mapSlot(m, a);
        if m[0].owners[i].base == a && k >= m[0].owners[i].n {
            raw = m[0].owners[i].raw;
            mapRemove(m, i);
        }
    }
    spinUnlock(mem.addr(m[0].lock));
    if raw != 0 { free(core.bitcast<*u8>(raw)); }
    0
}

fn mprotect(*u8 addr, u64 n, i32 prot) : i32 { 0 }
fn madvise(*u8 addr, u64 n, i32 advice) : i32 { 0 }

fn msync(*u8 addr, u64 n, i32 flags) : i32 unsafe {
    let m = crtMaps();
    spinLock(mem.addr(m[0].lock));
    mapRelease(m, core.bitcast<int>(addr), core.bitcast<int>(n), true);
    spinUnlock(mem.addr(m[0].lock));
    0
}

// ---------------------------------------------------------------- memfd

// memfd_create gives an anonymous file of this process. Its bytes are one
// page-aligned heap buffer, and every MAP_SHARED mapping of it is that
// buffer, so two mappings, read and write all see the same bytes, as on
// Linux. Its descriptor is above any that the OS gives (MEMFD_BASE and
// up): it means nothing to the OS, and no other process can map it.
// ftruncate sizes it; while it is mapped, it cannot grow past its buffer
// (EBUSY). Each munmap inside its buffer ends one mapping; it goes when it
// is closed and no mapping is left.
//
// memfdOver gives one over memory the caller owns (a shared memory
// segment, a device's mapping): its bytes are that memory and its size is
// fixed, and closing it leaves the memory alone. Over null it maps
// nothing (ENXIO) but still has a size, as a token for memory that is not
// in this process.
//
// memfdMemory gives memfds' buffers from the program's own functions in
// place of the heap (OSMX's Venus renderer: shared memory segments, which
// other processes can map), and memfdData says where a memfd's buffer is.

const MEMFD_BASE = 0x40000000;

struct CrtMemfd {
    i32 fd;
    *u8 data;       // page-aligned, cap bytes
    int raw;        // the heap block behind data
    int size;
    int cap;
    int pos;        // the offset of read and write
    int maps;
    bool closed;
    bool borrowed;  // data is the caller's (memfdOver): never freed or moved
    bool given;     // raw came from memfdMemory's alloc, and goes to its free
    *CrtMemfd next;
}

fn memfd_create(*i8 name, u32 flags) : i32 unsafe {
    let f = mem.cast<CrtMemfd>(calloc(1, u64(sizeof(CrtMemfd))));
    if mem.isNull(f) { return fail(12); }
    let m = crtMaps();
    spinLock(mem.addr(m[0].lock));
    f[0].fd = i32.wrap(MEMFD_BASE + m[0].memfdCount);
    m[0].memfdCount += 1;
    f[0].next = m[0].memfds;
    m[0].memfds = f;
    spinUnlock(mem.addr(m[0].lock));
    f[0].fd
}

// memfdOver: a memfd whose bytes are the size bytes at data, which stay
// the caller's; data may be null. Its descriptor, or -1 with errno
fn memfdOver(*u8 data, int size) : i32 unsafe {
    if size < 0 { return fail(22); }
    let fd = memfd_create(core.bitcast<*i8>(0), u32(0));
    if fd < 0 { return fd; }
    let m = crtMaps();
    spinLock(mem.addr(m[0].lock));
    let f = memfdOf(m, fd);
    f[0].borrowed = true;
    f[0].data = data;
    f[0].size = size;
    f[0].cap = mem.isNull(data) ? 0 : size;
    spinUnlock(mem.addr(m[0].lock));
    fd
}

// MemfdAlloc gives bytes of zeroed, page-aligned memory, or null;
// MemfdFree takes back what it gave
type MemfdAlloc = extern c fn(i64) : *u8;
type MemfdFree = extern c fn(*u8);

// memfdMemory: memfds' buffers come from alloc and go back to free, from
// the next one made or grown on (a buffer from the heap goes back to it)
fn memfdMemory(MemfdAlloc alloc, MemfdFree release) unsafe {
    let m = crtMaps();
    spinLock(mem.addr(m[0].lock));
    m[0].memfdAlloc = core.bitcast<int>(alloc);
    m[0].memfdFree = core.bitcast<int>(release);
    spinUnlock(mem.addr(m[0].lock));
}

// memfdData: memfd fd's buffer (it moves when the memfd grows while it is
// not mapped), null for none
fn memfdData(i32 fd) : *u8 unsafe {
    let m = crtMaps();
    spinLock(mem.addr(m[0].lock));
    let f = memfdOf(m, fd);
    let p = mem.isNull(f) ? mem.null<u8>() : f[0].data;
    spinUnlock(mem.addr(m[0].lock));
    p
}

fn isMemfd(i32 fd) : bool { int(fd) >= MEMFD_BASE }

// memfdOf is fd's memfd, or null. The caller holds the maps' lock
fn memfdOf(*CrtMaps m, i32 fd) : *CrtMemfd unsafe {
    var f = m[0].memfds;
    while !mem.isNull(f) && f[0].fd != fd { f = f[0].next; }
    f
}

// memfdAt is the memfd whose buffer holds address a, or null
fn memfdAt(*CrtMaps m, int a) : *CrtMemfd unsafe {
    var f = m[0].memfds;
    while !mem.isNull(f) {
        let lo = core.bitcast<int>(f[0].data);
        if f[0].cap > 0 && lo <= a && a < lo + f[0].cap { return f; }
        f = f[0].next;
    }
    f
}

// memfdDrop frees f once it is closed and unmapped
fn memfdDrop(*CrtMaps m, *CrtMemfd f) unsafe {
    if !f[0].closed || f[0].maps > 0 { return; }
    if m[0].memfds == f {
        m[0].memfds = f[0].next;
    } else {
        var p = m[0].memfds;
        while p[0].next != f { p = p[0].next; }
        p[0].next = f[0].next;
    }
    memfdRelease(m, f);
    free(mem.cast<u8>(f));
}

// memfdRelease gives f's buffer back to where it came from
fn memfdRelease(*CrtMaps m, *CrtMemfd f) unsafe {
    if f[0].raw == 0 { return; }
    if f[0].given {
        core.bitcast<MemfdFree>(m[0].memfdFree)(core.bitcast<*u8>(f[0].raw));
    } else {
        free(core.bitcast<*u8>(f[0].raw));
    }
}

// memfdResize makes f n bytes long: 0, or an errno
fn memfdResize(*CrtMemfd f, int n) : i32 unsafe {
    if f[0].borrowed {
        // the caller's memory: no other size
        return n == f[0].size ? i32(0) : i32(27);
    }
    let want = (n + 4095) & -4096;
    if want > f[0].cap {
        if f[0].maps > 0 { return 16; }
        let m = crtMaps();
        let given = m[0].memfdAlloc != 0;
        let raw = given ? core.bitcast<MemfdAlloc>(m[0].memfdAlloc)(i64(want)) : calloc(1, u64(want + 4096));
        if mem.isNull(raw) { return 12; }
        let data = core.bitcast<*u8>((core.bitcast<int>(raw) + 4095) & -4096);
        if f[0].size > 0 { memcpy(data, f[0].data, u64(f[0].size)); }
        memfdRelease(m, f);
        f[0].raw = core.bitcast<int>(raw);
        f[0].given = given;
        f[0].data = data;
        f[0].cap = want;
    } else if n < f[0].size {
        memset(mem.offset(f[0].data, n), 0, u64(f[0].size - n));
    }
    f[0].size = n;
    0
}

// memfdIo reads (write false) or writes n bytes at buf at f's offset
fn memfdIo(i32 fd, *u8 buf, u64 n, bool write) : i64 unsafe {
    let m = crtMaps();
    spinLock(mem.addr(m[0].lock));
    let f = memfdOf(m, fd);
    var r = i64(-9);
    if !mem.isNull(f) {
        let k = core.bitcast<int>(n);
        if write {
            let e = f[0].pos + k > f[0].size ? memfdResize(f, f[0].pos + k) : i32(0);
            if e != 0 {
                r = -i64(e);
            } else {
                memcpy(mem.offset(f[0].data, f[0].pos), buf, n);
                f[0].pos += k;
                r = k;
            }
        } else {
            let got = max(min(k, f[0].size - f[0].pos), 0);
            if got > 0 { memcpy(buf, mem.offset(f[0].data, f[0].pos), u64(got)); }
            f[0].pos += got;
            r = got;
        }
    }
    spinUnlock(mem.addr(m[0].lock));
    if r < 0 { return i64(fail(i32.wrap(-r))); }
    r
}

// memfdMap maps n bytes of memfd fd from off: MAP_SHARED gives its buffer,
// MAP_PRIVATE (or MAP_FIXED) a copy
fn memfdMap(*u8 addr, u64 n, i32 prot, i32 flags, i32 fd, i64 off) : *u8 unsafe {
    let failed = core.bitcast<*u8>(-1);
    let m = crtMaps();
    let k = core.bitcast<int>(n);
    spinLock(mem.addr(m[0].lock));
    let f = memfdOf(m, fd);
    var e = 0;
    var p = failed;
    if mem.isNull(f) {
        e = 9;
    } else if off < 0 || (off & 4095) != 0 {
        e = 22;
    } else if (flags & 1) != 0 && (flags & 16) == 0 {
        if off + k > f[0].cap {
            e = 6;
        } else {
            p = mem.offset(f[0].data, off);
            f[0].maps += 1;
        }
    }
    spinUnlock(mem.addr(m[0].lock));
    if e != 0 {
        setErrno(i32(e));
        return failed;
    }
    if p != failed { return p; }
    let q = mmap(addr, n, prot, (flags & ~3) | 2 | 32, -1, 0);
    if q == failed { return failed; }
    spinLock(mem.addr(m[0].lock));
    let g = memfdOf(m, fd);
    if !mem.isNull(g) && off < g[0].size {
        memcpy(q, mem.offset(g[0].data, off), u64(min(k, g[0].size - off)));
    }
    spinUnlock(mem.addr(m[0].lock));
    q
}

// ---------------------------------------------------------------- process, devices

fn ioctl(i32 fd, u64 req, *Va args, i64 n) : i32 unsafe { fail(25) }

// fcntl: record locks are taken at once, as flock's are (one process
// holds every file); F_GETLK reports the region unlocked (F_UNLCK).
fn fcntl(i32 fd, i32 cmd, *Va args, i64 n) : i32 unsafe {
    match cmd {
        1 | 2 | 3 | 4 | 6 | 7 => 0,
        5 => {
            if n < 1 { return fail(22); }
            let p = core.bitcast<*i16>(args[0].bits);
            if mem.isNull(p) { return fail(14); }
            p[0] = 2;
            0
        },
        _ => fail(22),
    }
}

fn syscall(i64 nr, *Va args, i64 n) : i64 unsafe { i64(fail(38)) }

fn getpid() : i32 { i32.wrap(os.pid()) }
fn getppid() : i32 { 1 }

fn gettid() : i32 unsafe {
    let t = threadOf();
    t == mem.addr(threads()[0].main) ? getpid() : i32.wrap(t[0].id + 1)
}

fn getuid() : u32 { 0 }
fn geteuid() : u32 { 0 }
fn getgid() : u32 { 0 }
fn getegid() : u32 { 0 }

fn sysconf(i32 name) : i64 unsafe {
    match name {
        0 => 131072,
        2 => 100,
        3 => 65536,
        4 => 1024,
        30 => 4096,
        43 => 2048,
        60 => 1024,
        69 | 70 => 1024,
        83 | 84 => core.cpuCount(),
        85 => 1048576,
        180 => 64,
        190 => 64,
        _ => i64(fail(22)),
    }
}

fn getpagesize() : i32 { 4096 }

fn sleep(u32 s) : u32 unsafe {
    let _ = core.sleep(i64(s).s);
    0
}

fn usleep(u32 us) : i32 unsafe {
    let _ = core.sleep(i64(us).us);
    0
}

fn gethostname(*i8 name, u64 n) : i32 unsafe {
    let h = os.hostname();
    if u64(h.len() + 1) > n { return fail(36); }
    let _ = memcpy(mem.cast<u8>(name), h.cstr(), u64(h.len()));
    name[h.len()] = 0;
    0
}

fn getrandom(*u8 buf, u64 n, u32 flags) : i64 unsafe {
    if !crypto.osRandom(buf, core.bitcast<int>(n)) { return i64(fail(5)); }
    core.bitcast<i64>(n)
}

fn getentropy(*u8 buf, u64 n) : i32 unsafe {
    if n > 256 { return fail(5); }
    getrandom(buf, n, 0) < 0 ? -1 : 0
}

// ---------------------------------------------------------------- overflow builtins

// overflowOp is __builtin_add_overflow (op 0), _sub_ (1) and _mul_ (2):
// it works out a op b exactly (each operand 64 bits of its own
// signedness), stores the result wrapped to the rsize-byte integer at res,
// and gives 1 when that integer cannot hold it.
fn overflowOp(int op, i64 a, bool aU, i64 b, bool bU, int rsize, bool rU, *u8 res) : u8 unsafe {
    let an = !aU && a < 0;
    let am = U128.fromU64(an ? u64(0) - core.bitcast<u64>(a) : core.bitcast<u64>(a));
    var bn = !bU && b < 0;
    let bm = U128.fromU64(bn ? u64(0) - core.bitcast<u64>(b) : core.bitcast<u64>(b));
    if op == 1 { bn = !bn; }
    var neg = false;
    var mag = U128 {};
    if op == 2 {
        mag = U128.mul(am, bm);
        neg = an != bn;
    } else if an == bn {
        mag = U128.add(am, bm);
        neg = an;
    } else if U128.cmp(am, bm) >= 0 {
        mag = U128.sub(am, bm);
        neg = an;
    } else {
        mag = U128.sub(bm, am);
        neg = bn;
    }
    if mag.isZero() { neg = false; }
    let bits = rsize * 8;
    // fits: the exact value is within the result type's range
    var fits = false;
    if rU {
        fits = !neg && (bits >= 128 || U128.cmp(mag, U128.shl(U128.fromU64(1), bits)) < 0);
    } else {
        let lim = U128.shl(U128.fromU64(1), bits - 1);
        fits = neg ? U128.cmp(mag, lim) <= 0 : U128.cmp(mag, lim) < 0;
    }
    let low = neg ? u64(0) - mag.lo() : mag.lo();
    var i = 0;
    while i < rsize {
        res[i] = u8.wrap(low >> u64(i * 8));
        i += 1;
    }
    fits ? 0 : 1
}

// overflowP is __builtin_add_overflow_p and its two likes: overflowOp's
// answer alone.
fn overflowP(int op, i64 a, bool aU, i64 b, bool bU, int rsize, bool rU) : u8 unsafe {
    var u64 res = 0;
    overflowOp(op, a, aU, b, bU, rsize, rU, mem.cast<u8>(mem.addr(res)))
}
