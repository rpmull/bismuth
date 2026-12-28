// mc.transpile: `bic transpile --lang c` (`bic c2bi`). Translates C files
// into one Bismuth module that keeps C's meaning: unsafe code over raw
// pointers that calls std.crt for libc. The C is preprocessed by the host's
// C compiler (`cc -E`) against the freestanding headers bundled here, or
// given already preprocessed (.i files).

import std.io.fs;
import std.os;
import std.os.process;
import mc.lex;
import mc.parse;
import mc.ast;
import mc.emit;

struct Options {
    List<str> inputs = List<str>();
    List<str> cflags = List<str>();     // -I, -D, -U for the preprocessor
    str out = "";
    str pkg = "c";
    str cc = "cc";
    str crt = "std.crt";
    str report = "";
    bool shortWchar = false;            // --short-wchar: 2-byte wchar_t, as -fshort-wchar
    List<str> externs = List<str>();    // --extern PREFIX: undefined functions left to the linker
}

// HEADERS are the bundled C headers: path, text.
fn headers() : List<(str, str)> {
    var List<(str, str)> h = List<(str, str)>();
    ref h.push(("alloca.h", core.includeStr("include/alloca.h")));
    ref h.push(("asm/ioctl.h", core.includeStr("include/asm/ioctl.h")));
    ref h.push(("assert.h", core.includeStr("include/assert.h")));
    ref h.push(("cpuid.h", core.includeStr("include/cpuid.h")));
    ref h.push(("ctype.h", core.includeStr("include/ctype.h")));
    ref h.push(("dirent.h", core.includeStr("include/dirent.h")));
    ref h.push(("dlfcn.h", core.includeStr("include/dlfcn.h")));
    ref h.push(("elf.h", core.includeStr("include/elf.h")));
    ref h.push(("emmintrin.h", core.includeStr("include/emmintrin.h")));
    ref h.push(("endian.h", core.includeStr("include/endian.h")));
    ref h.push(("errno.h", core.includeStr("include/errno.h")));
    ref h.push(("fcntl.h", core.includeStr("include/fcntl.h")));
    ref h.push(("fenv.h", core.includeStr("include/fenv.h")));
    ref h.push(("float.h", core.includeStr("include/float.h")));
    ref h.push(("ftw.h", core.includeStr("include/ftw.h")));
    ref h.push(("immintrin.h", core.includeStr("include/immintrin.h")));
    ref h.push(("inttypes.h", core.includeStr("include/inttypes.h")));
    ref h.push(("libgen.h", core.includeStr("include/libgen.h")));
    ref h.push(("limits.h", core.includeStr("include/limits.h")));
    ref h.push(("linux/dma-buf.h", core.includeStr("include/linux/dma-buf.h")));
    ref h.push(("linux/ioctl.h", core.includeStr("include/linux/ioctl.h")));
    ref h.push(("linux/types.h", core.includeStr("include/linux/types.h")));
    ref h.push(("linux/udmabuf.h", core.includeStr("include/linux/udmabuf.h")));
    ref h.push(("locale.h", core.includeStr("include/locale.h")));
    ref h.push(("malloc.h", core.includeStr("include/malloc.h")));
    ref h.push(("math.h", core.includeStr("include/math.h")));
    ref h.push(("mmintrin.h", core.includeStr("include/mmintrin.h")));
    ref h.push(("netinet/in.h", core.includeStr("include/netinet/in.h")));
    ref h.push(("nmmintrin.h", core.includeStr("include/nmmintrin.h")));
    ref h.push(("pmmintrin.h", core.includeStr("include/pmmintrin.h")));
    ref h.push(("poll.h", core.includeStr("include/poll.h")));
    ref h.push(("popcntintrin.h", core.includeStr("include/popcntintrin.h")));
    ref h.push(("pthread.h", core.includeStr("include/pthread.h")));
    ref h.push(("pwd.h", core.includeStr("include/pwd.h")));
    ref h.push(("regex.h", core.includeStr("include/regex.h")));
    ref h.push(("sched.h", core.includeStr("include/sched.h")));
    ref h.push(("setjmp.h", core.includeStr("include/setjmp.h")));
    ref h.push(("signal.h", core.includeStr("include/signal.h")));
    ref h.push(("smmintrin.h", core.includeStr("include/smmintrin.h")));
    ref h.push(("stdalign.h", core.includeStr("include/stdalign.h")));
    ref h.push(("stdarg.h", core.includeStr("include/stdarg.h")));
    ref h.push(("stdatomic.h", core.includeStr("include/stdatomic.h")));
    ref h.push(("stdbool.h", core.includeStr("include/stdbool.h")));
    ref h.push(("stddef.h", core.includeStr("include/stddef.h")));
    ref h.push(("stdint.h", core.includeStr("include/stdint.h")));
    ref h.push(("stdio.h", core.includeStr("include/stdio.h")));
    ref h.push(("stdlib.h", core.includeStr("include/stdlib.h")));
    ref h.push(("stdnoreturn.h", core.includeStr("include/stdnoreturn.h")));
    ref h.push(("string.h", core.includeStr("include/string.h")));
    ref h.push(("strings.h", core.includeStr("include/strings.h")));
    ref h.push(("sys/auxv.h", core.includeStr("include/sys/auxv.h")));
    ref h.push(("sys/eventfd.h", core.includeStr("include/sys/eventfd.h")));
    ref h.push(("sys/file.h", core.includeStr("include/sys/file.h")));
    ref h.push(("sys/inotify.h", core.includeStr("include/sys/inotify.h")));
    ref h.push(("sys/ioctl.h", core.includeStr("include/sys/ioctl.h")));
    ref h.push(("sys/mman.h", core.includeStr("include/sys/mman.h")));
    ref h.push(("sys/poll.h", core.includeStr("include/sys/poll.h")));
    ref h.push(("sys/random.h", core.includeStr("include/sys/random.h")));
    ref h.push(("sys/resource.h", core.includeStr("include/sys/resource.h")));
    ref h.push(("sys/select.h", core.includeStr("include/sys/select.h")));
    ref h.push(("sys/socket.h", core.includeStr("include/sys/socket.h")));
    ref h.push(("sys/stat.h", core.includeStr("include/sys/stat.h")));
    ref h.push(("sys/statvfs.h", core.includeStr("include/sys/statvfs.h")));
    ref h.push(("sys/syscall.h", core.includeStr("include/sys/syscall.h")));
    ref h.push(("sys/sysmacros.h", core.includeStr("include/sys/sysmacros.h")));
    ref h.push(("sys/time.h", core.includeStr("include/sys/time.h")));
    ref h.push(("sys/types.h", core.includeStr("include/sys/types.h")));
    ref h.push(("sys/uio.h", core.includeStr("include/sys/uio.h")));
    ref h.push(("sys/un.h", core.includeStr("include/sys/un.h")));
    ref h.push(("sys/wait.h", core.includeStr("include/sys/wait.h")));
    ref h.push(("syslog.h", core.includeStr("include/syslog.h")));
    ref h.push(("termios.h", core.includeStr("include/termios.h")));
    ref h.push(("threads.h", core.includeStr("include/threads.h")));
    ref h.push(("time.h", core.includeStr("include/time.h")));
    ref h.push(("tmmintrin.h", core.includeStr("include/tmmintrin.h")));
    ref h.push(("unistd.h", core.includeStr("include/unistd.h")));
    ref h.push(("utime.h", core.includeStr("include/utime.h")));
    ref h.push(("x86intrin.h", core.includeStr("include/x86intrin.h")));
    ref h.push(("xmmintrin.h", core.includeStr("include/xmmintrin.h")));
    ref h.push(("zlib.h", core.includeStr("include/zlib.h")));
    h
}

