// mc.emit: Bismuth from a typed C program, keeping C's meaning.
//
// Every function body is `unsafe`: C's pointers are Bismuth's raw pointers
// (`*T`), pointer arithmetic is mem.offset, globals live in core.static
// storage reached through accessor functions, unions are byte storage read
// through pointer casts, and bit-fields are masked loads and stores of their
// storage unit. Local variables are declared once at the top of their
// function, so C's gotos stay Bismuth's forward gotos; a function whose gotos
// Bismuth can't express (backward, or into a block) is lowered to a state
// machine. libc comes from std.crt.

import mc.ast;

struct Emitter {
    ast.Prog prog;
    str pkg = "c";
    str crtImport = "std.crt";
    List<str> externPrefixes = List<str>();     // --extern: undefined functions left to the linker
    int mainObj = -1;
    Map<str, bool> cabi = Map<str, bool>();      // functions called through C pointers (by Bismuth name)
    str retOut = "";
    Map<str, int> crtValues = Map<str, int>();   // libc functions used as values: wrapped here                             // the current function returns its struct through this pointer
    StrBuf out = StrBuf.new();
    List<str> notes = List<str>();
    List<str> errors = List<str>();
    // names
    Map<str, bool> topNames = Map<str, bool>();
    // functions declared weak that no file defines: their address is null
    Map<str, bool> weakNull = Map<str, bool>();
    Map<str, bool> badDecls = Map<str, bool>();     // declarations with an error, "file:name"
    // the suffix number of the last name uniqueTop made from a base: the
    // names before it are taken, so the next search starts there
    Map<str, int> topNext = Map<str, int>();
    Map<str, int> recCanon = Map<str, int>();   // recordKeyAt -> the first record of it
    List<int> recFirst = List<int>();           // each record's first alike, -1 before firstLike
    // the function being emitted
    int curFn = -1;
    int tmp = 0;
    int ind = 1;
    Map<str, bool> localNames = Map<str, bool>();
    List<int> breakTargets = List<int>();    // >0: goto brkN; 0: plain break
    List<int> contTargets = List<int>();     // >0: goto contN; 0: plain continue
    Map<int, int> caseMarks = Map<int, int>();   // ND_CASE node -> mark id
    // function whose gotos need the state machine
    bool sm = false;
    Map<str, CrtSig> crtSigs = Map<str, CrtSig>();
    Map<str, str> crtTypes = Map<str, str>();    // record tags provided by std.crt
    List<int> varFns = List<int>();              // variadic functions defined here
}

// Image is a variable's initializer as the bytes it has in memory, and the
// parts of it that are no constants (addresses of strings, functions and
// other variables).
struct Image {
    List<u8> data = List<u8>();
    List<Rest> rest = List<Rest>();
    bool ok = true;                 // false: written as statements instead
}

struct Rest {
    str place = "";
    int ty = -1;
    int init = -1;
}

// IMAGE_MIN is the number of scalars from which a variable's initializer is
// an image. One store for each is easier to read and to rewrite, but a
// function of the 140 000 stores of one of Mesa's tables took the compiler
// longer than the rest of the program.
const IMAGE_MIN = 512;

// REST_MAX is the most stores of an image's other parts in one function.
const REST_MAX = 256;

// the temporaries of the written code, and the parameters that a variadic
// function has here and not in C
const TEMP_NAMES = ["lp", "sp", "old", "bp", "bv", "bw", "st", "va_args", "va_count", "frame_a", "frame_b"];

const KEYWORDS = [
    "fn", "let", "var", "const", "struct", "enum", "impl", "type", "distinct", "import", "if", "else", "for",
    "while", "loop", "match", "return", "break", "continue", "defer", "unsafe", "extern", "export", "async",
    "await", "spawn", "parallel", "reduce", "in", "is", "as", "ref", "view", "self", "true", "false", "null",
    "new", "priv", "virtual", "super", "int", "byte", "float", "bool", "char", "str", "void", "i8", "i16",
    "i32", "i64", "u8", "u16", "u32", "u64", "f32", "f64", "print", "eprint", "printRaw", "panic", "assert",
    "unreachable", "todo", "min", "max", "abs", "clamp", "lerp", "swap", "sizeof", "alignof", "core", "mem",
    "List", "Map", "Slice", "MutSlice", "Shared", "Weak", "Arena", "Result", "StrBuf", "Task", "Chan",
    "Atomic", "Mutex", "Ok", "Err", "goto", "comptime", "crt", "sleep", "join", "all", "race", "select",
    "timeout", "blocking", "vec2", "vec3", "vec4", "mat3", "mat4", "quat", "Angle", "Duration", "PI", "TAU",
    "E", "sqrt", "pow", "floor", "round", "trunc", "dot", "cross", "length", "normalized", "distance",
    "Option", "Some", "None", "where", "pub", "mod", "use", "static", "macro", "yield", "try", "catch",
    "throw", "module", "package", "interface", "trait", "with", "do", "case", "default", "switch",
];

// CRT_FUNCS: the libc functions std.crt provides, each with the Bismuth
// types of its parameters and result there: name(parameters)result.
// TestCCrtSignatures holds it to std/crt/crt.bi.
const CRT_FUNCS = [
    "malloc(u64)*u8", "calloc(u64,u64)*u8", "realloc(*u8,u64)*u8", "free(*u8)void", "abort()never", "exit(i32)never", "_exit(i32)never",
    "atoi(*i8)i32", "atol(*i8)i64", "atoll(*i8)i64", "strtol(*i8,**i8,i32)i64", "strtoll(*i8,**i8,i32)i64",
    "strtoul(*i8,**i8,i32)u64", "strtoull(*i8,**i8,i32)u64", "strtod(*i8,**i8)f64", "atof(*i8)f64", "abs(i32)i32",
    "labs(i64)i64", "llabs(i64)i64", "qsort(*u8,u64,u64,fn)void", "getenv(*i8)*i8", "rand()i32", "srand(u32)void",
    "malloc_usable_size(*u8)u64", "memcpy(*u8,*u8,u64)*u8", "memmove(*u8,*u8,u64)*u8", "memset(*u8,i32,u64)*u8",
    "memcmp(*u8,*u8,u64)i32", "memchr(*u8,i32,u64)*u8", "strlen(*i8)u64", "strnlen(*i8,u64)u64", "strcmp(*i8,*i8)i32",
    "strncmp(*i8,*i8,u64)i32", "strcpy(*i8,*i8)*i8", "strncpy(*i8,*i8,u64)*i8", "strcat(*i8,*i8)*i8",
    "strncat(*i8,*i8,u64)*i8", "strchr(*i8,i32)*i8", "strrchr(*i8,i32)*i8", "strstr(*i8,*i8)*i8", "strdup(*i8)*i8",
    "strspn(*i8,*i8)u64", "strcspn(*i8,*i8)u64", "strerror(i32)*i8", "printf(*i8,*crt.Va,i64)i32",
    "fprintf(*crt.File,*i8,*crt.Va,i64)i32", "sprintf(*i8,*i8,*crt.Va,i64)i32",
    "snprintf(*i8,u64,*i8,*crt.Va,i64)i32", "vprintf(*i8,crt.VaList)i32", "vfprintf(*crt.File,*i8,crt.VaList)i32",
    "vsnprintf(*i8,u64,*i8,crt.VaList)i32", "vsprintf(*i8,*i8,crt.VaList)i32", "putchar(i32)i32", "puts(*i8)i32",
    "fputc(i32,*crt.File)i32", "putc(i32,*crt.File)i32", "fputs(*i8,*crt.File)i32",
    "fwrite(*u8,u64,u64,*crt.File)u64", "fread(*u8,u64,u64,*crt.File)u64", "fflush(*crt.File)i32", "getchar()i32",
    "fgetc(*crt.File)i32", "getc(*crt.File)i32", "fopen(*i8,*i8)*crt.File", "tmpfile()*crt.File", "fclose(*crt.File)i32",
    "fseek(*crt.File,i64,i32)i32", "ftell(*crt.File)i64", "ferror(*crt.File)i32", "feof(*crt.File)i32",
    "clearerr(*crt.File)void", "perror(*i8)void", "__mc_assert_fail(*i8,*i8,i32,*i8)never", "__mc_isnan(f64)i32",
    "__mc_isinf(f64)i32", "__mc_isfinite(f64)i32", "__mc_signbit(f64)i32", "__mc_fpclassify(f64)i32", "acos(f64)f64",
    "asin(f64)f64", "atan(f64)f64", "atan2(f64,f64)f64", "cos(f64)f64", "sin(f64)f64", "tan(f64)f64", "acosh(f64)f64",
    "asinh(f64)f64", "atanh(f64)f64", "cosh(f64)f64", "sinh(f64)f64", "tanh(f64)f64", "exp(f64)f64", "exp2(f64)f64",
    "expm1(f64)f64", "log(f64)f64", "log10(f64)f64", "log1p(f64)f64", "log2(f64)f64", "pow(f64,f64)f64",
    "sqrt(f64)f64", "cbrt(f64)f64", "hypot(f64,f64)f64", "ceil(f64)f64", "floor(f64)f64", "round(f64)f64",
    "trunc(f64)f64", "rint(f64)f64", "nearbyint(f64)f64", "lrint(f64)i64", "lround(f64)i64", "llrint(f64)i64",
    "fabs(f64)f64", "fmod(f64,f64)f64", "fmax(f64,f64)f64", "fmin(f64,f64)f64", "frexp(f64,*i32)f64",
    "ldexp(f64,i32)f64", "modf(f64,*f64)f64", "copysign(f64,f64)f64", "nextafter(f64,f64)f64", "scalbn(f64,i32)f64",
    "fma(f64,f64,f64)f64", "fmaf(f32,f32,f32)f32", "fabsf(f32)f32", "sqrtf(f32)f32", "floorf(f32)f32",
    "ceilf(f32)f32", "roundf(f32)f32", "truncf(f32)f32", "fminf(f32,f32)f32", "fmaxf(f32,f32)f32", "powf(f32,f32)f32",
    "fesetround(i32)i32", "fegetround()i32", "_setjmp(*i64)i32", "longjmp(*i64,i32)void", "__mc_errno()*i32",
    "time(*i64)i64", "clock()i64", "clock_gettime(i32,*crt.Timespec)i32", "localtime_r(*i64,*crt.Tm)*crt.Tm",
    "gmtime_r(*i64,*crt.Tm)*crt.Tm", "mktime(*crt.Tm)i64", "gettimeofday(*crt.Timeval,*u8)i32", "isalpha(i32)i32",
    "isdigit(i32)i32", "isalnum(i32)i32", "isspace(i32)i32", "isupper(i32)i32", "islower(i32)i32", "isxdigit(i32)i32",
    "isprint(i32)i32", "toupper(i32)i32", "tolower(i32)i32", "strtoimax(*i8,**i8,i32)i64",
    "strtoumax(*i8,**i8,i32)u64", "alloca(u64)*u8", "clock_getres(i32,*crt.Timespec)i32",
    "nanosleep(*crt.Timespec,*crt.Timespec)i32", "clock_nanosleep(i32,i32,*crt.Timespec,*crt.Timespec)i32",
    "read(i32,*u8,u64)i64", "write(i32,*u8,u64)i64", "pread(i32,*u8,u64,i64)i64", "pwrite(i32,*u8,u64,i64)i64",
    "close(i32)i32", "lseek(i32,i64,i32)i64", "dup(i32)i32", "dup2(i32,i32)i32", "pipe(*i32)i32", "fsync(i32)i32",
    "fdatasync(i32)i32", "ftruncate(i32,i64)i32", "truncate(*i8,i64)i32", "posix_fallocate(i32,i64,i64)i32",
    "isatty(i32)i32", "access(*i8,i32)i32", "unlink(*i8)i32", "rmdir(*i8)i32", "rename(*i8,*i8)i32",
    "symlink(*i8,*i8)i32", "readlink(*i8,*i8,u64)i64", "getcwd(*i8,u64)*i8", "chdir(*i8)i32", "getpid()i32",
    "getppid()i32", "gettid()i32", "getuid()u32", "geteuid()u32", "getgid()u32", "getegid()u32", "sysconf(i32)i64",
    "getpagesize()i32", "sleep(u32)u32", "usleep(u32)i32", "syscall(i64,*crt.Va,i64)i64", "gethostname(*i8,u64)i32",
    "open(*i8,i32,*crt.Va,i64)i32", "openat(i32,*i8,i32,*crt.Va,i64)i32", "creat(*i8,u32)i32",
    "fcntl(i32,i32,*crt.Va,i64)i32", "stat(*i8,*crt.Stat)i32", "lstat(*i8,*crt.Stat)i32", "fstat(i32,*crt.Stat)i32",
    "fstatat(i32,*i8,*crt.Stat,i32)i32", "mkdir(*i8,u32)i32", "chmod(*i8,u32)i32", "fchmod(i32,u32)i32",
    "umask(u32)u32", "mmap(*u8,u64,i32,i32,i32,i64)*u8", "munmap(*u8,u64)i32", "mprotect(*u8,u64,i32)i32",
    "madvise(*u8,u64,i32)i32", "msync(*u8,u64,i32)i32", "memfd_create(*i8,u32)i32", "ioctl(i32,u64,*crt.Va,i64)i32",
    "getrandom(*u8,u64,u32)i64", "getentropy(*u8,u64)i32", "sched_yield()i32", "sched_getcpu()i32",
    "__mc_progname()**i8", "opendir(*i8)*crt.Dir", "fdopendir(i32)*crt.Dir", "readdir(*crt.Dir)*crt.Dirent",
    "rewinddir(*crt.Dir)void", "closedir(*crt.Dir)i32", "dirfd(*crt.Dir)i32", "regcomp(*crt.RegexT,*i8,i32)i32",
    "regexec(*crt.RegexT,*i8,u64,*crt.RegmatchT,i32)i32", "regfree(*crt.RegexT)void",
    "regerror(i32,*crt.RegexT,*i8,u64)u64", "posix_memalign(**u8,u64,u64)i32", "aligned_alloc(u64,u64)*u8",
    "memalign(u64,u64)*u8", "atexit(fn)i32", "setenv(*i8,*i8,i32)i32", "unsetenv(*i8)i32", "realpath(*i8,*i8)*i8",
    "open_memstream(**i8,*u64)*crt.File", "fdopen(i32,*i8)*crt.File", "fileno(*crt.File)i32",
    "sscanf(*i8,*i8,*crt.Va,i64)i32", "fscanf(*crt.File,*i8,*crt.Va,i64)i32", "vsscanf(*i8,*i8,crt.VaList)i32",
    "vfscanf(*crt.File,*i8,crt.VaList)i32", "deflateInit2(*crt.ZStream,i32,i32,i32,i32,i32)i32",
    "deflate(*crt.ZStream,i32)i32", "deflateEnd(*crt.ZStream)i32", "deflateReset(*crt.ZStream)i32",
    "inflateInit2(*crt.ZStream,i32)i32", "inflate(*crt.ZStream,i32)i32", "inflateEnd(*crt.ZStream)i32",
    "inflateReset(*crt.ZStream)i32", "compress2(*u8,*u64,*u8,u64,i32)i32", "uncompress(*u8,*u64,*u8,u64)i32",
    "crc32(u64,*u8,u32)u64", "crc32_z(u64,*u8,u64)u64", "adler32(u64,*u8,u32)u64", "adler32_z(u64,*u8,u64)u64",
    "gzopen(*i8,*i8)*crt.GzFile", "gzdopen(i32,*i8)*crt.GzFile", "gzwrite(*crt.GzFile,*u8,u32)i32",
    "gzputs(*crt.GzFile,*i8)i32", "gzputc(*crt.GzFile,i32)i32", "gzread(*crt.GzFile,*u8,u32)i32",
    "gzgetc(*crt.GzFile)i32", "gzgets(*crt.GzFile,*i8,i32)*i8", "gzeof(*crt.GzFile)i32",
    "gzflush(*crt.GzFile,i32)i32", "gzclose(*crt.GzFile)i32", "gzerror(*crt.GzFile,*i32)*i8",
    "pthread_create(*u64,*crt.PthreadAttr,fn,*u8)i32", "pthread_join(u64,**u8)i32", "pthread_detach(u64)i32",
    "pthread_exit(*u8)never", "pthread_self()u64", "pthread_equal(u64,u64)i32",
    "pthread_attr_init(*crt.PthreadAttr)i32", "pthread_attr_destroy(*crt.PthreadAttr)i32",
    "pthread_attr_setstacksize(*crt.PthreadAttr,u64)i32", "pthread_attr_getstacksize(*crt.PthreadAttr,*u64)i32",
    "pthread_attr_setdetachstate(*crt.PthreadAttr,i32)i32", "pthread_attr_getdetachstate(*crt.PthreadAttr,*i32)i32",
    "pthread_mutex_init(*crt.PthreadMutex,*crt.PthreadMutexattr)i32", "pthread_mutex_destroy(*crt.PthreadMutex)i32",
    "pthread_mutex_lock(*crt.PthreadMutex)i32", "pthread_mutex_trylock(*crt.PthreadMutex)i32",
    "pthread_mutex_timedlock(*crt.PthreadMutex,*crt.Timespec)i32", "pthread_mutex_unlock(*crt.PthreadMutex)i32",
    "pthread_mutexattr_init(*crt.PthreadMutexattr)i32", "pthread_mutexattr_destroy(*crt.PthreadMutexattr)i32",
    "pthread_mutexattr_settype(*crt.PthreadMutexattr,i32)i32",
    "pthread_mutexattr_gettype(*crt.PthreadMutexattr,*i32)i32",
    "pthread_cond_init(*crt.PthreadCond,*crt.PthreadCondattr)i32", "pthread_cond_destroy(*crt.PthreadCond)i32",
    "pthread_cond_wait(*crt.PthreadCond,*crt.PthreadMutex)i32",
    "pthread_cond_timedwait(*crt.PthreadCond,*crt.PthreadMutex,*crt.Timespec)i32",
    "pthread_cond_signal(*crt.PthreadCond)i32", "pthread_cond_broadcast(*crt.PthreadCond)i32",
    "pthread_condattr_init(*crt.PthreadCondattr)i32", "pthread_condattr_destroy(*crt.PthreadCondattr)i32",
    "pthread_condattr_setclock(*crt.PthreadCondattr,i32)i32",
    "pthread_rwlock_init(*crt.PthreadRwlock,*crt.PthreadRwlockattr)i32",
    "pthread_rwlock_destroy(*crt.PthreadRwlock)i32", "pthread_rwlock_rdlock(*crt.PthreadRwlock)i32",
    "pthread_rwlock_tryrdlock(*crt.PthreadRwlock)i32", "pthread_rwlock_wrlock(*crt.PthreadRwlock)i32",
    "pthread_rwlock_trywrlock(*crt.PthreadRwlock)i32", "pthread_rwlock_unlock(*crt.PthreadRwlock)i32",
    "pthread_once(*i32,fn)i32", "pthread_key_create(*u32,fn)i32", "pthread_key_delete(u32)i32",
    "pthread_getspecific(u32)*u8", "pthread_setspecific(u32,*u8)i32", "pthread_spin_init(*i32,i32)i32",
    "pthread_spin_destroy(*i32)i32", "pthread_spin_lock(*i32)i32", "pthread_spin_trylock(*i32)i32",
    "pthread_spin_unlock(*i32)i32", "pthread_setname_np(u64,*i8)i32", "pthread_getname_np(u64,*i8,u64)i32",
    "pthread_setcancelstate(i32,*i32)i32", "pthread_getcpuclockid(u64,*i32)i32",
];

