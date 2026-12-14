// Bismuth standard library: core prelude.
//
// Everything in std/core is visible in every module without an import.
// The runtime is written in Bismuth on top of libc; there is no C runtime.

// ---------------------------------------------------------------- results

// T ! E is shorthand for Result<T, E>.
enum Result<T, E> {
    Ok(T value),
    Err(E error),
}

impl<T, E> Result<T, E> {
    // The unwrapping methods take the result by value: called on a
    // temporary or a local's last use, the value moves out of it
    // instead of being copied (#837).
    fn isOk(view self) : bool { match self { Ok(v) => true, Err(e) => false } }
    fn isErr(view self) : bool { !self.isOk() }

    // The value, or fallback on error.
    fn or(self, T fallback) : T {
        match self {
            Ok(v) => v,
            Err(e) => fallback,
        }
    }

    // The value, or a fallback computed from the error.
    fn orElse(self, fn(view E) : T f) : T {
        match self {
            Ok(v) => v,
            Err(e) => f(e),
        }
    }

    // The value; crashes with msg on error. For bugs that should never happen.
    fn expect(self, str msg) : T {
        match self {
            Ok(v) => v,
            Err(e) => panic("{msg}: {e}"),
        }
    }

    fn unwrap(self) : T {
        match self {
            Ok(v) => v,
            Err(e) => panic("unwrapped an error: {e}"),
        }
    }

    fn ok(self) : T? {
        match self {
            Ok(v) => v,
            Err(e) => null,
        }
    }

    fn err(self) : E? {
        match self {
            Ok(v) => null,
            Err(e) => e,
        }
    }
}

// Returned by T.check(x) when x is outside T's range.
enum RangeError { OutOfRange }

// Returned by T.fromBytes(buf) when buf is too short.
enum DecodeError { TooShort, BadData }

enum ParseError { Empty, Invalid(str text) }

// ---------------------------------------------------------------- libc

extern c fn malloc(int n) : *u8;
extern c fn calloc(int n, int size) : *u8;
extern c fn realloc(*u8 p, int n) : *u8;
extern c fn free(*u8 p);
extern c fn memcpy(*u8 dst, *u8 src, int n) : *u8;
extern c fn memmove(*u8 dst, *u8 src, int n) : *u8;
extern c fn memset(*u8 dst, i32 c, int n) : *u8;
extern c fn memcmp(*u8 a, *u8 b, int n) : i32;
extern c fn strlen(*u8 s) : int;
extern c fn exit(i32 code) : never;
extern c fn abort() : never;
extern c fn strtod(*u8 s, *u8 end) : f64;
extern c fn strtoll(*u8 s, *u8 end, i32 base) : i64;
extern c fn getenv(*u8 name) : *u8;
// write, read, isatty, errnoPtr and the threads, locks and clocks are
// per OS: sys_unix.bi, sys_linux.bi, sys_darwin.bi and sys_windows.bi.

// ---------------------------------------------------------------- runtime

// Process-wide runtime cells: [0] argc, [1] argv.
fn rtState() : *int unsafe { mem.cast<int>(core.static<[8]int>("rt.state")) }

// The process entry calls rtInit before main and rtExit after it.
fn rtInit(i32 argc, *u8 argv) unsafe {
    let st = rtState();
    st[0] = int(argc);
    st[1] = core.bitcast<int>(argv);
    sysInit();
}

fn rtExit() {
    flushStdout();
}

fn printMainError(str msg) {
    flushStdout();
    eprint(msg);
}

// ---------------------------------------------------------------- output

// print writes one line to stdout.
fn print(str s) {
    stdoutWrite(s);
    stdoutWrite("\n");
}

// eprint writes one line to stderr (unbuffered).
fn eprint(str s) {
    flushStdout();
    unsafe {
        writeAll(2, core.strData(s), core.strLen(s));
        writeAll(2, core.strData("\n"), 1);
    }
}

// write without a newline
fn printRaw(str s) { stdoutWrite(s) }

fn writeAll(i32 fd, *u8 p, int n) unsafe {
    var off = 0;
    while off < n {
        let w = write(fd, mem.offset(p, off), n - off);
        if w <= 0 { return; }
        off += w;
    }
}

// ---------------------------------------------------------------- panics

// panic stops the program with a message. It never returns.
fn panic(str msg) : never {
    taskPanicExit(msg);
    flushStdout();
    eprint("panic: {msg}");
    abort();
}

fn panicAt(str pos, str msg) : never {
    taskPanicExit("{pos}: {msg}");
    flushStdout();
    eprint("panic at {pos}: {msg}");
    abort();
}

fn panicIndex(int i, int n) : never {
    taskPanicExit("index {i} out of range for length {n}");
    flushStdout();
    eprint("panic: index {i} out of range for length {n}");
    abort();
}

fn assert(bool cond, str msg = "assertion failed") {
    if !cond { panic(msg); }
}

fn unreachable(str msg = "reached unreachable code") : never { panic(msg) }

fn todo(str what = "not implemented yet") : never { panic("todo: {what}") }

// ---------------------------------------------------------------- memory

fn memIsZero(*u8 p, int n) : bool unsafe {
    var i = 0;
    while i + 8 <= n {
        if mem.cast<i64>(mem.offset(p, i))[0] != 0 { return false; }
        i += 8;
    }
    while i < n {
        if p[i] != 0 { return false; }
        i += 1;
    }
    true
}

// ---------------------------------------------------------------- reference counts

// rcAdd adds d to the count at p and returns the old count: a plain add
// until the program starts its second thread (threadStart sets the flag
// first), atomic from then on. Strings' counts get the same code from the
// compiler.
fn rcAdd(*int p, int d) : int unsafe {
    if core.static<int>("rt.threaded")[0] != 0 { return core.atomicAdd(p, d); }
    let o = p[0];
    p[0] = o + d;
    o
}

// markThreaded records that more than one thread may run from now on.
fn markThreaded() unsafe { core.atomicStore(core.static<int>("rt.threaded"), 1); }

// ---------------------------------------------------------------- hashing

fn hashMix(u64 h, u64 v) : u64 {
    var x = h ^ (v + 0x9e3779b97f4a7c15 + (h << 6) + (h >> 2));
    x
}

fn hashU64(u64 v) : u64 {
    var x = v;
    x = x ^ (x >> 33);
    x = x * 0xff51afd7ed558ccd;
    x = x ^ (x >> 33);
    x = x * 0xc4ceb9fe1a85ec53;
    x = x ^ (x >> 33);
    x
}

fn hashF64(f64 f) : u64 {
    var v = f;
    if v == 0.0 { v = 0.0; }
    hashU64(core.bitcast<u64>(v))
}

fn hashBytes(*u8 p, int n) : u64 unsafe {
    var u64 h = 14695981039346656037;
    var i = 0;
    while i < n {
        h = (h ^ u64(p[i])) * 1099511628211;
        i += 1;
    }
    h
}

// ---------------------------------------------------------------- the C library's heap

// malloc, calloc, realloc and free (above) are the program's heap: the C
// library's, or the allocator it was built with (--allocator, @allocator).
// cMalloc, cCalloc, cRealloc and cFree are always the C library's, for
// memory that C code allocates or frees and for allocators built on it.
@cname("malloc") extern c fn cMalloc(int n) : *u8;
@cname("calloc") extern c fn cCalloc(int n, int size) : *u8;
@cname("realloc") extern c fn cRealloc(*u8 p, int n) : *u8;
@cname("free") extern c fn cFree(*u8 p);