// writeHeaders puts the bundled headers in a fresh folder and returns it.
fn writeHeaders() : str ! str {
    let base = os.env("TMPDIR") ?? "/tmp";
    let dir = "{base}/bic-c2bi-{os.pid()}";
    for sub in ["sys", "netinet", "linux", "asm"] {
        match fs.makeDirAll("{dir}/{sub}") {
            Ok(v) => {},
            Err(e) => { return .Err("cannot make {dir}/{sub}: {e}"); },
        }
    }
    for h in headers() {
        match fs.write("{dir}/{h.0}", h.1) {
            Ok(v) => {},
            Err(e) => { return .Err("cannot write {dir}/{h.0}: {e}"); },
        }
    }
    .Ok(dir)
}

const NO_SIMD = [
    "-U__MMX__", "-U__SSE__", "-U__SSE2__", "-U__SSE3__", "-U__SSSE3__", "-U__SSE4_1__", "-U__SSE4_2__",
    "-U__AVX__", "-U__AVX2__", "-U__AVX512F__", "-U__F16C__", "-U__FMA__", "-U__ARM_NEON", "-U__ARM_NEON__",
    "-U__ARM_FEATURE_CRC32",
];

// preprocess runs cc -E on one C file.
fn preprocess(view Options o, view str incDir, view str path) : str ! str {
    var List<str> argv = [o.cc, "-E", "-nostdinc", "-I", incDir];
    // no SIMD intrinsics (the host's, which c2bi cannot read): code takes
    // its portable paths; __MC_C2BI__ tells code it is being transpiled
    for f in NO_SIMD { ref argv.push(f); }
    ref argv.push("-D__MC_C2BI__=1");
    for f in o.cflags { ref argv.push(f); }
    ref argv.push(path);
    match process.run(argv) {
        Ok(out) => {
            if (out.status.code ?? -1) != 0 { return .Err("{o.cc} -E {path} failed:\n{out.stderr}"); }
            .Ok(out.stdout)
        },
        Err(e) => .Err("cannot run {o.cc}: {e}"),
    }
}