// CrtSig: the types std.crt's own function has.
struct CrtSig {
    List<str> params = List<str>();
    str ret = "void";
}

fn crtSig(view str line) : (str, CrtSig) {
    let open = line.find("(") ?? 0;
    let close = line.rfind(")") ?? open;
    let ps = line.sub(open + 1, close);
    (line.sub(0, open), CrtSig { params: ps == "" ? List<str>() : ps.split(","), ret: line.sub(close + 1, line.len()) })
}

const CRT_VARS = ["stdin", "stdout", "stderr", "environ"];

fn newEmitter(ast.Prog prog, str pkg) : Emitter {
    var e = Emitter { prog: prog, pkg: pkg };
    for k in KEYWORDS { ref e.topNames.set(k, true); }
    for f in CRT_FUNCS {
        let (name, sig) = crtSig(f);
        ref e.crtSigs.set(name, sig);
    }
    ref e.crtTypes.set("MC_FILE", "crt.File");
    ref e.crtTypes.set("timeval", "crt.Timeval");
    ref e.crtTypes.set("timespec", "crt.Timespec");
    ref e.crtTypes.set("tm", "crt.Tm");
    ref e.crtTypes.set("stat", "crt.Stat");
    ref e.crtTypes.set("dirent", "crt.Dirent");
    ref e.crtTypes.set("__mc_dir", "crt.Dir");
    ref e.crtTypes.set("__mc_regex", "crt.RegexT");
    ref e.crtTypes.set("__mc_regmatch", "crt.RegmatchT");
    ref e.crtTypes.set("z_stream_s", "crt.ZStream");
    ref e.crtTypes.set("gzFile_s", "crt.GzFile");
    ref e.crtTypes.set("__mc_pthread_attr", "crt.PthreadAttr");
    ref e.crtTypes.set("__mc_pthread_mutex", "crt.PthreadMutex");
    ref e.crtTypes.set("__mc_pthread_mutexattr", "crt.PthreadMutexattr");
    ref e.crtTypes.set("__mc_pthread_cond", "crt.PthreadCond");
    ref e.crtTypes.set("__mc_pthread_condattr", "crt.PthreadCondattr");
    ref e.crtTypes.set("__mc_pthread_rwlock", "crt.PthreadRwlock");
    ref e.crtTypes.set("__mc_pthread_rwlockattr", "crt.PthreadRwlockattr");
    e
}

fn isKeyword(view str s) : bool {
    for k in KEYWORDS {
        if k == s { return true; }
    }
    false
}

// emitProgram writes the whole Bismuth module.
fn emitProgram(ref Emitter e, view List<str> sources) : str {
    ref e.out.write("// Code generated by bic transpile --lang c from {sources.join(", ")}; DO NOT EDIT.\n");
    ref e.out.write("//\n// C translated keeping its meaning: unsafe code over raw pointers (see\n// docs/transpile.md, C mode). Rewrite it into idiomatic Bismuth step by step.\n\n");
    ref e.out.write("import {e.crtImport};\n\n");
    ref e.assignNames();
    ref e.emitRecords();
    ref e.emitGlobals();
    ref e.emitFunctions();
    e.out.str()
}

impl Emitter {
    fn w(ref self, view str s) { ref self.out.write(s); }
    fn line(ref self, view str s) {
        var i = 0;
        while i < self.ind { ref self.out.write("    "); i += 1; }
        ref self.out.write(s);
        ref self.out.write("\n");
    }
    fn note(ref self, view str s) { ref self.notes.push(s); }
    fn err(ref self, view str s) { ref self.errors.push(s); }

    // newTmp: a name for a temporary that no C name of the function or
    // file uses (the locals are named before the body is written).
    fn newTmp(ref self, view str base) : str {
        loop {
            self.tmp += 1;
            let n = "{base}{self.tmp}";
            if !self.localNames.has(n) && !self.topNames.has(n) {
                ref self.localNames.set(n, true);
                return n;
            }
        }
    }

    // ------------------------------------------------------------ names

    // isExternName: whether --extern leaves function name, when no C file
    // defines it, to an `export c fn` of the program or a linked C library
    fn isExternName(view self, view str name) : bool {
        for p in self.externPrefixes {
            if name.startsWith(p) { return true; }
        }
        false
    }

    fn uniqueTop(ref self, view str base) : str {
        var name = base;
        if name == "" { name = "anon"; }
        if name == "_" { name = "c_"; }
        if self.topNames.has(name) || name.startsWith("__") {
            var n = name;
            if n.startsWith("__") { n = "c{n}"; }
            var k = 1;
            var cand = n;
            if self.topNames.has(cand) {
                // the same order as a search from n_ (k 1), n_2, n_3...,
                // without the names it already found taken: many C files
                // with the same static function (from a header) were
                // quadratic
                k = self.topNext.get(n) ?? 1;
                cand = k == 1 ? "{n}_" : "{n}_{k}";
                while self.topNames.has(cand) {
                    k += 1;
                    cand = "{n}_{k}";
                }
                ref self.topNext.set(n, k);
            }
            name = cand;
        }
        ref self.topNames.set(name, true);
        name
    }

    // mergeRecords makes one record of each struct that several C files
    // declare alike: their types then name the same Bismuth struct.
    fn mergeRecords(ref self) {
        var Map<str, int> byTag = Map<str, int>();
        self.recFirst = List<int>();
        for r in 0..self.prog.recs.len() { ref self.recFirst.push(-1); }
        for r in 0..self.prog.recs.len() {
            let rec = self.prog.recs[r];
            if !rec.complete { continue; }
            let c = ref self.firstLike(r);
            if c != r {
                self.prog.recs[r].alias = c;
            } else {
                if rec.tag != "" {
                    if byTag.has(rec.tag) { ref byTag.set(rec.tag, -1); } else { ref byTag.set(rec.tag, r); }
                }
            }
        }
        // an incomplete struct takes the one complete struct of its tag;
        // when no file completes the tag (an opaque handle, such as
        // Vulkan's VkDevice_T), its incomplete structs are one record, as
        // C makes them compatible across files
        var Map<str, int> opened = Map<str, int>();
        for r in 0..self.prog.recs.len() {
            let rec = self.prog.recs[r];
            if rec.complete || rec.tag == "" { continue; }
            if byTag.has(rec.tag) {
                let c = byTag.get(rec.tag) ?? -1;
                if c >= 0 { self.prog.recs[r].alias = c; }
                continue;
            }
            let key = rec.isUnion ? "union {rec.tag}" : "struct {rec.tag}";
            let first = opened.get(key);
            if first != null {
                self.prog.recs[r].alias = first;
            } else {
                ref opened.set(key, r);
            }
        }
        for t in 0..self.prog.types.len() {
            let r = self.prog.types[t].rec;
            if r >= 0 && self.prog.recs[r].alias >= 0 { self.prog.types[t].rec = self.prog.recs[r].alias; }
        }
    }

    // firstLike: the first complete record that is the same struct as r,
    // which may be r. The structs inside r are compared first: C has no
    // struct inside itself.
    fn firstLike(ref self, int r) : int {
        if self.recFirst[r] >= 0 { return self.recFirst[r]; }
        for m in self.prog.recs[r].members {
            var t = m.ty;
            while t >= 0 && self.prog.types[t].kind == ast.TY_ARRAY { t = self.prog.types[t].base; }
            if t < 0 { continue; }
            let k = self.prog.types[t].kind;
            if k != ast.TY_STRUCT && k != ast.TY_UNION { continue; }
            let inner = self.prog.types[t].rec;
            if self.prog.recs[inner].complete { let _ = ref self.firstLike(inner); }
        }
        let key = self.recordKeyAt(r, 0, true);
        let c = self.recCanon.get(key) ?? r;
        if c == r { ref self.recCanon.set(key, r); }
        self.recFirst[r] = c;
        c
    }

    // recordKeyAt: what makes two records the same struct. A member's type
    // counts whole, pointer targets included: a struct of char pointers and
    // one of WCHAR pointers are two structs.
    fn recordKeyAt(view self, int r, int depth, bool inside) : str {
        let rec = self.prog.recs[r];
        var b = StrBuf.new();
        ref b.write("{rec.tag}|{rec.isUnion}|{rec.size}|{rec.packed}");
        for m in rec.members {
            ref b.write("|{m.name}:{m.offset}:{m.bitWidth}:{m.bitOffset}:");
            self.typeKey(ref b, m.ty, depth, inside);
        }
        b.str()
    }

    // inside: ty is part of the struct, and not what a pointer in it points to
    fn typeKey(view self, ref StrBuf b, int ty, int depth, bool inside = false) {
        if ty < 0 {
            ref b.write("-");
            return;
        }
        let t = self.prog.types[ty];
        // a struct with a tag is its tag: its size is 0 in a file where it
        // is incomplete (struct table *t) and known in another, and those
        // must stay one record. One that is inside is complete, and another
        // file may have another struct of its tag
        if (t.kind == ast.TY_STRUCT || t.kind == ast.TY_UNION) && self.prog.recs[t.rec].tag != "" {
            ref b.write("{t.kind}:{self.prog.recs[t.rec].tag}");
            if inside { ref b.write("#{self.recFirst[t.rec]}"); }
            return;
        }
        ref b.write("{t.kind}.{t.size}.{t.isUnsigned}");
        if depth > 8 { return; }
        if t.kind == ast.TY_PTR || t.kind == ast.TY_ARRAY {
            ref b.write("[{t.arrayLen}](");
            self.typeKey(ref b, t.base, depth + 1, inside && t.kind == ast.TY_ARRAY);
            ref b.write(")");
        } else if t.kind == ast.TY_STRUCT || t.kind == ast.TY_UNION {
            let rr = self.prog.recs[t.rec];
            if rr.tag == "" { ref b.write("\{{self.recordKeyAt(t.rec, depth + 1, inside)}\}"); } else { ref b.write(":{rr.tag}"); }
        } else if t.kind == ast.TY_FUNC {
            ref b.write("(");
            self.typeKey(ref b, t.ret, depth + 1);
            for pa in t.params {
                ref b.write(",");
                self.typeKey(ref b, pa, depth + 1);
            }
            ref b.write(t.variadic ? ",...)" : ")");
        }
    }

    fn assignNames(ref self) {
        ref self.mergeRecords();
        // records first: their names are types
        for r in 0..self.prog.recs.len() {
            if self.prog.recs[r].alias >= 0 { continue; }
            let tag = self.prog.recs[r].tag;
            let crtName = self.crtTypes.get(tag);
            if crtName != null {
                self.prog.recs[r].biName = crtName;
                continue;
            }
            var base = tag;
            if base == "" { base = "Anon{r}"; }
            self.prog.recs[r].biName = ref self.uniqueTop(base);
        }
        for r in 0..self.prog.recs.len() {
            let a = self.prog.recs[r].alias;
            if a >= 0 { self.prog.recs[r].biName = self.prog.recs[a].biName; }
        }
        // which objects code refers to
        var Map<int, bool> referenced = Map<int, bool>();
        for nd in self.prog.nodes {
            if nd.kind == ast.ND_VAR { ref referenced.set(nd.obj, true); }
        }
        for o in self.prog.globals {
            let ob = self.prog.objs[o];
            self.prog.objs[o].used = referenced.has(o) || ob.ctor >= 0 || ob.dtor >= 0;
        }
        // definitions: one per name (static ones per C file)
        var Map<str, int> defs = Map<str, int>();
        for o in self.prog.globals {
            let ob = self.prog.objs[o];
            if !ob.isDefinition { continue; }
            // a static local never names another definition (f_x may be a function too)
            let key = ob.isStaticLocal ? "local:{o}" : ob.isStatic ? "{ob.tu}:{ob.name}" : ob.name;
            let prev = defs.get(key);
            if prev != null {
                // a tentative definition met again (int x; int x = 1;): one object
                self.prog.objs[o].dup = true;
                self.prog.objs[o].biName = self.prog.objs[prev].biName;
                if ob.init >= 0 && self.prog.objs[prev].init < 0 { self.prog.objs[prev].init = ob.init; }
                continue;
            }
            ref defs.set(key, o);
            var base = ob.name;
            if !ob.isFunction { base = "g_{ob.name}"; }
            if ob.isFunction && ob.name == "main" && !ob.isStatic {
                base = "cmain";
                self.mainObj = o;
            }
            self.prog.objs[o].biName = ref self.uniqueTop(base);
        }
        // declarations: the definition in their C file, then a global one, then libc
        for o in self.prog.globals {
            let ob = self.prog.objs[o];
            if ob.isDefinition { continue; }
            var d = defs.get("{ob.tu}:{ob.name}");
            if d == null { d = defs.get(ob.name); }
            if d != null {
                self.prog.objs[o].biName = self.prog.objs[d].biName;
                self.prog.objs[o].linked = true;
                self.prog.objs[o].def = d;
                if ob.used { self.prog.objs[d].used = true; }
                continue;
            }
            var isCrt = ob.isFunction && self.crtSigs.has(ob.name);
            if isCrt && self.otherRecords(ob.name, ob.ty) {
                // the program's own C library: its FILE is not std.crt's
                isCrt = false;
                ref self.note("function {ob.name} is declared with a struct of the program's own, so it is not std.crt's");
            }
            if !ob.isFunction {
                for v in CRT_VARS { if v == ob.name { isCrt = true; } }
            }
            if isCrt {
                self.prog.objs[o].biName = "crt.{ob.name}";
                self.prog.objs[o].isBuiltin = true;
                continue;
            }
            if ob.isFunction && ob.isWeak { ref self.weakNull.set(ob.name, true); }
            let ext = defs.get("extern:{ob.name}");
            if ext != null {
                self.prog.objs[o].biName = self.prog.objs[ext].biName;
                self.prog.objs[o].dup = true;
                if ob.used { self.prog.objs[ext].used = true; }
                continue;
            }
            ref defs.set("extern:{ob.name}", o);
            var base = ob.name;
            if !ob.isFunction { base = "g_{ob.name}"; }
            // C startup code calls a main that another module defines
            if ob.isFunction && ob.name == "main" { base = "cmain"; }
            self.prog.objs[o].biName = ref self.uniqueTop(base);
        }
        // struct member names
        for r in 0..self.prog.recs.len() {
            var used = Map<str, bool>();
            for i in 0..self.prog.recs[r].members.len() {
                let m = self.prog.recs[r].members[i];
                if m.isBitfield { continue; }
                var n = m.name;
                if n == "" { n = "anon{i}"; }
                if isKeyword(n) { n = "{n}_"; }
                if n == "_" { n = "c_"; }
                while used.has(n) { n = "{n}_"; }
                ref used.set(n, true);
                self.prog.recs[r].members[i].biName = n;
            }
        }
    }

    // otherRecords: function name, declared with type ty, has a pointer to
    // a struct where std.crt's has one to another struct.
    fn otherRecords(view self, view str name, int ty) : bool {
        let sig = self.crtSigs.get(name);
        if sig == null { return false; }
        let c = self.prog.types[ty];
        for i, p in c.params {
            if i < sig.params.len() && self.otherRecord(p, sig.params[i]) { return true; }
        }
        self.otherRecord(c.ret, sig.ret)
    }

    fn otherRecord(view self, int t, view str crt) : bool {
        let c = self.prog.types[t];
        if c.kind != ast.TY_PTR || !crt.startsWith("*") { return false; }
        let k = self.prog.types[c.base].kind;
        if k != ast.TY_STRUCT && k != ast.TY_UNION { return false; }
        crt.startsWith("*crt.") && self.biType(t) != crt
    }

    // emits: whether a definition is written out (static ones nobody uses are not).
    fn emits(view self, int o) : bool {
        let ob = self.prog.objs[o];
        if !ob.isDefinition || ob.dup || ob.isBuiltin { return false; }
        if ob.isStatic && !ob.used && !ob.fnAddrTaken { return false; }
        true
    }

    // ------------------------------------------------------------ types

    fn biType(view self, int t) : str {
        let c = self.prog.types[t];
        match c.kind {
            ast.TY_VOID => "u8",
            ast.TY_BOOL => "u8",
            ast.TY_CHAR => c.isUnsigned ? "u8" : "i8",
            ast.TY_SHORT => c.isUnsigned ? "u16" : "i16",
            ast.TY_INT => c.isUnsigned ? "u32" : "i32",
            ast.TY_LONG => c.isUnsigned ? "u64" : "i64",
            ast.TY_INT128 => c.isUnsigned ? "crt.U128" : "crt.I128",
            ast.TY_FLOAT => "f32",
            ast.TY_DOUBLE => "f64",
            ast.TY_VALIST => "crt.VaList",
            ast.TY_PTR => {
                let b = self.prog.types[c.base];
                if b.kind == ast.TY_FUNC { return self.fnPtrType(c.base); }
                "*{self.biType(c.base)}"
            },
            ast.TY_ARRAY => "[{c.arrayLen < 0 ? 0 : c.arrayLen}]{self.biType(c.base)}",
            ast.TY_STRUCT | ast.TY_UNION => self.prog.recs[c.rec].biName,
            ast.TY_FUNC => self.fnPtrType(t),
            _ => "u8",
        }
    }

    fn fnPtrType(view self, int ft) : str {
        let c = self.prog.types[ft];
        var b = StrBuf.new();
        ref b.write("extern c fn(");
        var List<str> ps = List<str>();
        let sret = self.isRecord(c.ret);
        if sret { ref ps.push("*{self.biType(c.ret)}"); }
        for p in c.params { ref ps.push(self.isRecord(p) ? "*{self.biType(p)}" : self.biType(p)); }
        if c.variadic {
            ref ps.push("*crt.Va");
            ref ps.push("i64");
        }
        ref b.write(ps.join(", "));
        ref b.write(")");
        if !sret && self.prog.types[c.ret].kind != ast.TY_VOID { ref b.write(" : {self.biType(c.ret)}"); }
        b.str()
    }

    // isRecord: a struct or union (or va_list), which C function pointers pass by address here.
    fn isRecord(view self, int t) : bool {
        let k = self.prog.types[t].kind;
        k == ast.TY_STRUCT || k == ast.TY_UNION || k == ast.TY_VALIST
    }

    // lowered: calls of function type ft through a C pointer pass records by address.
    fn lowered(view self, int ft) : bool {
        let c = self.prog.types[ft];
        if self.isRecord(c.ret) { return true; }
        for p in c.params { if self.isRecord(p) { return true; } }
        false
    }

    fn isVoid(view self, int t) : bool { self.prog.types[t].kind == ast.TY_VOID }
    fn isFnPtr(view self, int t) : bool {
        let c = self.prog.types[t];
        c.kind == ast.TY_PTR && self.prog.types[c.base].kind == ast.TY_FUNC
    }

    fn zeroOf(view self, int t) : str {
        let c = self.prog.types[t];
        match c.kind {
            ast.TY_FLOAT => "0.0f32",
            ast.TY_DOUBLE => "0.0f64",
            ast.TY_PTR => {
                if self.isFnPtr(t) { return "core.bitcast<{self.biType(t)}>(u64(0))"; }
                "mem.null<{self.biType(c.base)}>()"
            },
            ast.TY_ARRAY => "[{self.zeroOf(c.base)}; {c.arrayLen < 0 ? 0 : c.arrayLen}]",
            ast.TY_STRUCT | ast.TY_UNION => "{self.prog.recs[c.rec].biName} \{\}",
            ast.TY_VALIST => "crt.VaList \{\}",
            ast.TY_INT128 => "{self.biType(t)} \{\}",
            _ => "{self.biType(t)}(0)",
        }
    }

    // ------------------------------------------------------------ records

    fn emitRecords(ref self) {
        for r in 0..self.prog.recs.len() {
            let rec = self.prog.recs[r];
            if rec.biName.startsWith("crt.") || rec.alias >= 0 { continue; }
            if !rec.complete {
                ref self.w("struct {rec.biName} \{\}\n\n");
                continue;
            }
            if rec.isUnion {
                var unit = 1;
                var ut = "u8";
                if rec.align >= 8 { unit = 8; ut = "u64"; }
                else if rec.align == 4 { unit = 4; ut = "u32"; }
                else if rec.align == 2 { unit = 2; ut = "u16"; }
                let n = rec.size / unit;
                var names = StrBuf.new();
                for i, m in rec.members {
                    if i > 0 { ref names.write(", "); }
                    ref names.write(m.name == "" ? "(anonymous)" : m.name);
                }
                ref self.w("// union of {names.str()}\n");
                let lead = rec.align > 8 ? "@align({rec.align}) " : "";
                ref self.w("struct {rec.biName} \{\n    {lead}[{n}]{ut} raw = [0; {n}];\n\}\n\n");
                continue;
            }
            ref self.w("struct {rec.biName}{rec.packed ? " packed" : ""} \{\n");
            // fields at their C offsets; bit-fields live in byte runs
            var cursor = 0;
            var pad = 0;
            var i = 0;
            let ms = rec.members;
            // the first field carries the alignment that the fields do not
            // give: that of bit-fields' types and of aligned(n)
            var fieldAlign = 1;
            if !rec.packed {
                for m in ms {
                    if !m.isBitfield { fieldAlign = max(fieldAlign, self.prog.types[m.ty].align); }
                }
            }
            var lead = rec.align > fieldAlign ? "@align({rec.align}) " : "";
            let leads = lead != "";
            while i < ms.len() {
                let m = ms[i];
                if m.isBitfield {
                    // the bytes this run of bit-fields covers
                    var lo = m.offset + m.bitOffset / 8;
                    var hi = m.offset + (m.bitOffset + m.bitWidth + 7) / 8;
                    var j = i + 1;
                    while j < ms.len() && ms[j].isBitfield {
                        let b = ms[j];
                        if b.bitWidth > 0 {
                            let h2 = b.offset + (b.bitOffset + b.bitWidth + 7) / 8;
                            if h2 > hi { hi = h2; }
                        }
                        j += 1;
                    }
                    if m.bitWidth == 0 { lo = cursor; }
                    if lo < cursor { lo = cursor; }
                    if lo > cursor {
                        ref self.w("    [{lo - cursor}]u8 pad{pad} = [0; {lo - cursor}];\n");
                        pad += 1;
                    }
                    if hi > lo {
                        ref self.w("    {lead}[{hi - lo}]u8 bits{lo} = [0; {hi - lo}];\n");
                        lead = "";
                        cursor = hi;
                    }
                    i = j;
                    continue;
                }
                let mt = self.prog.types[m.ty];
                let natural = rec.packed ? cursor : alignUp(cursor, mt.align);
                if m.offset > natural {
                    ref self.w("    [{m.offset - cursor}]u8 pad{pad} = [0; {m.offset - cursor}];\n");
                    pad += 1;
                }
                if lead == "" && mt.raised && !rec.packed { lead = "@align({mt.align}) "; }
                ref self.w("    {lead}{self.biType(m.ty)} {m.biName} = {self.zeroOf(m.ty)};\n");
                lead = "";
                cursor = m.offset + mt.size;
                i += 1;
            }
            // a packed struct has the alignment that its first field asks for
            let natSize = alignUp(cursor, rec.packed && !leads ? 1 : rec.align);
            if rec.size > natSize {
                ref self.w("    [{rec.size - cursor}]u8 pad{pad} = [0; {rec.size - cursor}];\n");
            }
            ref self.w("\}\n\n");
        }
    }

    // ------------------------------------------------------------ globals

    fn emitGlobals(ref self) {
        for o in self.prog.globals {
            let ob = self.prog.objs[o];
            if ob.isFunction || !self.emits(o) { continue; }
            let t = self.biType(ob.ty);
            let room = ref self.flexRoom(o);
            if ob.init >= 0 && room == "" && self.leaves(ob.init, IMAGE_MIN) >= IMAGE_MIN && ref self.emitImage(o) { continue; }
            ref self.w("fn {ob.biName}() : *{t} unsafe \{\n");
            if ob.init < 0 {
                ref self.w("    core.static<{t}>(\"{self.pkg}.{ob.biName}\")\n\}\n\n");
                continue;
            }
            let store = room == "" ? "core.static<{t}>(\"{self.pkg}.{ob.biName}\")" : "mem.cast<{t}>(core.static<{room}>(\"{self.pkg}.{ob.biName}\"))";
            ref self.w("    let p = {store};\n");
            ref self.w("    let done = core.static<u8>(\"{self.pkg}.{ob.biName}.init\");\n");
            ref self.w("    if *done == 0 \{\n        *done = 1;\n");
            self.ind = 2;
            self.curFn = -1;
            ref self.initInto("p[0]", ob.ty, ob.init);
            self.ind = 1;
            ref self.w("    \}\n    p\n\}\n\n");
        }
        // extern variables nobody defines become link-time C symbols: unsupported
        for o in self.prog.globals {
            let ob = self.prog.objs[o];
            if ob.isFunction || ob.isBuiltin || ob.isDefinition || ob.linked || ob.dup || !ob.used { continue; }
            if ob.isExtern {
                ref self.note("extern variable {ob.name} is not defined: it is zero storage here");
                let t = self.biType(ob.ty);
                ref self.w("fn {ob.biName}() : *{t} unsafe \{ core.static<{t}>(\"{self.pkg}.{ob.biName}\") \}\n\n");
            }
        }
    }

    // flexRoom writes the type of the storage of variable o when o is a
    // struct whose initializer gives elements to its last member, an array
    // with no length: the struct and then space for them. It gives the
    // type's name, or "".
    fn flexRoom(ref self, int o) : str {
        let ob = self.prog.objs[o];
        if ob.init < 0 || self.prog.types[ob.ty].kind != ast.TY_STRUCT { return ""; }
        let rec = self.prog.recs[self.prog.types[ob.ty].rec];
        let last = rec.members.len() - 1;
        let it = self.prog.inits[ob.init];
        if last < 0 || last >= it.kids.len() || it.kids[last] < 0 { return ""; }
        let mt = self.prog.types[rec.members[last].ty];
        if mt.kind != ast.TY_ARRAY || mt.arrayLen >= 0 { return ""; }
        let n = self.prog.types[self.prog.inits[it.kids[last]].ty].arrayLen;
        if n <= 0 { return ""; }
        let room = ref self.uniqueTop("{ob.biName}_room");
        ref self.w("struct {room} \{\n    {self.biType(ob.ty)} head = {self.zeroOf(ob.ty)};\n");
        ref self.w("    [{n}]{self.biType(mt.base)} tail = [{self.zeroOf(mt.base)}; {n}];\n\}\n\n");
        room
    }

    // leaves counts the scalars that init sets, up to about max.
    fn leaves(view self, int init, int max) : int {
        if init < 0 { return 0; }
        let it = self.prog.inits[init];
        if it.strBytes >= 0 { return self.prog.strs[it.strBytes].len(); }
        if it.expr >= 0 { return 1; }
        var n = 0;
        for k in it.kids {
            n += self.leaves(k, max - n);
            if n >= max { break; }
        }
        n
    }

    // emitImage writes variable o, with a large initializer: a read-only
    // array of its bytes, functions that store the parts that are no
    // constants, and the accessor. It gives false, and writes nothing, when
    // the initializer has no image.
    fn emitImage(ref self, int o) : bool {
        let ob = self.prog.objs[o];
        let size = self.prog.types[ob.ty].size;
        var im = Image { data: List<u8>.withCapacity(size) };
        for i in 0..size { ref im.data.push(0); }
        self.fillImage(ref im, "p[0]", ob.ty, ob.init, 0);
        if !im.ok { return false; }
        let t = self.biType(ob.ty);
        // elements as wide as the variable's alignment allows
        let align = self.prog.types[ob.ty].align;
        let w = align >= 4 ? 4 : (align == 2 ? 2 : 1);
        let n = size / w;
        let et = w == 4 ? "u32" : (w == 2 ? "u16" : "u8");
        let data = ref self.uniqueTop("{ob.biName}_data");
        ref self.w("const [{n}]{et} {data} = [");
        for i in 0..n {
            var v = 0;
            var k = w - 1;
            while k >= 0 {
                v = (v << 8) | int(im.data[i * w + k]);
                k -= 1;
            }
            ref self.w(i % 32 == 0 ? "\n    {v}," : " {v},");
        }
        ref self.w("\n];\n\n");
        var List<str> fills = List<str>();
        self.curFn = -1;
        self.ind = 1;
        for i, r in im.rest {
            if i % REST_MAX == 0 {
                if i > 0 { ref self.w("\}\n\n"); }
                ref fills.push(ref self.uniqueTop("{ob.biName}_fill"));
                ref self.w("@noinline\nfn {fills[fills.len() - 1]}(*{t} p) unsafe \{\n");
            }
            ref self.initInto(r.place, r.ty, r.init);
        }
        if fills.len() > 0 { ref self.w("\}\n\n"); }
        ref self.w("fn {ob.biName}() : *{t} unsafe \{\n");
        ref self.w("    let p = core.static<{t}>(\"{self.pkg}.{ob.biName}\");\n");
        ref self.w("    let done = core.static<u8>(\"{self.pkg}.{ob.biName}.init\");\n");
        ref self.w("    if *done == 0 \{\n        *done = 1;\n");
        ref self.w("        mem.cast<[{n}]{et}>(p)[0] = {data};\n");
        for f in fills { ref self.w("        {f}(p);\n"); }
        ref self.w("    \}\n    p\n\}\n\n");
        true
    }

    fn putImage(view self, ref Image im, int off, int size, i64 v) {
        if off + size > im.data.len() {
            im.ok = false;
            return;
        }
        for i in 0..size { im.data[off + i] = u8.wrap(v >> i64(i * 8)); }
    }

    // fillImage puts initializer init, of type ty, at byte off of im; place
    // is the variable's part there.
    fn fillImage(view self, ref Image im, view str place, int ty, int init, int off) {
        if init < 0 || !im.ok { return; }
        let it = self.prog.inits[init];
        let t = self.prog.types[ty];
        if it.strBytes >= 0 {
            // the terminating 0 may not fit
            for i, b in self.prog.strs[it.strBytes] {
                if i < t.size { self.putImage(ref im, off + i, 1, i64(b)); }
            }
            return;
        }
        if it.expr >= 0 {
            if t.kind == ast.TY_FLOAT || t.kind == ast.TY_DOUBLE {
                var ok = true;
                let f = self.floatConst(it.expr, ref ok);
                if ok {
                    if t.kind == ast.TY_FLOAT { self.putImage(ref im, off, 4, i64(core.bitcast<u32>(f32(f)))); } else { self.putImage(ref im, off, 8, core.bitcast<i64>(f)); }
                    return;
                }
            } else if t.size <= 8 && (t.kind == ast.TY_PTR || self.prog.isInteger(ty)) && self.isIntConst(it.expr) {
                var ok = true;
                let v = self.prog.eval(it.expr, ref ok);
                if ok {
                    self.putImage(ref im, off, t.size, v);
                    return;
                }
            }
            ref im.rest.push(Rest { place: place, ty: ty, init: init });
            return;
        }
        if t.kind == ast.TY_ARRAY {
            let es = self.prog.types[t.base].size;
            for i, k in it.kids { self.fillImage(ref im, "{place}[{i}]", t.base, k, off + i * es); }
            return;
        }
        if t.kind != ast.TY_STRUCT && t.kind != ast.TY_UNION {
            ref im.rest.push(Rest { place: place, ty: ty, init: init });
            return;
        }
        let rec = self.prog.recs[t.rec];
        for i, k in it.kids {
            if k < 0 { continue; }
            let m = rec.members[i];
            if !m.isBitfield {
                let at = rec.isUnion ? "mem.cast<{self.biType(m.ty)}>(mem.addr({place}))[0]" : "{place}.{m.biName}";
                self.fillImage(ref im, at, m.ty, k, off + m.offset);
                continue;
            }
            let e = self.prog.inits[k].expr;
            if e < 0 { continue; }
            var ok = self.isIntConst(e) && off + m.offset + m.unitSize <= im.data.len();
            let v = ok ? self.prog.eval(e, ref ok) : 0;
            if !ok {
                im.ok = false;
                return;
            }
            for b in 0..m.bitWidth {
                let at = off * 8 + m.offset * 8 + m.bitOffset + b;
                let bit = u8.wrap(1 << (at % 8));
                im.data[at / 8] = ((v >> i64(b)) & 1) != 0 ? im.data[at / 8] | bit : im.data[at / 8] & ~bit;
            }
        }
    }

    // isIntConst: an integer constant with no floating-point part (a null
    // pointer too), whose value Prog.eval has.
    fn isIntConst(view self, int n) : bool {
        let nd = self.prog.nodes[n];
        if nd.kind == ast.ND_CAST && self.prog.types[nd.ty].kind == ast.TY_PTR { return self.isIntConst(nd.lhs); }
        if !self.prog.isInteger(nd.ty) || self.prog.types[nd.ty].size > 8 { return false; }
        if nd.kind == ast.ND_CAST && self.prog.types[self.prog.nodes[nd.lhs].ty].kind == ast.TY_PTR { return false; }
        match nd.kind {
            ast.ND_NUM => true,
            ast.ND_CAST | ast.ND_NEG | ast.ND_BITNOT | ast.ND_NOT => self.isIntConst(nd.lhs),
            ast.ND_COND => self.isIntConst(nd.cond) && self.isIntConst(nd.then) && self.isIntConst(nd.els),
            _ => self.isConstExpr(n) && self.isIntConst(nd.lhs) && self.isIntConst(nd.rhs),
        }
    }

    // floatConst is the value of a floating constant: a number, its
    // negative, and conversions.
    fn floatConst(view self, int n, ref bool ok) : f64 {
        let nd = self.prog.nodes[n];
        if !self.prog.isFlonum(nd.ty) {
            if !self.isIntConst(n) { ok = false; return 0.0; }
            let v = self.prog.eval(n, ref ok);
            return self.prog.types[nd.ty].isUnsigned ? f64(core.bitcast<u64>(v)) : f64(v);
        }
        if nd.kind == ast.ND_NUM { return nd.fval; }
        if nd.kind == ast.ND_NEG { return -self.floatConst(nd.lhs, ref ok); }
        if nd.kind == ast.ND_CAST {
            let f = self.floatConst(nd.lhs, ref ok);
            return self.prog.types[nd.ty].kind == ast.TY_FLOAT ? f64(f32(f)) : f;
        }
        ok = false;
        0.0
    }

    // initInto writes statements storing initializer init (of type ty) into place.
    fn initInto(ref self, str place, int ty, int init) {
        if init < 0 { return; }
        let it = self.prog.inits[init];
        // the elements of an array with no length are behind the struct (flexRoom)
        if it.expr < 0 && self.prog.types[ty].kind == ast.TY_ARRAY && self.prog.types[ty].arrayLen < 0 && self.prog.types[it.ty].arrayLen > 0 {
            ref self.initInto("mem.cast<{self.biType(it.ty)}>(mem.addr({place}))[0]", it.ty, init);
            return;
        }
        let whole = ref self.initValue(ty, init);
        if whole != null {
            ref self.line("{place} = {whole};");
            return;
        }
        let k = self.prog.types[ty].kind;
        if it.expr >= 0 {
            ref self.storeTo(place, ty, it.expr);
            return;
        }
        if k == ast.TY_ARRAY {
            let et = self.prog.types[ty].base;
            let n = self.prog.types[ty].arrayLen;
            for i, kid in it.kids {
                if n >= 0 && i >= n { break; }
                if kid >= 0 { ref self.initInto("{place}[{i}]", et, kid); }
            }
            return;
        }
        let r = self.prog.types[ty].rec;
        let rec = self.prog.recs[r];
        for i, kid in it.kids {
            if kid < 0 { continue; }
            let m = rec.members[i];
            if m.isBitfield {
                let iv = self.prog.inits[kid];
                if iv.expr >= 0 {
                    let v = ref self.exprV(iv.expr);
                    ref self.line(self.bitStore("mem.addr({place})", r, i, v));
                }
                continue;
            }
            if rec.isUnion {
                ref self.initInto("mem.cast<{self.biType(m.ty)}>(mem.addr({place}))[0]", m.ty, kid);
            } else {
                ref self.initInto("{place}.{m.biName}", m.ty, kid);
            }
        }
    }

    // storeTo writes the value of expression n to place (a struct copy or a scalar).
    fn storeTo(ref self, view str place, int ty, int n) {
        let v = ref self.exprV(n);
        let cast = self.otherPointer(self.prog.nodes[n].ty, ty);
        ref self.line(cast ? "{place} = core.bitcast<{self.biType(ty)}>({v});" : "{place} = {v};");
    }