struct Result {
    str code = "";
    List<str> errors = List<str>();
    List<str> notes = List<str>();
}

// Job is one program made of several C files. Each one is parsed and let
// go before the next is read: the preprocessed text of a big module's files
// can be several GB, as each one has all of its headers.
struct Job {
    ast.Prog prog;
    List<str> names = List<str>();
    Result r = Result {};
}

fn newJob() : Job { Job { prog: ast.newProg() } }

// addSource parses one preprocessed file into j.
fn addSource(ref Job j, view str name, view str text, view Options o) {
    let lx = lex.tokenizeWith(text, o.shortWchar ? 2 : 4);
    // the program moves into the parser and back: a copy of it for
    // each source is quadratic in a module of many sources
    var p = parse.newParserWith(lx, mem.take(j.prog), j.names.len() + 1);
    parse.parseProgram(ref p);
    j.prog = mem.take(p.prog);
    for e in j.prog.errors { ref j.r.errors.push("{name}: {e}"); }
    j.prog.errors = List<str>();
    for x in j.prog.notes { ref j.r.notes.push("{name}: {x}"); }
    j.prog.notes = List<str>();
    ref j.names.push(name);
}

// finishJob emits the program of the files added to j.
fn finishJob(ref Job j, view Options o) : Result {
    var e = emit.newEmitter(mem.take(j.prog), o.pkg);
    e.crtImport = o.crt;
    e.externPrefixes = o.externs.clone();
    j.r.code = ref emit.emitProgram(ref e, j.names);
    for x in e.errors { ref j.r.errors.push(x); }
    for x in e.notes { ref j.r.notes.push(x); }
    mem.take(j.r)
}

// translate parses each preprocessed source (name, text) into one program and emits it.
fn translate(view List<(str, str)> sources, view Options o) : Result {
    var j = newJob();
    for s in sources { addSource(ref j, s.0, s.1, o); }
    finishJob(ref j, o)
}

fn report(view Result r, view Options o) : str {
    var b = StrBuf.new();
    ref b.write("# Migration report: C to Bismuth\n\n");
    ref b.write("Translated {o.inputs.join(", ")} into `{o.out}` (C mode: unsafe Bismuth that keeps C's meaning, libc from {o.crt}).\n\n");
    ref b.write("## Errors ({r.errors.len()})\n\n");
    if r.errors.len() == 0 { ref b.write("None.\n"); }
    for x in r.errors { ref b.write("- {x}\n"); }
    ref b.write("\n## Notes ({r.notes.len()})\n\n");
    if r.notes.len() == 0 { ref b.write("None.\n"); }
    for x in r.notes { ref b.write("- {x}\n"); }
    ref b.write("\n## Next steps\n\n- `bic check` the module, then build and compare its output with the C program's.\n- Rewrite it into idiomatic Bismuth piece by piece: safe types for pointers, List and str for buffers and strings.\n");
    b.str()
}