    // initValue: the whole initializer as one Bismuth value, when every part is a
    // constant scalar (arrays of numbers: the tables).
    fn initValue(ref self, int ty, int init) : str? {
        let it = self.prog.inits[init];
        let k = self.prog.types[ty].kind;
        if it.strBytes >= 0 {
            let et = self.prog.types[ty].base;
            let bytes = self.prog.strs[it.strBytes];
            let n = self.prog.types[ty].arrayLen;
            let w = self.prog.types[et].size;
            var b = StrBuf.new();
            ref b.write("[");
            for i in 0..n {
                if i > 0 { ref b.write(", "); }
                var i64 v = 0;
                var kk = w - 1;
                while kk >= 0 {
                    let bi = i * w + kk;
                    if bi < bytes.len() { v = (v << 8) | i64(bytes[bi]); }
                    kk -= 1;
                }
                if w == 1 && !self.prog.types[et].isUnsigned && v >= 128 { v -= 256; }
                ref b.write("{v}");
            }
            ref b.write("]");
            return b.str();
        }
        if it.expr >= 0 {
            if !self.prog.isScalar(ty) { return null; }
            if !self.isConstExpr(it.expr) { return null; }
            return ref self.exprV(it.expr);
        }
        if k == ast.TY_ARRAY {
            let et = self.prog.types[ty].base;
            if !self.prog.isNumeric(et) { return null; }
            let n = self.prog.types[ty].arrayLen;
            var b = StrBuf.new();
            ref b.write("[");
            for i in 0..n {
                if i > 0 { ref b.write(", "); }
                if i < it.kids.len() && it.kids[i] >= 0 {
                    let v = ref self.initValue(et, it.kids[i]);
                    if v == null { return null; }
                    ref b.write(v);
                } else {
                    ref b.write(self.zeroOf(et));
                }
            }
            ref b.write("]");
            return b.str();
        }
        null
    }

    fn isConstExpr(view self, int n) : bool {
        let nd = self.prog.nodes[n];
        match nd.kind {
            ast.ND_NUM => true,
            ast.ND_CAST => self.prog.isNumeric(nd.ty) && self.isConstExpr(nd.lhs),
            ast.ND_NEG | ast.ND_BITNOT | ast.ND_NOT => self.isConstExpr(nd.lhs),
            ast.ND_ADD | ast.ND_SUB | ast.ND_MUL | ast.ND_DIV | ast.ND_MOD | ast.ND_BITAND | ast.ND_BITOR | ast.ND_BITXOR |
                ast.ND_SHL | ast.ND_SHR | ast.ND_EQ | ast.ND_NE | ast.ND_LT | ast.ND_LE | ast.ND_LOGAND | ast.ND_LOGOR =>
                self.isConstExpr(nd.lhs) && self.isConstExpr(nd.rhs),
            ast.ND_COND => self.isConstExpr(nd.cond) && self.isConstExpr(nd.then) && self.isConstExpr(nd.els),
            _ => false,
        }
    }

    // ------------------------------------------------------------ functions

    fn emitFunctions(ref self) {
        // which functions are used as values: those are C-callable
        var Map<int, int> refs = Map<int, int>();
        for nd in self.prog.nodes {
            if nd.kind == ast.ND_VAR && self.prog.objs[nd.obj].isFunction { ref refs.set(nd.obj, (refs.get(nd.obj) ?? 0) + 1); }
        }
        for nd in self.prog.nodes {
            if nd.kind == ast.ND_CALL {
                let c = self.prog.nodes[nd.lhs];
                if c.kind == ast.ND_VAR { ref refs.set(c.obj, (refs.get(c.obj) ?? 0) - 1); }
            }
        }
        for o, k in refs {
            if k > 0 {
                self.prog.objs[o].fnAddrTaken = true;
                ref self.cabi.set(self.prog.objs[o].biName, true);
            }
        }
        // a constructor or destructor whose attribute stands at a declaration
        for o in self.prog.globals {
            let ob = self.prog.objs[o];
            if ob.def < 0 { continue; }
            if ob.ctor >= 0 { self.prog.objs[ob.def].ctor = ob.ctor; }
            if ob.dtor >= 0 { self.prog.objs[ob.def].dtor = ob.dtor; }
        }
        for o in self.prog.globals {
            if self.prog.objs[o].dtor >= 0 && self.emits(o) {
                self.prog.objs[o].fnAddrTaken = true;
                ref self.cabi.set(self.prog.objs[o].biName, true);
            }
        }
        // functions declared but defined nowhere (and not libc): extern C
        for o in self.prog.globals {
            let ob = self.prog.objs[o];
            if !ob.isFunction || ob.isBuiltin || ob.isDefinition || ob.linked || ob.dup || !ob.used { continue; }
            let c = self.prog.types[ob.ty];
            if self.isExternName(ob.name) {
                if c.variadic {
                    ref self.err("function {ob.name} is variadic: --extern can't leave it to the linker");
                } else if ob.biName != ob.name {
                    ref self.err("function {ob.name} is extern, but its name is taken in the module");
                } else {
                    var List<str> eps = List<str>();
                    for i, p in c.params { ref eps.push("{self.biType(p)} a{i}"); }
                    let eret = self.isVoid(c.ret) ? "" : " : {self.biType(c.ret)}";
                    ref self.w("extern c fn {ob.name}({eps.join(", ")}){eret};\n\n");
                }
                continue;
            }
            ref self.note("function {ob.name} is declared but not defined: it panics when called");
            var b = StrBuf.new();
            ref b.write("fn {ob.biName}(");
            var List<str> ps = List<str>();
            for i, p in c.params { ref ps.push("{self.biType(p)} a{i}"); }
            if c.variadic {
                ref ps.push("*crt.Va va_args");
                ref ps.push("i64 va_count");
            }
            ref b.write(ps.join(", "));
            ref b.write(")");
            if !self.isVoid(c.ret) { ref b.write(" : {self.biType(c.ret)}"); }
            ref b.write(" \{\n    panic(\"C function {ob.name} is declared but not defined\")\n\}\n\n");
            ref self.w(b.str());
        }
        for o in self.prog.globals {
            let ob = self.prog.objs[o];
            if !ob.isFunction || ob.body < 0 || !self.emits(o) { continue; }
            ref self.emitFunction(o);
        }
        for name, ty in self.crtValues {
            let c = self.prog.types[ty];
            var List<str> ps = List<str>();
            var List<str> cargs = List<str>();
            for i, p in c.params {
                ref ps.push("{self.biType(p)} a{i}");
                ref cargs.push("a{i}");
            }
            let ret = self.isVoid(c.ret) ? "" : " : {self.biType(c.ret)}";
            let sig = self.crtSigs.get(name);
            var call = "";
            if sig != null && !c.variadic && sig.params.len() == cargs.len() {
                for i, p in c.params { cargs[i] = crtConv(cargs[i], self.biType(p), sig.params[i]); }
            }
            call = "crt.{name}({cargs.join(", ")})";
            if sig != null && !self.isVoid(c.ret) { call = crtConv(call, sig.ret, self.biType(c.ret)); }
            ref self.w("fn crt_{name}({ps.join(", ")}){ret} unsafe \{ {call} \}\n\n");
        }
        let startup = ref self.emitStartup();
        if self.mainObj >= 0 {
            let mo = self.prog.objs[self.mainObj];
            let mt = self.prog.types[mo.ty];
            var call = "{mo.biName}()";
            if mo.params.len() >= 2 {
                call = "{mo.biName}(crt.argc(), mem.cast<*i8>(crt.argv()))";
            }
            ref self.w("fn main() unsafe \{\n");
            if startup != "" { ref self.w("    {startup}();\n"); }
            if self.isVoid(mt.ret) {
                ref self.w("    {call};\n    crt.exit(0);\n\}\n");
            } else {
                ref self.w("    let rc = {call};\n    crt.exit(i32.wrap(rc));\n\}\n");
            }
        }
    }

    // emitStartup writes the function that does what C does before main: it
    // registers the destructors and calls the constructors, the lowest
    // priority first. A module with no main has it too, for the program to
    // call. It gives the function's name, or "" when there is nothing to do.
    fn emitStartup(ref self) : str {
        var List<(int, int, str)> steps = List<(int, int, str)>();
        for i, o in self.prog.globals {
            let ob = self.prog.objs[o];
            if !ob.isFunction || !ob.isDefinition || !self.emits(o) { continue; }
            // destructors run in the opposite order of their registration
            if ob.dtor >= 0 { ref steps.push((ob.dtor, i, "let _ = crt.atexit({ref self.fnValue(o)});")); }
            if ob.ctor >= 0 {
                let call = self.prog.types[ob.ty].params.len() == 0 ? "{ob.biName}()" : "";
                if call == "" {
                    ref self.err("constructor {ob.name} has parameters");
                } else {
                    ref steps.push((ob.ctor, i, self.isVoid(self.prog.types[ob.ty].ret) ? "{call};" : "\{ let _ = {call}; \}"));
                }
            }
        }
        if steps.len() == 0 { return ""; }
        ref steps.stableSortByInPlace((a, b) => a.0 < b.0);
        let name = ref self.uniqueTop("runConstructors");
        ref self.w("// what C does before main\nfn {name}() unsafe \{\n");
        ref self.w("    let done = core.static<u8>(\"{self.pkg}.{name}\");\n    if *done != 0 \{ return; \}\n    *done = 1;\n");
        for s in steps { ref self.w("    {s.2}\n"); }
        ref self.w("\}\n\n");
        if self.mainObj < 0 { ref self.note("the module has constructors and no main: the program must call {name} first"); }
        name
    }

    fn emitFunction(ref self, int o) {
        self.curFn = o;
        self.tmp = 0;
        self.localNames = Map<str, bool>();
        self.caseMarks = Map<int, int>();
        let ob = self.prog.objs[o];
        let ft = self.prog.types[ob.ty];
        // names: parameters, then locals, unique in the function
        for k in KEYWORDS { ref self.localNames.set(k, true); }
        // the fixed names of the code written for assignments, increments,
        // bit-fields and gotos: a C local of the same name is renamed
        for k in TEMP_NAMES { ref self.localNames.set(k, true); }
        for p in ob.params { self.prog.objs[p].biName = ref self.localName(self.prog.objs[p].name); }
        for l in ob.locals {
            if self.prog.objs[l].biName == "" { self.prog.objs[l].biName = ref self.localName(self.prog.objs[l].name); }
        }
        var sig = StrBuf.new();
        let lower = self.cabi.has(ob.biName) && self.lowered(ob.ty);
        self.retOut = "";
        if lower && self.isRecord(ft.ret) { self.retOut = ref self.localName("ret_out"); }
        // C's inline and noinline are the same hints in Bismuth
        if ob.noInline { ref sig.write("@noinline\n"); } else if ob.isInline { ref sig.write("@inline\n"); }
        ref sig.write("fn ");
        ref sig.write(ob.biName);
        ref sig.write("(");
        var List<str> ps = List<str>();
        if self.retOut != "" { ref ps.push("*{self.biType(ft.ret)} {self.retOut}"); }
        for p in ob.params {
            let po = self.prog.objs[p];
            if lower && self.isRecord(po.ty) {
                ref ps.push("*{self.biType(po.ty)} {po.biName}_p");
            } else {
                ref ps.push("{self.biType(po.ty)} {po.addrTaken ? "{po.biName}_in" : po.biName}");
            }
        }
        if ft.variadic {
            ref ps.push("*crt.Va va_args");
            ref ps.push("i64 va_count");
        }
        ref sig.write(ps.join(", "));
        ref sig.write(")");
        if self.retOut == "" && !self.isVoid(ft.ret) { ref sig.write(" : {self.biType(ft.ret)}"); }
        ref sig.write(" unsafe \{\n");
        ref self.w(sig.str());
        self.ind = 1;
        // __builtin_frame_address: the backend lays the least aligned locals
        // out last, in one order or the other, so the higher of the first
        // and the last of them is at the top of the frame
        if ob.usesFrame { ref self.line("var u8 frame_a = 0;"); }
        for p in ob.params {
            let po = self.prog.objs[p];
            if lower && self.isRecord(po.ty) {
                ref self.line("var {self.biType(po.ty)} {po.biName} = {po.biName}_p[0];");
            } else if po.addrTaken {
                ref self.line("var {self.biType(po.ty)} {po.biName} = {po.biName}_in;");
            }
        }
        for l in ob.locals {
            let lo = self.prog.objs[l];
            if self.isParam(o, l) { continue; }
            ref self.line("var {self.biType(lo.ty)} {lo.biName} = {self.zeroOf(lo.ty)};");
        }
        if ob.usesFrame { ref self.line("var u8 frame_b = 0;"); }
        // gotos Bismuth can express directly, or the state machine
        self.sm = !self.gotosStructured(ob.body);
        if self.sm {
            ref self.emitStateMachine(ob.body);
        } else {
            ref self.stmtList(ob.body);
        }
        if self.retOut == "" && !self.isVoid(ft.ret) && !self.endsInReturn(ob.body) {
            ref self.line("return {self.zeroOf(ft.ret)};");
        }
        self.retOut = "";
        ref self.w("\}\n\n");
        self.curFn = -1;
    }

    fn isParam(view self, int f, int l) : bool {
        for p in self.prog.objs[f].params {
            if p == l { return true; }
        }
        false
    }

    fn localName(ref self, view str base) : str {
        var n = base;
        if n == "" { n = "v"; }
        if n == "_" || n.startsWith("__") { n = "c{n}"; }   // _ alone is no name in Bismuth
        if self.localNames.has(n) || self.topNames.has(n) {
            var k = 1;
            var cand = "{n}_";
            while self.localNames.has(cand) || self.topNames.has(cand) {
                k += 1;
                cand = "{n}_{k}";
            }
            n = cand;
        }
        ref self.localNames.set(n, true);
        n
    }

    // endsInReturn: the last statement of b is a return. A block's
    // statements of -1 (declarations with nothing to run) do not count.
    fn endsInReturn(view self, int b) : bool {
        if b < 0 { return false; }
        let nd = self.prog.nodes[b];
        if nd.kind == ast.ND_RETURN { return true; }
        if nd.kind != ast.ND_BLOCK { return false; }
        var i = nd.kids.len() - 1;
        while i >= 0 && nd.kids[i] < 0 { i -= 1; }
        i >= 0 && self.endsInReturn(nd.kids[i])
    }

    // ------------------------------------------------------------ goto analysis

    // gotosStructured: every goto of the function body jumps forward to a
    // label in its own region or an enclosing one, and every case label is at
    // the top of its switch's region (regions as the emitter writes them).
    fn gotosStructured(view self, int body) : bool {
        var List<GotoSite> gotos = List<GotoSite>();
        var Map<str, GotoSite> labels = Map<str, GotoSite>();
        var List<int> path = List<int>();
        var ok = true;
        var nextRegion = 1;
        self.collectRegion(body, 0, ref path, ref gotos, ref labels, ref ok, ref nextRegion);
        if !ok { return false; }
        for g in gotos {
            let l = labels.get(g.label);
            if l == null { return false; }
            // the label's region must be on the goto's path, before the goto's position there
            let lp = l.path;
            if lp.len() == 0 { return false; }
            let lregion = lp[lp.len() - 2];
            let lidx = lp[lp.len() - 1];
            var found = false;
            var k = 0;
            while k + 1 < g.path.len() {
                if g.path[k] == lregion {
                    found = true;
                    if g.path[k + 1] >= lidx { return false; }
                    break;
                }
                k += 2;
            }
            if !found { return false; }
        }
        true
    }

    // collectRegion walks the statements of one emitted region (its id) the
    // way stmtList flattens them; path holds (region, index) pairs.
    fn collectRegion(view self, int n, int region, ref List<int> path, ref List<GotoSite> gotos, ref Map<str, GotoSite> labels, ref bool ok, ref int nextRegion) {
        var List<int> flat = List<int>();
        self.flatten(n, ref flat);
        var idx = 0;
        for s in flat {
            ref path.push(region);
            ref path.push(idx);
            self.collectStmt(s, ref path, ref gotos, ref labels, ref ok, ref nextRegion);
            ref path.pop();
            ref path.pop();
            idx += 1;
        }
    }

    fn collectStmt(view self, int s, ref List<int> path, ref List<GotoSite> gotos, ref Map<str, GotoSite> labels, ref bool ok, ref int nextRegion) {
        let nd = self.prog.nodes[s];
        match nd.kind {
            ast.ND_GOTO => { ref gotos.push(GotoSite { label: nd.name, path: path.clone() }); },
            ast.ND_LABEL => { ref labels.set(nd.name, GotoSite { label: nd.name, path: path.clone() }); },
            ast.ND_IF => {
                let r1 = nextRegion;
                nextRegion += 1;
                self.collectRegion(nd.then, r1, ref path, ref gotos, ref labels, ref ok, ref nextRegion);
                if nd.els >= 0 {
                    let r2 = nextRegion;
                    nextRegion += 1;
                    self.collectRegion(nd.els, r2, ref path, ref gotos, ref labels, ref ok, ref nextRegion);
                }
                self.collectExpr(nd.cond, ref ok);
            },
            ast.ND_FOR | ast.ND_DO => {
                let r1 = nextRegion;
                nextRegion += 1;
                self.collectRegion(nd.body, r1, ref path, ref gotos, ref labels, ref ok, ref nextRegion);
                self.collectExpr(nd.cond, ref ok);
                self.collectExpr(nd.inc, ref ok);
            },
            ast.ND_SWITCH => {
                // the body is one region; every case must be at its top level
                let r1 = nextRegion;
                nextRegion += 1;
                var List<int> flat = List<int>();
                self.flatten(nd.body, ref flat);
                var Map<int, bool> top = Map<int, bool>();
                for f in flat {
                    if self.prog.nodes[f].kind == ast.ND_CASE { ref top.set(f, true); }
                }
                for c in nd.kids {
                    if !top.has(c) { ok = false; }
                }
                self.collectRegion(nd.body, r1, ref path, ref gotos, ref labels, ref ok, ref nextRegion);
            },
            ast.ND_EXPR_STMT => { self.collectExpr(nd.lhs, ref ok); },
            ast.ND_RETURN => { if nd.lhs >= 0 { self.collectExpr(nd.lhs, ref ok); } },
            _ => {},
        }
    }

    // collectExpr: a statement expression may have labels inside when its own
    // gotos are structured.
    fn collectExpr(view self, int n0, ref bool ok) {
        var n = n0;
        while n >= 0 && self.prog.nodes[n].kind == ast.ND_CAST && self.isVoid(self.prog.nodes[n].ty) { n = self.prog.nodes[n].lhs; }
        if n < 0 { return; }
        let nd = self.prog.nodes[n];
        if nd.kind == ast.ND_STMT_EXPR {
            if self.hasLabelOrGoto(nd.body) && !self.gotosStructured(nd.body) { ok = false; }
        }
    }

    fn hasLabelOrGoto(view self, int n) : bool {
        if n < 0 { return false; }
        let nd = self.prog.nodes[n];
        if nd.kind == ast.ND_LABEL || nd.kind == ast.ND_GOTO { return true; }
        for k in nd.kids {
            if self.prog.nodes[k].kind >= ast.ND_BLOCK && self.hasLabelOrGoto(k) { return true; }
        }
        if nd.kind >= ast.ND_BLOCK {
            if self.hasLabelOrGoto(nd.then) || self.hasLabelOrGoto(nd.els) || self.hasLabelOrGoto(nd.body) || self.hasLabelOrGoto(nd.init) { return true; }
        }
        false
    }

    // flatten: the statements of a region, blocks and labels/cases opened up
    // (a label or case becomes a mark followed by its statement).
    fn flatten(view self, int n, ref List<int> out) {
        if n < 0 { return; }
        let nd = self.prog.nodes[n];
        if nd.kind == ast.ND_BLOCK {
            for k in nd.kids { self.flatten(k, ref out); }
            return;
        }
        if nd.kind == ast.ND_LABEL || nd.kind == ast.ND_CASE {
            ref out.push(n);
            self.flatten(nd.body, ref out);
            return;
        }
        ref out.push(n);
    }

    // ------------------------------------------------------------ statements

    fn stmtList(ref self, int n) {
        var List<int> flat = List<int>();
        self.flatten(n, ref flat);
        for s in flat { ref self.stmt(s); }
    }

    fn block(ref self, int n) {
        self.ind += 1;
        ref self.stmtList(n);
        self.ind -= 1;
    }

    fn stmt(ref self, int s) {
        let nd = self.prog.nodes[s];
        match nd.kind {
            ast.ND_EMPTY => {},
            ast.ND_BLOCK => { ref self.stmtList(s); },
            ast.ND_EXPR_STMT => { ref self.exprStmt(nd.lhs); },
            ast.ND_RETURN => {
                if nd.lhs < 0 {
                    ref self.line("return;");
                } else if self.isVoid(self.prog.nodes[nd.lhs].ty) {
                    ref self.exprStmt(nd.lhs);
                    ref self.line("return;");
                } else if self.retOut != "" {
                    let v = ref self.exprV(nd.lhs);
                    ref self.line("{self.retOut}[0] = {v};");
                    ref self.line("return;");
                } else {
                    let v = ref self.exprV(nd.lhs);
                    ref self.line("return {v};");
                }
            },
            ast.ND_IF => {
                let c = ref self.exprB(nd.cond);
                ref self.line("if {c} \{");
                ref self.block(nd.then);
                if nd.els >= 0 {
                    ref self.line("\} else \{");
                    ref self.block(nd.els);
                }
                ref self.line("\}");
            },
            ast.ND_FOR => {
                if nd.init >= 0 { ref self.stmt(nd.init); }
                self.tmp += 1;
                let id = self.tmp;
                let needCont = nd.inc >= 0 && self.hasContinue(nd.body);
                ref self.breakTargets.push(0);
                ref self.contTargets.push(needCont ? id : 0);
                ref self.line("loop \{");
                self.ind += 1;
                if nd.cond >= 0 {
                    let c = ref self.exprB(nd.cond);
                    ref self.line("if !({c}) \{ break; \}");
                }
                ref self.stmtList(nd.body);
                if needCont { ref self.line("cont{id}:"); }
                if nd.inc >= 0 { ref self.exprStmt(nd.inc); }
                self.ind -= 1;
                ref self.line("\}");
                ref self.breakTargets.pop();
                ref self.contTargets.pop();
            },
            ast.ND_DO => {
                self.tmp += 1;
                let id = self.tmp;
                let needCont = self.hasContinue(nd.body);
                ref self.breakTargets.push(0);
                ref self.contTargets.push(needCont ? id : 0);
                ref self.line("loop \{");
                self.ind += 1;
                ref self.stmtList(nd.body);
                if needCont { ref self.line("cont{id}:"); }
                let c = ref self.exprB(nd.cond);
                ref self.line("if !({c}) \{ break; \}");
                self.ind -= 1;
                ref self.line("\}");
                ref self.breakTargets.pop();
                ref self.contTargets.pop();
            },
            ast.ND_SWITCH => { ref self.switchStmt(s); },
            ast.ND_CASE => {
                let m = self.caseMarks.get(s);
                if m != null { ref self.line("case{m}:"); }
            },
            ast.ND_BREAK => {
                if self.breakTargets.len() == 0 { ref self.err("break outside a loop"); return; }
                let t = self.breakTargets[self.breakTargets.len() - 1];
                if t > 0 { ref self.line("goto brk{t};"); } else { ref self.line("break;"); }
            },
            ast.ND_CONTINUE => {
                // the innermost loop's (a switch doesn't take continue)
                var i = self.contTargets.len() - 1;
                while i >= 0 && self.contTargets[i] < 0 { i -= 1; }
                if i < 0 { ref self.err("continue outside a loop"); return; }
                let t = self.contTargets[i];
                if t > 0 { ref self.line("goto cont{t};"); } else { ref self.line("continue;"); }
            },
            ast.ND_GOTO => { ref self.line("goto L_{nd.name};"); },
            ast.ND_LABEL => { ref self.line("L_{nd.name}:"); },
            _ => { ref self.err("unexpected statement kind {nd.kind}"); },
        }
    }

    fn hasContinue(view self, int n) : bool {
        if n < 0 { return false; }
        let nd = self.prog.nodes[n];
        match nd.kind {
            ast.ND_CONTINUE => true,
            ast.ND_FOR | ast.ND_DO => false,
            ast.ND_BLOCK => {
                for k in nd.kids { if self.hasContinue(k) { return true; } }
                false
            },
            ast.ND_IF => self.hasContinue(nd.then) || self.hasContinue(nd.els),
            ast.ND_SWITCH | ast.ND_LABEL | ast.ND_CASE => self.hasContinue(nd.body),
            _ => false,
        }
    }

    fn switchStmt(ref self, int s) {
        let nd = self.prog.nodes[s];
        self.tmp += 1;
        let id = self.tmp;
        let ct = self.prog.nodes[nd.cond].ty;
        let bt = self.biType(ct);
        let v = ref self.exprV(nd.cond);
        ref self.line("\{");
        self.ind += 1;
        var sv = "sw{id}";
        if self.localNames.has(sv) || self.topNames.has(sv) { sv = ref self.newTmp("sw_"); }
        ref self.line("let {bt} {sv} = {v};");
        // dispatch: a match whose arms jump to the case marks
        var defaultMark = -1;
        var List<str> arms = List<str>();
        for c in nd.kids {
            self.tmp += 1;
            let m = self.tmp;
            ref self.caseMarks.set(c, m);
            let cn = self.prog.nodes[c];
            if cn.isDefault {
                defaultMark = m;
                continue;
            }
            if cn.ival == cn.ival2 {
                ref arms.push("{self.caseLit(cn.ival, ct)} => \{ goto case{m}; \},");
            } else {
                ref arms.push("{self.caseLit(cn.ival, ct)}..={self.caseLit(cn.ival2, ct)} => \{ goto case{m}; \},");
            }
        }
        if arms.len() > 0 {
            ref self.line("match {sv} \{");
            self.ind += 1;
            for a in arms { ref self.line(a); }
            if defaultMark >= 0 { ref self.line("_ => \{ goto case{defaultMark}; \},"); } else { ref self.line("_ => \{ goto brk{id}; \},"); }
            self.ind -= 1;
            ref self.line("\}");
        } else if defaultMark >= 0 {
            ref self.line("goto case{defaultMark};");
        } else {
            ref self.line("goto brk{id};");
        }
        ref self.breakTargets.push(id);
        ref self.contTargets.push(-1);
        ref self.stmtList(nd.body);
        ref self.breakTargets.pop();
        ref self.contTargets.pop();
        ref self.line("brk{id}:");
        self.ind -= 1;
        ref self.line("\}");
    }

    // caseLit: a case's value in the type t of what the switch looks at, as C
    // converts it: case 0x8000000b of an int is negative
    fn caseLit(view self, i64 v, int t) : str {
        let c = self.prog.types[t];
        let x = ast.truncInt(v, c.size, c.isUnsigned);
        c.isUnsigned ? "{core.bitcast<u64>(x)}" : "{x}"
    }

    // ------------------------------------------------------------ the state machine

    // emitStateMachine: for a function with gotos Bismuth can't express, the
    // body becomes `loop { match st { ... } }`: every label and every point
    // control flow joins starts a state.
    fn emitStateMachine(ref self, int body) {
        var sm = StateMachine {};
        ref sm.newState();       // state 0: the entry
        ref self.smLower(ref sm, body, -1, -1);
        ref sm.add(SmOp { kind: SM_FALL_END });
        // resolve labels
        ref self.line("var int st = 0;");
        ref self.line("loop \{");
        self.ind += 1;
        ref self.line("match st \{");
        self.ind += 1;
        for i in 0..sm.states.len() {
            ref self.line("{i} => \{");
            self.ind += 1;
            for op in sm.states[i] { ref self.smOp(ref sm, op); }
            self.ind -= 1;
            ref self.line("\},");
        }
        ref self.line("_ => \{ return{self.retZero()}; \},");
        self.ind -= 1;
        ref self.line("\}");
        self.ind -= 1;
        ref self.line("\}");
    }

    fn retZero(view self) : str {
        let rt = self.prog.types[self.prog.objs[self.curFn].ty].ret;
        if self.isVoid(rt) || self.retOut != "" { return ""; }
        " {self.zeroOf(rt)}"
    }

    fn smOp(ref self, ref StateMachine sm, SmOp op) {
        match op.kind {
            SM_STMT => { ref self.stmt(op.node); },
            SM_JUMP => {
                ref self.line("st = {sm.target(op)};");
                ref self.line("continue;");
            },
            SM_COND_JUMP => {
                let c = ref self.exprB(op.node);
                ref self.line("if {op.negate ? "!(" : ""}{c}{op.negate ? ")" : ""} \{ st = {sm.target(op)}; continue; \}");
            },
            SM_SWITCH => {
                let nd = self.prog.nodes[op.node];
                let ct = self.prog.nodes[nd.cond].ty;
                let v = ref self.exprV(nd.cond);
                ref self.line("match {v} \{");
                self.ind += 1;
                var deflt = op.target;
                for i, c in nd.kids {
                    let cn = self.prog.nodes[c];
                    let tgt = sm.caseStates[op.extra + i];
                    if cn.isDefault { deflt = tgt; continue; }
                    if cn.ival == cn.ival2 {
                        ref self.line("{self.caseLit(cn.ival, ct)} => \{ st = {tgt}; \},");
                    } else {
                        ref self.line("{self.caseLit(cn.ival, ct)}..={self.caseLit(cn.ival2, ct)} => \{ st = {tgt}; \},");
                    }
                }
                ref self.line("_ => \{ st = {deflt}; \},");
                self.ind -= 1;
                ref self.line("\}");
                ref self.line("continue;");
            },
            SM_RETURN => { ref self.stmt(op.node); },
            SM_FALL_END => {
                let rt = self.prog.types[self.prog.objs[self.curFn].ty].ret;
                if self.isVoid(rt) || self.retOut != "" { ref self.line("return;"); } else { ref self.line("return {self.zeroOf(rt)};"); }
            },
            _ => {},
        }
    }

    // smLower appends the statements of n to the state machine; brk/cont are
    // the states break and continue go to (-1: none).
    fn smLower(ref self, ref StateMachine sm, int n, int brk, int cont) {
        if n < 0 { return; }
        let nd = self.prog.nodes[n];
        match nd.kind {
            ast.ND_BLOCK => { for k in nd.kids { ref self.smLower(ref sm, k, brk, cont); } },
            ast.ND_LABEL => {
                let st = ref sm.labelState(nd.name);
                ref sm.add(SmOp { kind: SM_JUMP, target: st });
                ref sm.start(st);
                ref self.smLower(ref sm, nd.body, brk, cont);
            },
            ast.ND_GOTO => {
                let st = ref sm.labelState(nd.name);
                ref sm.add(SmOp { kind: SM_JUMP, target: st });
                ref sm.start(ref sm.newState());
            },
            ast.ND_IF => {
                let els = ref sm.newState();
                let end = ref sm.newState();
                ref sm.add(SmOp { kind: SM_COND_JUMP, node: nd.cond, negate: true, target: els });
                ref self.smLower(ref sm, nd.then, brk, cont);
                ref sm.add(SmOp { kind: SM_JUMP, target: end });
                ref sm.start(els);
                ref self.smLower(ref sm, nd.els, brk, cont);
                ref sm.add(SmOp { kind: SM_JUMP, target: end });
                ref sm.start(end);
            },
            ast.ND_FOR => {
                if nd.init >= 0 { ref self.smLower(ref sm, nd.init, brk, cont); }
                let top = ref sm.newState();
                let next = ref sm.newState();
                let end = ref sm.newState();
                ref sm.add(SmOp { kind: SM_JUMP, target: top });
                ref sm.start(top);
                if nd.cond >= 0 { ref sm.add(SmOp { kind: SM_COND_JUMP, node: nd.cond, negate: true, target: end }); }
                ref self.smLower(ref sm, nd.body, end, next);
                ref sm.add(SmOp { kind: SM_JUMP, target: next });
                ref sm.start(next);
                if nd.inc >= 0 {
                    let es = ref self.prog.addNode(ast.Node { kind: ast.ND_EXPR_STMT, lhs: nd.inc });
                    ref self.smLower(ref sm, es, -1, -1);
                }
                ref sm.add(SmOp { kind: SM_JUMP, target: top });
                ref sm.start(end);
            },
            ast.ND_DO => {
                let top = ref sm.newState();
                let next = ref sm.newState();
                let end = ref sm.newState();
                ref sm.add(SmOp { kind: SM_JUMP, target: top });
                ref sm.start(top);
                ref self.smLower(ref sm, nd.body, end, next);
                ref sm.add(SmOp { kind: SM_JUMP, target: next });
                ref sm.start(next);
                ref sm.add(SmOp { kind: SM_COND_JUMP, node: nd.cond, negate: false, target: top });
                ref sm.add(SmOp { kind: SM_JUMP, target: end });
                ref sm.start(end);
            },
            ast.ND_SWITCH => {
                let end = ref sm.newState();
                let base = sm.caseStates.len();
                for c in nd.kids {
                    let cs = ref sm.newState();
                    ref sm.caseStates.push(cs);
                    ref sm.caseOf.set(c, cs);
                }
                ref sm.add(SmOp { kind: SM_SWITCH, node: n, target: end, extra: base });
                ref sm.start(ref sm.newState());
                ref self.smLower(ref sm, nd.body, end, cont);
                ref sm.add(SmOp { kind: SM_JUMP, target: end });
                ref sm.start(end);
            },
            ast.ND_CASE => {
                let cs = sm.caseOf.get(n) ?? -1;
                ref sm.add(SmOp { kind: SM_JUMP, target: cs });
                ref sm.start(cs);
                ref self.smLower(ref sm, nd.body, brk, cont);
            },
            ast.ND_BREAK => {
                ref sm.add(SmOp { kind: SM_JUMP, target: brk });
                ref sm.start(ref sm.newState());
            },
            ast.ND_CONTINUE => {
                ref sm.add(SmOp { kind: SM_JUMP, target: cont });
                ref sm.start(ref sm.newState());
            },
            ast.ND_RETURN => {
                ref sm.add(SmOp { kind: SM_RETURN, node: n });
                ref sm.start(ref sm.newState());
            },
            ast.ND_EXPR_STMT => {
                // ({ goto out; }) (Linux's scoped_guard): its gotos are the function's
                var e = nd.lhs;
                while self.prog.nodes[e].kind == ast.ND_CAST && self.isVoid(self.prog.nodes[e].ty) { e = self.prog.nodes[e].lhs; }
                let x = self.prog.nodes[e];
                if x.kind == ast.ND_STMT_EXPR && self.hasLabelOrGoto(x.body) && !self.gotosStructured(x.body) {
                    ref self.smLower(ref sm, x.body, brk, cont);
                } else {
                    ref sm.add(SmOp { kind: SM_STMT, node: n });
                }
            },
            _ => { ref sm.add(SmOp { kind: SM_STMT, node: n }); },
        }
    }

    // ------------------------------------------------------------ expressions

    // exprStmt: an expression evaluated for its effects.
    fn exprStmt(ref self, int n) {
        let nd = self.prog.nodes[n];
        match nd.kind {
            ast.ND_ASSIGN => { ref self.assignStmt(nd.lhs, nd.rhs); },
            ast.ND_OPASSIGN => { ref self.opAssignStmt(n); },
            ast.ND_PREINC | ast.ND_POSTINC => { ref self.incStmt(nd.lhs, nd.ival); },
            ast.ND_COMMA => {
                ref self.exprStmt(nd.lhs);
                ref self.exprStmt(nd.rhs);
            },
            ast.ND_CAST => {
                if self.isVoid(nd.ty) { ref self.exprStmt(nd.lhs); return; }
                ref self.exprStmt(nd.lhs);
            },
            ast.ND_COND => {
                let c = ref self.exprB(nd.cond);
                ref self.line("if {c} \{");
                self.ind += 1;
                ref self.exprStmt(nd.then);
                self.ind -= 1;
                ref self.line("\} else \{");
                self.ind += 1;
                ref self.exprStmt(nd.els);
                self.ind -= 1;
                ref self.line("\}");
            },
            ast.ND_LOGAND | ast.ND_LOGOR => {
                let c = ref self.exprB(nd.lhs);
                ref self.line(nd.kind == ast.ND_LOGAND ? "if {c} \{" : "if !({c}) \{");
                self.ind += 1;
                ref self.exprStmt(nd.rhs);
                self.ind -= 1;
                ref self.line("\}");
            },
            ast.ND_CALL | ast.ND_BUILTIN | ast.ND_VA_START | ast.ND_VA_END | ast.ND_VA_COPY | ast.ND_STMT_EXPR => {
                let v = ref self.exprV(n);
                if self.isVoid(nd.ty) || nd.kind == ast.ND_STMT_EXPR {
                    ref self.line("{v};");
                } else {
                    ref self.line("\{ let _ = {v}; \}");
                }
            },
            ast.ND_NUM | ast.ND_VAR => {},
            _ => {
                if !self.pure(n) {
                    let v = ref self.exprV(n);
                    ref self.line("\{ let _ = {v}; \}");
                }
            },
        }
    }