fn cMain(view List<str> argv) : int {
    var o = Options {};
    var i = 0;
    while i < argv.len() {
        let a = argv[i];
        if a == "-h" || a == "--help" {
            printRaw(USAGE);
            return 0;
        } else if (a == "-o" || a == "--out") && i + 1 < argv.len() {
            i += 1;
            o.out = argv[i];
        } else if a == "--pkg" && i + 1 < argv.len() {
            i += 1;
            o.pkg = argv[i];
        } else if a == "--cc" && i + 1 < argv.len() {
            i += 1;
            o.cc = argv[i];
        } else if a == "--crt" && i + 1 < argv.len() {
            i += 1;
            o.crt = argv[i];
        } else if a == "--extern" && i + 1 < argv.len() {
            i += 1;
            ref o.externs.push(argv[i]);
        } else if a == "--report" && i + 1 < argv.len() {
            i += 1;
            o.report = argv[i];
        } else if (a == "-I" || a == "-D" || a == "-U") && i + 1 < argv.len() {
            ref o.cflags.push(a);
            i += 1;
            ref o.cflags.push(argv[i]);
        } else if a.startsWith("-I") || a.startsWith("-D") || a.startsWith("-U") {
            ref o.cflags.push(a);
        } else if a == "--short-wchar" || a == "-fshort-wchar" {
            o.shortWchar = true;
            ref o.cflags.push("-fshort-wchar");
        } else if a == "--lang" || a == "--from" {
            i += 1;
        } else if a.startsWith("-") {
            eprint("bic c2bi: unknown flag {a}");
            return 2;
        } else {
            ref o.inputs.push(a);
        }
        i += 1;
    }
    if o.inputs.len() == 0 {
        eprint("bic c2bi: no C files (bic c2bi --help)");
        return 2;
    }
    if o.out == "" { o.out = "{o.pkg}.bi"; }
    var j = newJob();
    var incDir = "";
    for path in o.inputs {
        if path.endsWith(".i") {
            match fs.readText(path) {
                Ok(t) => { addSource(ref j, path, t, o); },
                Err(e) => {
                    eprint("bic c2bi: cannot read {path}: {e}");
                    return 1;
                },
            }
            continue;
        }
        if incDir == "" {
            match writeHeaders() {
                Ok(d) => { incDir = d; },
                Err(e) => {
                    eprint("bic c2bi: {e}");
                    return 1;
                },
            }
        }
        match preprocess(o, incDir, path) {
            Ok(t) => { addSource(ref j, path, t, o); },
            Err(e) => {
                eprint("bic c2bi: {e}");
                return 1;
            },
        }
    }
    if incDir != "" { let _ = fs.removeAll(incDir); }
    let r = finishJob(ref j, o);
    match fs.write(o.out, r.code) {
        Ok(v) => {},
        Err(e) => {
            eprint("bic c2bi: cannot write {o.out}: {e}");
            return 1;
        },
    }
    let rp = o.report != "" ? o.report : "MIGRATION_REPORT.md";
    let _ = fs.write(rp, report(r, o));
    for x in r.errors { eprint("error: {x}"); }
    print("wrote {o.out} ({r.errors.len()} errors, {r.notes.len()} notes; {rp})");
    r.errors.len() == 0 ? 0 : 1
}

const USAGE = "bic c2bi — translate C to Bismuth, keeping C's meaning

usage:
  bic transpile --lang c [flags] file.c...
  bic c2bi [flags] file.c...

The C files become one Bismuth module of unsafe code over raw pointers
(globals, unions, bit-fields, gotos and varargs kept exact) that calls
std.crt, a libc written in Bismuth. Each file is preprocessed with the
host's C compiler (cc -E) against bic's bundled libc headers; .i files are
taken as already preprocessed.

flags:
  -o, --out FILE    the module to write (default: <pkg>.bi)
  --pkg NAME        the name its static storage is keyed by (default: c)
  -I DIR, -D M[=V]  passed to the preprocessor
  --cc CMD          the preprocessor's compiler (default: cc)
  --crt MODULE      the runtime module to import (default: std.crt)
  --report FILE     the migration report (default: MIGRATION_REPORT.md)
  --extern PREFIX   a function whose name starts with PREFIX and that no
                    file defines is an `extern c fn`, not a stub that
                    panics: Bismuth's `export c fn` of that name, or a
                    linked C library, defines it (repeatable)
  --short-wchar     a 2-byte wchar_t, as cc -fshort-wchar: L\"...\" holds
                    UTF-16 units (Windows code such as Wine)
";