    // pure: evaluating n has no side effects (so its place may be read twice).
    fn pure(view self, int n) : bool {
        if n < 0 { return true; }
        let nd = self.prog.nodes[n];
        match nd.kind {
            ast.ND_NUM | ast.ND_VAR | ast.ND_STR | ast.ND_ZERO => true,
            ast.ND_CALL | ast.ND_ASSIGN | ast.ND_OPASSIGN | ast.ND_PREINC | ast.ND_POSTINC | ast.ND_STMT_EXPR |
                ast.ND_VA_ARG | ast.ND_VA_START | ast.ND_VA_END | ast.ND_VA_COPY | ast.ND_BUILTIN | ast.ND_COMPOUND => false,
            ast.ND_COND => self.pure(nd.cond) && self.pure(nd.then) && self.pure(nd.els),
            _ => self.pure(nd.lhs) && self.pure(nd.rhs),
        }
    }

    // bitfield: the record and member index when n is a bit-field member access.
    fn bitfieldOf(view self, int n, ref int r, ref int mi) : bool {
        let nd = self.prog.nodes[n];
        if nd.kind != ast.ND_MEMBER { return false; }
        let bt = self.prog.nodes[nd.lhs].ty;
        let rr = self.prog.types[bt].rec;
        if !self.prog.recs[rr].members[nd.member].isBitfield { return false; }
        r = rr;
        mi = nd.member;
        true
    }

    fn unitType(view self, int size) : str {
        match size {
            1 => "u8",
            2 => "u16",
            4 => "u32",
            _ => "u64",
        }
    }

    // bitLoad: the value of bit-field member mi of record r, at the struct pointed to by sp.
    fn bitLoad(view self, view str sp, int r, int mi) : str {
        let m = self.prog.recs[r].members[mi];
        let mt = self.prog.types[m.ty];
        let ut = self.unitType(m.unitSize);
        let unitPtr = "mem.cast<{ut}>(mem.offset(mem.cast<u8>({sp}), {m.offset}))";
        let bits = "u64(*{unitPtr})";
        let t = self.biType(m.ty);
        if mt.isUnsigned || mt.kind == ast.TY_BOOL {
            let mask = m.bitWidth >= 64 ? "0xffffffffffffffff" : "{(i64(1) << i64(m.bitWidth)) - 1}";
            return "{t}.wrap(({bits} >> {m.bitOffset}) & {mask})";
        }
        // signed: shift the field to the top, then arithmetic shift down
        "{t}.wrap(core.bitcast<i64>({bits} << {64 - m.bitOffset - m.bitWidth}) >> {64 - m.bitWidth})"
    }

    // bitStore: a statement storing v (of the member's type) into the
    // bit-field. v comes first: it can store into the same unit (a.x = a.y = 1).
    fn bitStore(view self, view str sp, int r, int mi, view str v) : str {
        let m = self.prog.recs[r].members[mi];
        let ut = self.unitType(m.unitSize);
        let unitPtr = "mem.cast<{ut}>(mem.offset(mem.cast<u8>({sp}), {m.offset}))";
        let ones = m.bitWidth >= 64 ? u64(0xffffffffffffffff) : (u64(1) << u64(m.bitWidth)) - 1;
        let mask = ones << u64(m.bitOffset);
        let notMask = ~mask;
        let unitMask = m.unitSize >= 8 ? u64(0xffffffffffffffff) : (u64(1) << u64(m.unitSize * 8)) - 1;
        "\{ let bw = (u64.wrap({v}) << {m.bitOffset}) & {mask}; let bp = {unitPtr}; *bp = {ut}.wrap((u64(*bp) & {notMask & unitMask}) | bw); \}"
    }

    // structPtr: a pointer to the struct a member access reads from.
    fn structPtr(ref self, int baseNode) : str { ref self.addrOf(baseNode) }

    fn assignStmt(ref self, int lhs, int rhs) {
        var r = 0;
        var mi = 0;
        if self.bitfieldOf(lhs, ref r, ref mi) {
            let sp = ref self.structPtr(self.prog.nodes[lhs].lhs);
            let v = ref self.exprV(rhs);
            ref self.line(self.bitStore(sp, r, mi, v));
            return;
        }
        let v = ref self.exprV(rhs);
        if self.pure(lhs) {
            let p = ref self.place(lhs);
            ref self.line("{p} = {v};");
        } else {
            let a = ref self.addrOf(lhs);
            ref self.line("\{ let lp = {a}; *lp = {v}; \}");
        }
    }

    // assignValue: lhs = rhs as an expression.
    fn assignValue(ref self, int lhs, int rhs) : str {
        var r = 0;
        var mi = 0;
        if self.bitfieldOf(lhs, ref r, ref mi) {
            let sp = ref self.structPtr(self.prog.nodes[lhs].lhs);
            let v = ref self.exprV(rhs);
            let t = self.biType(self.prog.nodes[lhs].ty);
            return "\{ let sp = {sp}; let {t} bv = {v}; {self.bitStore("sp", r, mi, "bv")} {self.bitLoad("sp", r, mi)} \}";
        }
        let v = ref self.exprV(rhs);
        let a = ref self.addrOf(lhs);
        "\{ let lp = {a}; *lp = {v}; *lp \}"
    }

    fn incStmt(ref self, int lhs, i64 delta) {
        let t = self.prog.nodes[lhs].ty;
        var r = 0;
        var mi = 0;
        if self.bitfieldOf(lhs, ref r, ref mi) {
            let sp = ref self.structPtr(self.prog.nodes[lhs].lhs);
            let bt = self.biType(t);
            ref self.line("\{ let sp = {sp}; {self.bitStore("sp", r, mi, "{bt}.wrap({self.bitLoad("sp", r, mi)} {delta < 0 ? "-" : "+"} 1)")} \}");
            return;
        }
        let k = self.prog.types[t].kind;
        if self.pure(lhs) {
            let p = ref self.place(lhs);
            if k == ast.TY_PTR {
                ref self.line("{p} = mem.offset({p}, {delta});");
            } else if k == ast.TY_BOOL {
                ref self.line(delta > 0 ? "{p} = 1;" : "{p} = {p} == 0 ? u8(1) : u8(0);");
            } else if k == ast.TY_FLOAT || k == ast.TY_DOUBLE {
                ref self.line("{p} {delta > 0 ? "+=" : "-="} 1.0{k == ast.TY_FLOAT ? "f32" : "f64"};");
            } else if k == ast.TY_INT128 {
                ref self.line("{p} = crt.add{self.biType(t).sub(4, self.biType(t).len())}({p}, {self.biType(t)}.from(i64({delta})));");
            } else {
                ref self.line("{p} {delta > 0 ? "+=" : "-="} 1;");
            }
            return;
        }
        let a = ref self.addrOf(lhs);
        ref self.line("\{ let lp = {a}; {self.incOf("*lp", t, delta)} \}");
    }

    fn incOf(view self, view str p, int t, i64 delta) : str {
        let k = self.prog.types[t].kind;
        if k == ast.TY_PTR { return "{p} = mem.offset({p}, {delta});"; }
        if k == ast.TY_FLOAT || k == ast.TY_DOUBLE { return "{p} {delta > 0 ? "+=" : "-="} 1.0{k == ast.TY_FLOAT ? "f32" : "f64"};"; }
        if k == ast.TY_BOOL { return delta > 0 ? "{p} = 1;" : "{p} = {p} == 0 ? u8(1) : u8(0);"; }
        "{p} {delta > 0 ? "+=" : "-="} 1;"
    }

    fn incValue(ref self, int lhs, i64 delta, bool post) : str {
        let t = self.prog.nodes[lhs].ty;
        let bt = self.biType(t);
        var r = 0;
        var mi = 0;
        if self.bitfieldOf(lhs, ref r, ref mi) {
            let sp = ref self.structPtr(self.prog.nodes[lhs].lhs);
            let nv = "{bt}.wrap(old {delta < 0 ? "-" : "+"} 1)";
            return "\{ let sp = {sp}; let old = {self.bitLoad("sp", r, mi)}; {self.bitStore("sp", r, mi, nv)} {post ? "old" : self.bitLoad("sp", r, mi)} \}";
        }
        let a = ref self.addrOf(lhs);
        if post { return "\{ let lp = {a}; let old = *lp; {self.incOf("*lp", t, delta)} old \}"; }
        "\{ let lp = {a}; {self.incOf("*lp", t, delta)} *lp \}"
    }

    // opText: the Bismuth operator of a binary node kind.
    fn opText(view self, int kind) : str {
        match kind {
            ast.ND_ADD => "+",
            ast.ND_SUB => "-",
            ast.ND_MUL => "*",
            ast.ND_DIV => "/",
            ast.ND_MOD => "%",
            ast.ND_BITAND => "&",
            ast.ND_BITOR => "|",
            ast.ND_BITXOR => "^",
            ast.ND_SHL => "<<",
            ast.ND_SHR => ">>",
            ast.ND_EQ => "==",
            ast.ND_NE => "!=",
            ast.ND_LT => "<",
            ast.ND_LE => "<=",
            _ => "?",
        }
    }

    // opAssignResult: the new value of lhs op= rhs, given the old value's text.
    fn opAssignResult(ref self, int n, view str old) : str {
        let nd = self.prog.nodes[n];
        let lt = nd.ty;
        let op = int(nd.ival);
        if op == ast.ND_PTRADD || op == ast.ND_PTRSUB {
            let rv = ref self.exprV(nd.rhs);
            if op == ast.ND_PTRADD { return "mem.offset({old}, {rv})"; }
            return "mem.offset({old}, 0 - ({rv}))";
        }
        let opTy = nd.fnTy;
        let rv0 = ref self.exprV(nd.rhs);
        var rv = rv0;
        if op == ast.ND_SHL || op == ast.ND_SHR {
            let to = self.prog.types[opTy].kind == ast.TY_INT128 ? ast.T_LONG : opTy;
            rv = self.conv(rv0, self.prog.nodes[nd.rhs].ty, to);
        }
        let ov = self.conv(old, lt, opTy);
        let res = self.binText(op, ov, rv, opTy);
        self.conv(res, opTy, lt)
    }

    fn opAssignStmt(ref self, int n) {
        let nd = self.prog.nodes[n];
        var r = 0;
        var mi = 0;
        if self.bitfieldOf(nd.lhs, ref r, ref mi) {
            let sp = ref self.structPtr(self.prog.nodes[nd.lhs].lhs);
            let nv = ref self.opAssignResult(n, self.bitLoad("sp", r, mi));
            ref self.line("\{ let sp = {sp}; {self.bitStore("sp", r, mi, nv)} \}");
            return;
        }
        if self.pure(nd.lhs) {
            let p = ref self.place(nd.lhs);
            let nv = ref self.opAssignResult(n, p);
            ref self.line("{p} = {nv};");
            return;
        }
        let a = ref self.addrOf(nd.lhs);
        let nv = ref self.opAssignResult(n, "*lp");
        ref self.line("\{ let lp = {a}; *lp = {nv}; \}");
    }

    fn opAssignValue(ref self, int n) : str {
        let nd = self.prog.nodes[n];
        var r = 0;
        var mi = 0;
        if self.bitfieldOf(nd.lhs, ref r, ref mi) {
            let sp = ref self.structPtr(self.prog.nodes[nd.lhs].lhs);
            let nv = ref self.opAssignResult(n, self.bitLoad("sp", r, mi));
            return "\{ let sp = {sp}; {self.bitStore("sp", r, mi, nv)} {self.bitLoad("sp", r, mi)} \}";
        }
        let a = ref self.addrOf(nd.lhs);
        let nv = ref self.opAssignResult(n, "*lp");
        "\{ let lp = {a}; *lp = {nv}; *lp \}"
    }

    // binText: a op b, both of type t (Bismuth type rules: same operand types).
    fn binText(view self, int op, view str a, view str b, int t) : str {
        let c = self.prog.types[t];
        if c.kind == ast.TY_INT128 {
            let fn_ = match op {
                ast.ND_ADD => "add",
                ast.ND_SUB => "sub",
                ast.ND_MUL => "mul",
                ast.ND_DIV => "div",
                ast.ND_MOD => "rem",
                ast.ND_BITAND => "and",
                ast.ND_BITOR => "or",
                ast.ND_BITXOR => "xor",
                ast.ND_SHL => "shl",
                ast.ND_SHR => "shr",
                _ => "unsupported",
            };
            let bt = self.biType(t);
            if op == ast.ND_SHL || op == ast.ND_SHR { return "{bt}.{fn_}({a}, int({b}))"; }
            return "{bt}.{fn_}({a}, {b})";
        }
        "({a} {self.opText(op)} {b})"
    }

    // ------------------------------------------------------------ places

    // openEnded: the last member of a struct is an array that C code may
    // use for as long as the memory behind the struct is, so an index into
    // it has no bound to check. Older C writes T[1] for such an array. When
    // a pointer leads to the struct, the array can have any length: C
    // compilers take it so too (gcc's -fstrict-flex-arrays=0).
    fn openEnded(view self, int n) : bool {
        let nd = self.prog.nodes[n];
        if nd.kind != ast.ND_MEMBER { return false; }
        let base = self.prog.nodes[nd.lhs];
        if self.prog.types[nd.ty].arrayLen != 1 && base.kind != ast.ND_DEREF { return false; }
        let rec = self.prog.recs[self.prog.types[base.ty].rec];
        !rec.isUnion && nd.member == rec.members.len() - 1
    }

    // globalPtr: a pointer to global variable o, of the type that this C
    // file gave it. Another file may define it with another type.
    fn globalPtr(view self, int o) : str {
        let ob = self.prog.objs[o];
        if ob.def >= 0 && self.prog.types[ob.ty].kind != ast.TY_ARRAY {
            let t = self.biType(ob.ty);
            if self.biType(self.prog.objs[ob.def].ty) != t { return "mem.cast<{t}>({ob.biName}())"; }
        }
        "{ob.biName}()"
    }

    // place: an assignable Bismuth place for lvalue n (no bit-fields).
    fn place(ref self, int n) : str {
        let nd = self.prog.nodes[n];
        match nd.kind {
            ast.ND_VAR => {
                let o = self.prog.objs[nd.obj];
                if o.isLocal { return o.biName; }
                return "{self.globalPtr(nd.obj)}[0]";
            },
            ast.ND_DEREF => {
                let p = ref self.exprV(nd.lhs);
                return "({p})[0]";
            },
            ast.ND_INDEX => {
                let bt = self.prog.nodes[nd.lhs].ty;
                let i = ref self.exprV(nd.rhs);
                if self.prog.types[bt].kind == ast.TY_ARRAY {
                    if self.prog.types[bt].arrayLen > 0 && !self.openEnded(nd.lhs) {
                        let b = ref self.place(nd.lhs);
                        return "{b}[{i}]";
                    }
                    let b = ref self.addrOf(nd.lhs);
                    return "mem.cast<{self.biType(self.prog.types[bt].base)}>({b})[{i}]";
                }
                let p = ref self.exprV(nd.lhs);
                return "({p})[{i}]";
            },
            ast.ND_MEMBER => {
                let bt = self.prog.nodes[nd.lhs].ty;
                let r = self.prog.types[bt].rec;
                let m = self.prog.recs[r].members[nd.member];
                if self.prog.recs[r].isUnion {
                    let a = ref self.addrOf(nd.lhs);
                    return "mem.cast<{self.biType(nd.ty)}>({a})[0]";
                }
                let b = ref self.place(nd.lhs);
                if self.otherPointer(nd.ty, m.ty) { return "mem.cast<{self.biType(nd.ty)}>(mem.addr({b}.{m.biName}))[0]"; }
                return "{b}.{m.biName}";
            },
            ast.ND_COMPOUND => {
                // the initialization runs first
                let o = self.prog.objs[nd.obj];
                let init = ref self.stmtsText(nd.kids);
                return "\{ {init} mem.addr({o.biName}) \}[0]";
            },
            ast.ND_CAST => {
                // a cast lvalue (GNU) or a struct passed through
                return ref self.place(nd.lhs);
            },
            ast.ND_STR => {
                let s = ref self.exprV(n);
                return "mem.cast<{self.biType(nd.ty)}>({s})[0]";
            },
            _ => {
                // an rvalue struct (a call's result): a temporary
                let v = ref self.exprV(n);
                return "\{ var t = {v}; mem.addr(t) \}[0]";
            },
        }
    }

    // otherPointer: whether a member that this C file declares as own is a
    // pointer to another struct in the record that mergeRecords took for
    // it: the files have two structs of one tag behind the pointer.
    fn otherPointer(view self, int own, int taken) : bool {
        own != taken && self.prog.types[own].kind == ast.TY_PTR && self.biType(own) != self.biType(taken)
    }

    // addrOf: a pointer to lvalue n.
    fn addrOf(ref self, int n) : str {
        let nd = self.prog.nodes[n];
        match nd.kind {
            ast.ND_VAR => {
                let o = self.prog.objs[nd.obj];
                if o.isFunction { return ref self.fnValue(nd.obj); }
                if !o.isLocal { return self.globalPtr(nd.obj); }
                return "mem.addr({o.biName})";
            },
            ast.ND_DEREF => { return ref self.exprV(nd.lhs); },
            ast.ND_INDEX => {
                let bt = self.prog.nodes[nd.lhs].ty;
                let i = ref self.exprV(nd.rhs);
                if self.prog.types[bt].kind == ast.TY_ARRAY {
                    let b = ref self.addrOf(nd.lhs);
                    return "mem.offset(mem.cast<{self.biType(self.prog.types[bt].base)}>({b}), {i})";
                }
                let p = ref self.exprV(nd.lhs);
                return "mem.offset({p}, {i})";
            },
            ast.ND_MEMBER => {
                let bt = self.prog.nodes[nd.lhs].ty;
                let r = self.prog.types[bt].rec;
                let m = self.prog.recs[r].members[nd.member];
                let a = ref self.addrOf(nd.lhs);
                if self.prog.recs[r].isUnion || m.offset == 0 {
                    return "mem.cast<{self.biType(nd.ty)}>({a})";
                }
                if self.pure(nd.lhs) {
                    let p = ref self.place(nd.lhs);
                    if self.otherPointer(nd.ty, m.ty) { return "mem.cast<{self.biType(nd.ty)}>(mem.addr({p}.{m.biName}))"; }
                    return "mem.addr({p}.{m.biName})";
                }
                return "mem.cast<{self.biType(nd.ty)}>(mem.offset(mem.cast<u8>({a}), {m.offset}))";
            },
            ast.ND_COMPOUND => {
                let o = self.prog.objs[nd.obj];
                let init = ref self.stmtsText(nd.kids);
                return "\{ {init} mem.addr({o.biName}) \}";
            },
            ast.ND_STR => {
                let s = ref self.exprV(n);
                return "mem.cast<{self.biType(nd.ty)}>({s})";
            },
            ast.ND_CAST => { return ref self.addrOf(nd.lhs); },
            _ => {
                let v = ref self.exprV(n);
                // the address of a temporary: only valid within the expression
                return "\{ var t = {v}; mem.addr(t) \}";
            },
        }
    }

    // stmtsText: statements as one line (inside a block expression).
    fn stmtsText(ref self, view List<int> stmts) : str {
        // moved, not copied: it holds the module so far
        var saved = mem.take(self.out);
        let savedInd = self.ind;
        self.out = StrBuf.new();
        self.ind = 0;
        for s in stmts { ref self.stmt(s); }
        var text = self.out.str().replace("\n", " ");
        self.out = mem.take(saved);
        self.ind = savedInd;
        text
    }

    fn fnValue(ref self, int o) : str {
        let ob = self.prog.objs[o];
        if !ob.isDefinition && !ob.linked && !ob.isBuiltin && self.weakNull.has(ob.name) {
            return "core.bitcast<{self.fnPtrType(ob.ty)}>(u64(0))";
        }
        if ob.isBuiltin {
            ref self.crtValues.set(ob.name, ob.ty);
            return "core.bitcast<{self.fnPtrType(ob.ty)}>(core.fnAddr(crt_{ob.name}))";
        }
        "core.bitcast<{self.fnPtrType(ob.ty)}>(core.fnAddr({ob.biName}))"
    }

    // ------------------------------------------------------------ values

    // exprB: n as a bool.
    fn exprB(ref self, int n) : str {
        let nd = self.prog.nodes[n];
        match nd.kind {
            ast.ND_EQ | ast.ND_NE | ast.ND_LT | ast.ND_LE => { return ref self.compareText(n); },
            ast.ND_LOGAND => {
                let a = ref self.exprB(nd.lhs);
                let b = ref self.exprB(nd.rhs);
                return "({a} && {b})";
            },
            ast.ND_LOGOR => {
                let a = ref self.exprB(nd.lhs);
                let b = ref self.exprB(nd.rhs);
                return "({a} || {b})";
            },
            ast.ND_NOT => {
                let a = ref self.exprB(nd.lhs);
                return "!{a}";
            },
            ast.ND_NUM => {
                if self.prog.isFlonum(nd.ty) { return nd.fval != 0.0 ? "true" : "false"; }
                return nd.ival != 0 ? "true" : "false";
            },
            _ => {},
        }
        let t = nd.ty;
        let v = ref self.exprV(n);
        // a function as a condition (if (f), for a weak f) is its address
        if self.isFnPtr(t) || self.prog.types[t].kind == ast.TY_FUNC { return "(core.bitcast<u64>({v}) != 0)"; }
        if self.prog.isPtr(t) || self.prog.types[t].kind == ast.TY_ARRAY { return "!mem.isNull({v})"; }
        if self.prog.types[t].kind == ast.TY_FLOAT { return "({v} != 0.0f32)"; }
        if self.prog.types[t].kind == ast.TY_DOUBLE { return "({v} != 0.0f64)"; }
        if self.prog.types[t].kind == ast.TY_INT128 { return "!{v}.isZero()"; }
        "({v} != 0)"
    }

    fn compareText(ref self, int n) : str {
        let nd = self.prog.nodes[n];
        let swapped = nd.ival2 == 1;
        // evaluate in source order: the swapped operand came first
        var a = "";
        var b = "";
        if swapped {
            b = ref self.exprV(nd.rhs);
            a = ref self.exprV(nd.lhs);
        } else {
            a = ref self.exprV(nd.lhs);
            b = ref self.exprV(nd.rhs);
        }
        let lt = self.prog.nodes[nd.lhs].ty;
        if self.prog.isPtr(lt) {
            if self.isFnPtr(lt) || nd.kind == ast.ND_LT || nd.kind == ast.ND_LE {
                return "(core.bitcast<u64>({a}) {self.opText(nd.kind)} core.bitcast<u64>({b}))";
            }
            return "({a} {self.opText(nd.kind)} {b})";
        }
        if self.prog.types[lt].kind == ast.TY_INT128 {
            let bt = self.biType(lt);
            return "({bt}.cmp({a}, {b}) {self.opText(nd.kind)} 0)";
        }
        "({a} {self.opText(nd.kind)} {b})"
    }

    // exprV: n's value, of Bismuth type biType(n.ty).
    fn exprV(ref self, int n) : str {
        let nd = self.prog.nodes[n];
        match nd.kind {
            ast.ND_NUM => { return self.numText(n); },
            ast.ND_STR => {
                // an array value: only meaningful through decay (handled by the cast)
                return self.strPtr(n);
            },
            ast.ND_VAR => {
                let o = self.prog.objs[nd.obj];
                if o.isFunction { return ref self.fnValue(nd.obj); }
                if o.isLocal { return o.biName; }
                return "{self.globalPtr(nd.obj)}[0]";
            },
            ast.ND_MEMBER => {
                var r = 0;
                var mi = 0;
                if self.bitfieldOf(n, ref r, ref mi) {
                    let sp = ref self.structPtr(nd.lhs);
                    return self.bitLoad(sp, r, mi);
                }
                return ref self.place(n);
            },
            ast.ND_DEREF | ast.ND_INDEX => { return ref self.place(n); },
            ast.ND_ADDR => { return ref self.addrOf(nd.lhs); },
            ast.ND_CAST => { return ref self.castText(n); },
            ast.ND_NEG => {
                let v = ref self.exprV(nd.lhs);
                let c = self.prog.types[nd.ty];
                if c.kind == ast.TY_INT128 { return "{self.biType(nd.ty)}.neg({v})"; }
                if c.isUnsigned && self.prog.nodes[nd.lhs].kind == ast.ND_NUM {
                    // -1u: a constant of the language must fit its type
                    return self.unsignedText(0 - self.prog.nodes[nd.lhs].ival, nd.ty);
                }
                if c.isUnsigned { return "(0 - {v})"; }
                return "(-{v})";
            },
            ast.ND_NOT => {
                let b = ref self.exprB(nd.lhs);
                return "i32(!{b})";
            },
            ast.ND_BITNOT => {
                let v = ref self.exprV(nd.lhs);
                if self.prog.types[nd.ty].kind == ast.TY_INT128 { return "{self.biType(nd.ty)}.not({v})"; }
                return "(~{v})";
            },
            ast.ND_ADD | ast.ND_SUB | ast.ND_MUL | ast.ND_DIV | ast.ND_MOD | ast.ND_BITAND | ast.ND_BITOR | ast.ND_BITXOR => {
                let a = ref self.exprV(nd.lhs);
                let b = ref self.exprV(nd.rhs);
                return self.binText(nd.kind, a, b, nd.ty);
            },
            ast.ND_SHL | ast.ND_SHR => {
                let a = ref self.exprV(nd.lhs);
                let b0 = ref self.exprV(nd.rhs);
                let rt = self.prog.nodes[nd.rhs].ty;
                if self.prog.types[nd.ty].kind == ast.TY_INT128 { return self.binText(nd.kind, a, self.conv(b0, rt, ast.T_LONG), nd.ty); }
                let b = self.conv(b0, rt, nd.ty);
                return self.binText(nd.kind, a, b, nd.ty);
            },
            ast.ND_EQ | ast.ND_NE | ast.ND_LT | ast.ND_LE | ast.ND_LOGAND | ast.ND_LOGOR => {
                let b = ref self.exprB(n);
                return "i32({b})";
            },
            ast.ND_ASSIGN => { return ref self.assignValue(nd.lhs, nd.rhs); },
            ast.ND_OPASSIGN => { return ref self.opAssignValue(n); },
            ast.ND_PREINC => { return ref self.incValue(nd.lhs, nd.ival, false); },
            ast.ND_POSTINC => { return ref self.incValue(nd.lhs, nd.ival, true); },
            ast.ND_COND => {
                let c = ref self.exprB(nd.cond);
                if self.isVoid(nd.ty) {
                    let a = ref self.voidText(nd.then);
                    let b = ref self.voidText(nd.els);
                    return "(if {c} \{ {a} \} else \{ {b} \})";
                }
                let a = ref self.exprV(nd.then);
                let b = ref self.exprV(nd.els);
                // a block (i++ makes one) is no operand of ?: in Bismuth
                if a.startsWith("\{") || b.startsWith("\{") { return "(if {c} \{ {a} \} else \{ {b} \})"; }
                return "({c} ? {a} : {b})";
            },
            ast.ND_COMMA => {
                let a = ref self.voidText(nd.lhs);
                if self.isVoid(nd.ty) {
                    let b = ref self.voidText(nd.rhs);
                    return "\{ {a} {b} \}";
                }
                let b = ref self.exprV(nd.rhs);
                return "\{ {a} {b} \}";
            },
            ast.ND_CALL => { return ref self.callText(n); },
            ast.ND_STMT_EXPR => { return ref self.stmtExprText(n); },
            ast.ND_PTRADD => {
                let p = ref self.exprV(nd.lhs);
                let i = ref self.exprV(nd.rhs);
                return "mem.offset({p}, {i})";
            },
            ast.ND_PTRSUB => {
                let p = ref self.exprV(nd.lhs);
                let i = ref self.exprV(nd.rhs);
                return "mem.offset({p}, 0 - ({i}))";
            },
            ast.ND_PTRDIFF => {
                let a = ref self.exprV(nd.lhs);
                let b = ref self.exprV(nd.rhs);
                let et = self.prog.types[self.prog.nodes[nd.lhs].ty].base;
                var sz = self.prog.types[et].size;
                if sz <= 0 || self.isVoid(et) { sz = 1; }
                return "((core.bitcast<i64>({a}) - core.bitcast<i64>({b})) / {sz})";
            },
            ast.ND_VA_START => {
                let ap = ref self.place(nd.lhs);
                return "\{ {ap} = crt.VaList \{ args: va_args, n: va_count, i: 0 \}; \}";
            },
            ast.ND_VA_END => { return "\{\}"; },
            ast.ND_VA_COPY => {
                let d = ref self.place(nd.lhs);
                let s = ref self.exprV(nd.rhs);
                return "\{ {d} = {s}; \}";
            },
            ast.ND_VA_ARG => {
                let ap = ref self.addrOf(nd.lhs);
                return self.vaArgText(ap, nd.ty);
            },
            ast.ND_BUILTIN => { return ref self.builtinText(n); },
            ast.ND_ZERO => { return self.zeroOf(nd.ty); },
            ast.ND_COMPOUND => {
                let o = self.prog.objs[nd.obj];
                let init = ref self.stmtsText(nd.kids);
                return "\{ {init} {o.biName} \}";
            },
            _ => {
                ref self.err("unsupported expression kind {nd.kind}");
                return "0";
            },
        }
    }

    // voidText: n evaluated for effects, as statements on one line.
    fn voidText(ref self, int n) : str {
        // moved, not copied: it holds the module so far
        var saved = mem.take(self.out);
        let savedInd = self.ind;
        self.out = StrBuf.new();
        self.ind = 0;
        ref self.exprStmt(n);
        let text = self.out.str().replace("\n", " ");
        self.out = mem.take(saved);
        self.ind = savedInd;
        text
    }

    fn stmtExprText(ref self, int n) : str {
        let nd = self.prog.nodes[n];
        let kids = self.prog.nodes[nd.body].kids;
        if kids.len() == 0 { return "\{\}"; }
        let last = kids[kids.len() - 1];
        var List<int> first = List<int>();
        for i in 0..kids.len() - 1 { ref first.push(kids[i]); }
        let init = ref self.stmtsText(first);
        let ln = self.prog.nodes[last];
        if ln.kind == ast.ND_EXPR_STMT && !self.isVoid(nd.ty) {
            let v = ref self.exprV(ln.lhs);
            return "\{ {init} {v} \}";
        }
        var List<int> l1 = List<int>();
        ref l1.push(last);
        let tail = ref self.stmtsText(l1);
        "\{ {init} {tail} \}"
    }

    fn vaArgText(view self, view str ap, int t) : str {
        let c = self.prog.types[t];
        if c.kind == ast.TY_DOUBLE { return "crt.vaF64({ap})"; }
        if c.kind == ast.TY_FLOAT { return "f32(crt.vaF64({ap}))"; }
        if c.kind == ast.TY_PTR {
            if self.isFnPtr(t) { return "core.bitcast<{self.biType(t)}>(crt.vaPtr({ap}))"; }
            return "mem.cast<{self.biType(c.base)}>(crt.vaPtr({ap}))";
        }
        "{self.biType(t)}.wrap(crt.vaI64({ap}))"
    }

    // unsignedText: the low bits of v as a literal of unsigned type t
    fn unsignedText(view self, int v, int t) : str {
        var u = core.bitcast<u64>(v);
        match self.prog.types[t].size {
            4 => { u = u & 0xffffffff; },
            2 => { u = u & 0xffff; },
            1 => { u = u & 0xff; },
            _ => {},
        }
        "{u}{self.biType(t)}"
    }

    fn numText(view self, int n) : str {
        let nd = self.prog.nodes[n];
        let c = self.prog.types[nd.ty];
        if c.kind == ast.TY_DOUBLE { return f64Text(nd.fval); }
        if c.kind == ast.TY_FLOAT { return f32Text(f32(nd.fval)); }
        if c.kind == ast.TY_INT128 { return "{self.biType(nd.ty)}.from(i64({nd.ival}))"; }
        let suffix = self.biType(nd.ty);
        if c.isUnsigned { return self.unsignedText(nd.ival, nd.ty); }
        if nd.ival == -9223372036854775807 - 1 { return "i64.min"; }
        if nd.ival < 0 { return "({nd.ival}{suffix})"; }
        "{nd.ival}{suffix}"
    }

    // strPtr: a pointer to a string literal's bytes (static, terminated).
    fn strPtr(view self, int n) : str {
        let nd = self.prog.nodes[n];
        let bytes = self.prog.strs[nd.sval];
        let et = self.prog.types[nd.ty].base;
        let w = self.prog.types[et].size;
        var b = StrBuf.new();
        ref b.write("core.strData(\"");
        for x in bytes { ref b.write(byteEscape(x)); }
        var k = 0;
        while k < w { ref b.write("\\0"); k += 1; }
        ref b.write("\")");
        "mem.cast<{self.biType(et)}>({b.str()})"
    }

    // ------------------------------------------------------------ conversions

    fn castText(ref self, int n) : str {
        let nd = self.prog.nodes[n];
        let from = self.prog.nodes[nd.lhs].ty;
        let to = nd.ty;
        let fk = self.prog.types[from].kind;
        // array to pointer (decay)
        if fk == ast.TY_ARRAY {
            let src = self.prog.nodes[nd.lhs];
            let et = self.prog.types[from].base;
            var p = "";
            if src.kind == ast.ND_STR {
                p = self.strPtr(nd.lhs);
            } else {
                let a = ref self.addrOf(nd.lhs);
                p = "mem.cast<{self.biType(et)}>({a})";
            }
            let pt = ref self.prog.pointerTo(et);
            return self.conv(p, pt, to);
        }
        if self.isVoid(to) {
            let v = ref self.voidText(nd.lhs);
            return "\{ {v} \}";
        }
        // a null pointer constant
        if self.prog.isPtr(to) && self.prog.nodes[nd.lhs].kind == ast.ND_NUM && self.prog.nodes[nd.lhs].ival == 0 && self.prog.isInteger(from) {
            return self.zeroOf(to);
        }
        let v = ref self.exprV(nd.lhs);
        self.conv(v, from, to)
    }

    // conv: Bismuth text converting value v of C type from to C type to.
    fn conv(view self, view str v, int from, int to) : str {
        let f = self.prog.types[from];
        let t = self.prog.types[to];
        let ft = self.biType(from);
        let tt = self.biType(to);
        // a function where a value is wanted is its address (void *p = f;)
        if f.kind == ast.TY_FUNC && (t.kind != ast.TY_PTR || ft != tt) {
            if t.kind == ast.TY_PTR { return "core.bitcast<{tt}>({v})"; }
            return self.conv("core.bitcast<i64>({v})", ast.T_LONG, to);
        }
        if f.kind == ast.TY_STRUCT || f.kind == ast.TY_UNION || f.kind == ast.TY_VALIST || f.kind == ast.TY_ARRAY { return v; }
        if ft == tt { return v; }
        if t.kind == ast.TY_BOOL {
            if f.kind == ast.TY_PTR {
                if self.isFnPtr(from) { return "(core.bitcast<u64>({v}) != 0 ? u8(1) : u8(0))"; }
                return "(mem.isNull({v}) ? u8(0) : u8(1))";
            }
            if f.kind == ast.TY_FLOAT || f.kind == ast.TY_DOUBLE { return "({v} != 0.0{ft} ? u8(1) : u8(0))"; }
            if f.kind == ast.TY_INT128 { return "({v}.isZero() ? u8(0) : u8(1))"; }
            return "({v} != 0 ? u8(1) : u8(0))";
        }
        if t.kind == ast.TY_PTR {
            if f.kind == ast.TY_PTR {
                if self.isFnPtr(to) || self.isFnPtr(from) { return "core.bitcast<{tt}>({v})"; }
                return "mem.cast<{self.biType(t.base)}>({v})";
            }
            // an integer as a pointer
            var iv = v;
            if f.size != 8 { iv = self.conv(v, from, f.isUnsigned ? ast.T_ULONG : ast.T_LONG); }
            return "core.bitcast<{tt}>({iv})";
        }
        if f.kind == ast.TY_PTR {
            let bits = "core.bitcast<i64>({v})";
            return self.conv(bits, ast.T_LONG, to);
        }
        if t.kind == ast.TY_INT128 {
            if f.kind == ast.TY_INT128 { return "{tt}.of({v})"; }
            if f.kind == ast.TY_FLOAT || f.kind == ast.TY_DOUBLE { return "{tt}.fromF64(f64({v}))"; }
            if f.isUnsigned { return "{tt}.fromU64(u64({v}))"; }
            return "{tt}.from(i64({v}))";
        }
        if f.kind == ast.TY_INT128 {
            if t.kind == ast.TY_FLOAT || t.kind == ast.TY_DOUBLE { return "{tt}({v}.toF64())"; }
            return "{tt}.wrap({v}.lo())";
        }
        let fflo = f.kind == ast.TY_FLOAT || f.kind == ast.TY_DOUBLE;
        let tflo = t.kind == ast.TY_FLOAT || t.kind == ast.TY_DOUBLE;
        if fflo && tflo { return "{tt}({v})"; }
        if tflo { return "{tt}({v})"; }
        if fflo { return "crt.ftoi_{tt}(f64({v}))"; }
        // integer to integer
        if f.kind == ast.TY_BOOL && !tflo {
            return "{tt}({v})";
        }
        if t.size > f.size && (f.isUnsigned || !t.isUnsigned) { return "{tt}({v})"; }
        if t.size == f.size && f.isUnsigned == t.isUnsigned { return v; }
        "{tt}.wrap({v})"
    }

    // ------------------------------------------------------------ calls

    // defTypeOf: the type that the definition of function o has, when it is
    // in another C file and says other parameters or another result than
    // the declaration that this call goes by (-1: none). C files may do
    // that as long as the machine's calling convention sees no difference
    // (u8 * and struct node *, int and an enum).
    fn defTypeOf(view self, int o) : int {
        let ob = self.prog.objs[o];
        if ob.def < 0 { return -1; }
        let dt = self.prog.objs[ob.def].ty;
        let a = self.prog.types[ob.ty];
        let b = self.prog.types[dt];
        if a.oldStyle || b.oldStyle { return -1; }
        if a.params.len() != b.params.len() || a.variadic != b.variadic { return dt; }
        var same = self.sameText(a.ret, b.ret);
        for i, p in a.params { same = same && self.sameText(p, b.params[i]); }
        same ? -1 : dt
    }

    fn sameText(view self, int a, int b) : bool {
        a == b || self.isVoid(a) == self.isVoid(b) && self.biType(a) == self.biType(b)
    }

    // passesAs: whether a value of type a is passed as one of type b is.
    fn passesAs(view self, int a, int b) : bool {
        if self.sameText(a, b) { return true; }
        let x = self.prog.types[a];
        let y = self.prog.types[b];
        if self.isRecord(a) || self.isRecord(b) || self.isVoid(a) || self.isVoid(b) { return false; }
        let fx = x.kind == ast.TY_FLOAT || x.kind == ast.TY_DOUBLE;
        let fy = y.kind == ast.TY_FLOAT || y.kind == ast.TY_DOUBLE;
        x.size == y.size && fx == fy
    }

    // checkDef: an error for a call by a declaration that the definition
    // (of type dt) does not work with.
    fn checkDef(ref self, int o, int dt) {
        let ob = self.prog.objs[o];
        let a = self.prog.types[ob.ty];
        let b = self.prog.types[dt];
        var ok = a.params.len() == b.params.len() && a.variadic == b.variadic;
        // a result that the declaration leaves out is dropped
        if ok && !self.isVoid(a.ret) { ok = self.passesAs(b.ret, a.ret); }
        if ok { for i, p in a.params { ok = ok && self.passesAs(p, b.params[i]); } }
        let key = "{ob.tu}:{ob.name}";
        if !ok && !self.badDecls.has(key) {
            ref self.badDecls.set(key, true);
            ref self.err("function {ob.name} is declared as {self.fnPtrType(ob.ty)} in one C file and defined as {self.fnPtrType(dt)} in another");
        }
    }

    fn callText(ref self, int n) : str {
        let nd = self.prog.nodes[n];
        let ft = self.prog.types[nd.fnTy];
        let callee = self.prog.nodes[nd.lhs];
        var fnText = "";
        var lower = false;
        var defTy = -1;     // the definition's own type, when it is another
        var CrtSig? sig = null;     // std.crt's own types, for a libc function
        if callee.kind == ast.ND_VAR && self.prog.objs[callee.obj].isFunction {
            fnText = self.prog.objs[callee.obj].biName;
            lower = self.cabi.has(fnText) && self.lowered(nd.fnTy);
            defTy = self.defTypeOf(callee.obj);
            if defTy >= 0 { ref self.checkDef(callee.obj, defTy); }
            let co = self.prog.objs[callee.obj];
            if co.isBuiltin && !ft.oldStyle { sig = self.crtSigs.get(co.name); }
        } else {
            let v = ref self.exprV(nd.lhs);
            fnText = "({v})";
            lower = self.lowered(nd.fnTy);
        }
        // alloca is the caller's own stack frame: no function can stand
        // in for it
        if fnText == "crt.alloca" && nd.kids.len() == 1 {
            let n0 = ref self.exprV(nd.kids[0]);
            return "core.stackAlloc(core.bitcast<int>(u64.wrap({n0})))";
        }
        var List<str> args = List<str>();
        var List<str> pre = List<str>();     // temporaries of a lowered call
        var sret = "";
        if lower && self.isRecord(ft.ret) {
            sret = ref self.newTmp("rv");
            ref args.push("mem.addr({sret})");
        }
        var i = 0;
        while i < nd.kids.len() && i < ft.params.len() {
            var v = ref self.exprV(nd.kids[i]);
            var pt = ft.params[i];
            if defTy >= 0 && i < self.prog.types[defTy].params.len() {
                let dp = self.prog.types[defTy].params[i];
                v = self.conv(v, pt, dp);
                pt = dp;
            } else if sig != null && i < sig.params.len() {
                v = crtConv(v, self.biType(pt), sig.params[i]);
            }
            if lower {
                let t = ref self.newTmp("a");
                if self.isRecord(pt) {
                    ref pre.push("var {self.biType(pt)} {t} = {v};");
                    ref args.push("mem.addr({t})");
                } else {
                    ref pre.push("let {self.biType(pt)} {t} = {v};");
                    ref args.push(t);
                }
            } else {
                ref args.push(v);
            }
            i += 1;
        }
        if lower {
            if sret != "" { ref pre.push("var {self.biType(ft.ret)} {sret} = {self.zeroOf(ft.ret)};"); }
            // the variadic part (if any) is added below, into the same block
        }
        let nfixed = ft.params.len();
        if ft.variadic || (ft.oldStyle && nd.kids.len() > nfixed) {
            // variadic arguments travel in an array of crt.Va
            var List<str> va = List<str>();
            while i < nd.kids.len() {
                let a = nd.kids[i];
                let at = self.prog.nodes[a].ty;
                let v = ref self.exprV(a);
                ref va.push(self.vaValue(v, at));
                i += 1;
            }
            if va.len() == 0 {
                ref args.push("mem.null<crt.Va>()");
                ref args.push("0");
            } else {
                let vt = ref self.newTmp("va");
                ref args.push("mem.addr({vt}[0])");
                ref args.push("{va.len()}");
                ref pre.push("var [{va.len()}]crt.Va {vt} = [{va.join(", ")}];");
            }
        }
        var call = "{fnText}({args.join(", ")})";
        if defTy >= 0 && !self.isVoid(self.prog.types[defTy].ret) {
            call = self.isVoid(ft.ret) ? "let _ = {call};" : self.conv(call, self.prog.types[defTy].ret, ft.ret);
            if self.isVoid(ft.ret) && pre.len() == 0 { return "\{ {call} \}"; }
        }
        if sig != null && !self.isVoid(ft.ret) { call = crtConv(call, sig.ret, self.biType(ft.ret)); }
        if sret != "" { return "\{ {pre.join(" ")} {call}; {sret} \}"; }
        if pre.len() > 0 { return "\{ {pre.join(" ")} {call} \}"; }
        call
    }

    fn vaValue(view self, view str v, int t) : str {
        let c = self.prog.types[t];
        if c.kind == ast.TY_DOUBLE || c.kind == ast.TY_FLOAT { return "crt.vaOfF64(f64({v}))"; }
        if c.kind == ast.TY_PTR {
            if self.isFnPtr(t) { return "crt.vaOfPtr(core.bitcast<*u8>({v}))"; }
            return "crt.vaOfPtr(mem.cast<u8>({v}))";
        }
        // C's va_list is an array: the function gets its address
        if c.kind == ast.TY_VALIST { return "crt.vaOfPtr(mem.cast<u8>(mem.addr({v})))"; }
        if c.kind == ast.TY_INT128 { return "crt.vaOfI64(core.bitcast<i64>({v}.lo()))"; }
        if c.isUnsigned { return "crt.vaOfI64(core.bitcast<i64>(u64({v})))"; }
        "crt.vaOfI64(i64({v}))"
    }

    fn builtinText(ref self, int n) : str {
        let nd = self.prog.nodes[n];
        var List<str> a = List<str>();
        for k in nd.kids { ref a.push(ref self.exprV(k)); }
        let name = nd.name;
        let a0 = a.len() > 0 ? a[0] : "";
        let t0 = nd.kids.len() > 0 ? self.prog.nodes[nd.kids[0]].ty : ast.T_INT;
        if name.startsWith("atomic.") { return atomicText(name.sub(7, name.len()), a); }
        match name {
            "__builtin_clz" => "crt.clz32(u32.wrap({a0}))",
            "__builtin_ctz" => "crt.ctz32(u32.wrap({a0}))",
            "__builtin_clzl" | "__builtin_clzll" => "crt.clz64(u64.wrap({a0}))",
            "__builtin_ctzl" | "__builtin_ctzll" => "crt.ctz64(u64.wrap({a0}))",
            "__builtin_popcount" => "crt.popcount64(u64(u32.wrap({a0})))",
            "__builtin_popcountl" | "__builtin_popcountll" => "crt.popcount64(u64.wrap({a0}))",
            "__builtin_ffs" => "crt.ffs64(u64(u32.wrap({a0})))",
            "__builtin_ffsl" | "__builtin_ffsll" => "crt.ffs64(u64.wrap({a0}))",
            "__builtin_bswap16" => "crt.bswap16(u16.wrap({a0}))",
            "__builtin_bswap32" => "crt.bswap32(u32.wrap({a0}))",
            "__builtin_bswap64" => "crt.bswap64(u64.wrap({a0}))",
            "__builtin_unreachable" => "crt.unreachable()",
            "__builtin_trap" | "__builtin_abort" => "crt.abort()",
            "__builtin_prefetch" => "\{\}",
            // x86 cache flushes and fences: a full fence (there is no cache to
            // flush for another device in a transpiled program); pause: nothing
            "__builtin_ia32_clflush" | "__builtin_ia32_clflushopt" | "__builtin_ia32_mfence" | "__builtin_ia32_lfence" |
                "__builtin_ia32_sfence" => "crt.atomicFence()",
            "__builtin_ia32_pause" => "\{\}",
            "__builtin_frame_address" => "crt.higher(mem.addr(frame_a), mem.addr(frame_b))",
            "__builtin_return_address" => "mem.null<u8>()",
            "__builtin_inf" | "__builtin_huge_val" => "crt.inf()",
            "__builtin_inff" | "__builtin_huge_valf" => "f32(crt.inf())",
            "__builtin_nan" => "crt.nan()",
            "__builtin_nanf" => "f32(crt.nan())",
            "__builtin_fabs" => "crt.fabs({a0})",
            "__builtin_fabsf" => "crt.fabsf({a0})",
            "__builtin_isnan" => "crt.__mc_isnan(f64({a0}))",
            "__builtin_memcpy" => "crt.memcpy({a.join(", ")})",
            "__builtin_memmove" => "crt.memmove({a.join(", ")})",
            "__builtin_memset" => "crt.memset({a.join(", ")})",
            "__builtin_memcmp" => "crt.memcmp({a.join(", ")})",
            "__builtin_strcmp" => "crt.strcmp({a.join(", ")})",
            "__builtin_strlen" => "crt.strlen({a.join(", ")})",
            "__builtin_isdigit" | "__builtin_isalpha" | "__builtin_isalnum" | "__builtin_isspace" | "__builtin_isxdigit" |
                "__builtin_isupper" | "__builtin_islower" | "__builtin_toupper" | "__builtin_tolower" => "crt.{name.sub(10, name.len())}(i32.wrap({a0}))",
            "__builtin_alloca" => "core.stackAlloc(core.bitcast<int>(u64.wrap({a0})))",
            "__builtin_add_overflow" | "__builtin_sub_overflow" | "__builtin_mul_overflow" => {
                let op = name == "__builtin_add_overflow" ? 0 : (name == "__builtin_sub_overflow" ? 1 : 2);
                let ta = self.prog.types[self.prog.nodes[nd.kids[0]].ty];
                let tb = self.prog.types[self.prog.nodes[nd.kids[1]].ty];
                let rt = self.prog.types[self.prog.types[self.prog.nodes[nd.kids[2]].ty].base];
                "crt.overflowOp({op}, core.bitcast<i64>({a[0]}), {ta.isUnsigned}, core.bitcast<i64>({a[1]}), {tb.isUnsigned}, {rt.size}, {rt.isUnsigned}, mem.cast<u8>({a[2]}))"
            },
            // the same, with only the type of the third operand: 1 when it does not hold the result
            "__builtin_add_overflow_p" | "__builtin_sub_overflow_p" | "__builtin_mul_overflow_p" => {
                let op = name == "__builtin_add_overflow_p" ? 0 : (name == "__builtin_sub_overflow_p" ? 1 : 2);
                let ta = self.prog.types[self.prog.nodes[nd.kids[0]].ty];
                let tb = self.prog.types[self.prog.nodes[nd.kids[1]].ty];
                let rt = self.prog.types[self.prog.nodes[nd.kids[2]].ty];
                "crt.overflowP({op}, core.bitcast<i64>({a[0]}), {ta.isUnsigned}, core.bitcast<i64>({a[1]}), {tb.isUnsigned}, {rt.size}, {rt.isUnsigned})"
            },
            _ => {
                ref self.err("unsupported builtin {name}");
                "0"
            },
        }
    }
}

// atomicText writes an atomic builtin (the parser's "atomic.<op>" node,
// its kids emitted as a) as a std.crt call.
fn atomicText(view str op, view List<str> a) : str {
    let args = a.join(", ");
    match op {
        "fence" => "crt.atomicFence()",
        "lockfree" => "({a[0]} <= 8u64 ? 1u8 : 0u8)",
        "load" => "crt.atomicLoad({args})",
        "loadInto" => "crt.atomicLoadInto({args})",
        "store" => "crt.atomicStore({args})",
        "storeFrom" => "crt.atomicStoreFrom({args})",
        "exchange" => "crt.atomicExchange({args})",
        "exchangeInto" => "crt.atomicExchangeInto({args})",
        "compareExchange" => "crt.atomicCompareExchange({args})",
        "compareExchangeFrom" => "crt.atomicCompareExchangeFrom({args})",
        "casBool" => "crt.atomicCasBool({args})",
        "casVal" => "crt.atomicCasVal({args})",
        _ => {
            // fetchOp.<op> gives the value before, opFetch.<op> the value after
            let after = op.startsWith("opFetch.");
            let o = op.sub(op.find(".") ?? 0, op.len());
            var code = 0;
            match o {
                ".add" => { code = 0; },
                ".sub" => { code = 1; },
                ".and" => { code = 2; },
                ".or" => { code = 3; },
                ".xor" => { code = 4; },
                _ => { code = 5; },
            }
            "crt.atomic{after ? "OpFetch" : "FetchOp"}({a[0]}, {code}, {a[1]})"
        },
    }
}

// GotoSite: a goto or a label and its (region, index) path.
struct GotoSite {
    str label = "";
    List<int> path = List<int>();
}

const SM_STMT = 1;
const SM_JUMP = 2;
const SM_COND_JUMP = 3;
const SM_SWITCH = 4;
const SM_RETURN = 5;
const SM_FALL_END = 6;

struct SmOp {
    int kind = 0;
    int node = -1;
    int target = -1;
    bool negate = false;
    int extra = 0;
    str label = "";
}

struct StateMachine {
    List<List<SmOp>> states = List<List<SmOp>>();
    int cur = 0;
    Map<str, int> labels = Map<str, int>();
    List<int> caseStates = List<int>();
    Map<int, int> caseOf = Map<int, int>();
}

impl StateMachine {
    fn newState(ref self) : int {
        ref self.states.push(List<SmOp>());
        self.states.len() - 1
    }
    fn start(ref self, int s) { self.cur = s; }
    fn add(ref self, SmOp op) { ref self.states[self.cur].push(op); }
    fn labelState(ref self, view str name) : int {
        let s = self.labels.get(name);
        if s != null { return s; }
        let n = ref self.newState();
        ref self.labels.set(name, n);
        n
    }
    fn target(view self, SmOp op) : int { op.target }
}

// crtConv: value v of the Bismuth type from as one of type to, where a C
// file declares a libc function with other types than std.crt's (Windows'
// 32-bit long).
fn crtConv(view str v, view str from, view str to) : str {
    if from == to || from == "void" || to == "void" || to == "never" { return v; }
    if to.startsWith("*") && from.startsWith("*") { return "mem.cast<{to.sub(1, to.len())}>({v})"; }
    let ff = from == "f32" || from == "f64";
    let tf = to == "f32" || to == "f64";
    let fi = isIntName(from);
    let ti = isIntName(to);
    if tf && (ff || fi) { return "{to}({v})"; }
    if ff && ti { return "crt.ftoi_{to}(f64({v}))"; }
    if fi && ti { return "{to}.wrap({v})"; }
    if from.startsWith("*") && ti { return "{to}.wrap(core.bitcast<i64>({v}))"; }
    if fi && to.startsWith("*") { return "core.bitcast<{to}>(i64.wrap({v}))"; }
    v
}

fn isIntName(view str t) : bool {
    match t {
        "i8" | "u8" | "i16" | "u16" | "i32" | "u32" | "i64" | "u64" => true,
        _ => false,
    }
}

fn alignUp(int n, int a) : int {
    if a <= 1 { return n; }
    (n + a - 1) / a * a
}

fn byteEscape(u8 x) : str {
    let c = int(x);
    if c == 34 { return "\\\""; }
    if c == 92 { return "\\\\"; }
    if c == 123 { return "\\\{"; }
    if c == 125 { return "\\\}"; }
    if c >= 32 && c < 127 {
        let printable = " !\"#$%&'()*+,-./0123456789:;<=>?@ABCDEFGHIJKLMNOPQRSTUVWXYZ[\\]^_`abcdefghijklmnopqrstuvwxyz\{|\}~";
        return printable.sub(c - 32, c - 31);
    }
    let hex = "0123456789abcdef";
    "\\x{hex.sub(c / 16, c / 16 + 1)}{hex.sub(c % 16, c % 16 + 1)}"
}

// f64Text: an exact f64 literal.
fn f64Text(f64 v) : str {
    let bits = core.bitcast<u64>(v);
    if v != v || v == crt_inf() || v == -crt_inf() { return "core.bitcast<f64>({bits}u64)"; }
    let s = "{v}";
    match s.parseFloat() {
        Ok(back) => {
            if core.bitcast<u64>(back) == bits {
                if s.contains(".") || s.contains("e") || s.contains("inf") { return "{s}f64"; }
                return "{s}.0f64";
            }
        },
        Err(e) => {},
    }
    "core.bitcast<f64>({bits}u64)"
}

fn f32Text(f32 v) : str {
    let bits = core.bitcast<u32>(v);
    if v != v { return "core.bitcast<f32>({bits}u32)"; }
    let s = "{v}";
    match s.parseFloat() {
        Ok(back) => {
            if core.bitcast<u32>(f32(back)) == bits {
                if s.contains(".") || s.contains("e") { return "{s}f32"; }
                return "{s}.0f32";
            }
        },
        Err(e) => {},
    }
    "core.bitcast<f32>({bits}u32)"
}

fn crt_inf() : f64 { core.bitcast<f64>(u64(0x7ff0000000000000)) }
