// tool_transpile_c: tests for mc, the C to Bismuth transpiler (`bic c2bi`,
// C mode). The end-to-end tests embed a C program (no #include, so no
// preprocessor is needed) and the output cc's build of it printed: each one
// translates the program, compiles the Bismuth, runs it and compares.

import tests.t;
import tests.toolutil;
import drvlib;
import app;
import minstall.osys;
import std.os.process;
import mc.lex;
import mc.parse;
import mc.transpile;

fn register(ref t.Suite s) {
    ref s.add("TestCSmoke");
    ref s.add("TestCParse");
    ref s.add("TestCEndToEndBasics");
    ref s.add("TestCEndToEndLowLevel");
    ref s.add("TestCAllocaAndInlineHints");
    ref s.add("TestCBitfieldSharedUnit");
    ref s.add("TestCPackedEnum");
    ref s.add("TestCMsVaListAndFloatN");
    ref s.add("TestCErrorRecovery");
    ref s.add("TestCErrorRecoveryStatics");
    ref s.add("TestCWideStringJoin");
    ref s.add("TestCAnonRecordsPointerTypes");
    ref s.add("TestCEnumLargeConstants");
    ref s.add("TestCTempNamesHygiene");
}

fn run(str name, ref t.T tt) : bool {
    if name == "TestCSmoke" { TestCSmoke(ref tt); return true; }
    if name == "TestCParse" { TestCParse(ref tt); return true; }
    if name == "TestCEndToEndBasics" { TestCEndToEndBasics(ref tt); return true; }
    if name == "TestCEndToEndLowLevel" { TestCEndToEndLowLevel(ref tt); return true; }
    if name == "TestCAllocaAndInlineHints" { TestCAllocaAndInlineHints(ref tt); return true; }
    if name == "TestCBitfieldSharedUnit" { TestCBitfieldSharedUnit(ref tt); return true; }
    if name == "TestCPackedEnum" { TestCPackedEnum(ref tt); return true; }
    if name == "TestCMsVaListAndFloatN" { TestCMsVaListAndFloatN(ref tt); return true; }
    if name == "TestCErrorRecovery" { TestCErrorRecovery(ref tt); return true; }
    if name == "TestCErrorRecoveryStatics" { TestCErrorRecoveryStatics(ref tt); return true; }
    if name == "TestCWideStringJoin" { TestCWideStringJoin(ref tt); return true; }
    if name == "TestCAnonRecordsPointerTypes" { TestCAnonRecordsPointerTypes(ref tt); return true; }
    if name == "TestCEnumLargeConstants" { TestCEnumLargeConstants(ref tt); return true; }
    if name == "TestCTempNamesHygiene" { TestCTempNamesHygiene(ref tt); return true; }
    false
}

fn TestCSmoke(ref t.T tt) {
    let List<str> args = ["--help"];
    if transpile.cMain(args) != 0 { ref tt.errorf("--help failed"); }
}

fn TestCParse(ref t.T tt) {
    let src = "struct P \{ int x; unsigned f:3; \}; static int g(struct P *p) \{ return p->x + p->f; \}";
    let lx = lex.tokenize(src);
    var p = parse.newParser(lx);
    parse.parseProgram(ref p);
    if p.prog.errors.len() != 0 { ref tt.errorf("errors: {p.prog.errors}"); }
    if p.prog.recs.len() != 1 || p.prog.recs[0].size != 8 { ref tt.errorf("struct P: {p.prog.recs.len()} records"); }
}

// runC translates src, builds the Bismuth, runs it and compares its output and exit code.
fn runC(ref t.T tt, view str src, view str want, int wantCode) {
    runCWith(ref tt, src, want, wantCode, transpile.Options {});
}

// runCWith is runC with the given c2bi options.
fn runCWith(ref t.T tt, view str src, view str want, int wantCode, view transpile.Options o) {
    let dir = toolutil.tempDir();
    defer toolutil.removeAll(dir);
    let List<(str, str)> sources = [("main.c", src)];
    let r = transpile.translate(sources, o);
    for e in r.errors { ref tt.errorf("translate: {e}"); }
    if r.errors.len() > 0 { return; }
    toolutil.write("{dir}/main.bi", r.code);
    var diags = "";
    var m = toolutil.compileFile("{dir}/main.bi", toolutil.hostOS(), ref diags);
    if diags != "" {
        ref tt.errorf("compile:\n{diags}");
        return;
    }
    let exe = "{dir}/prog";
    let e = drvlib.writeExe(ref m, exe, drvlib.profileNamed("default"), toolutil.hostOS(), osys.hostArch(), false, app.noAppFlags());
    if e != "" {
        ref tt.errorf("link: {e}");
        return;
    }
    let List<str> argv = [exe];
    match process.run(argv, { stdin: .discard }) {
        Ok(res) => {
            if res.stdout != want { ref tt.errorf("output:\n{res.stdout}\nwant:\n{want}\nstderr:\n{res.stderr}"); }
            if (res.status.code ?? -1) != wantCode { ref tt.errorf("exit code {res.status.code ?? -1}, want {wantCode}"); }
        },
        Err(err) => { ref tt.errorf("run: {err}"); },
    }
}

// TestCEndToEndBasics: structs, bit-fields, unions, globals, function pointers, switch, printf.
fn TestCEndToEndBasics(ref t.T tt) {
    runC(ref tt, "typedef unsigned long size_t;
typedef long int64_t;
typedef unsigned int uint32_t;
typedef __builtin_va_list va_list;
int printf(const char *fmt, ...);
int snprintf(char *buf, size_t n, const char *fmt, ...);
int vsnprintf(char *buf, size_t n, const char *fmt, va_list ap);
void *malloc(size_t n);
void *realloc(void *p, size_t n);
void free(void *p);
void *memset(void *d, int c, size_t n);
void *memcpy(void *d, const void *s, size_t n);
size_t strlen(const char *s);
int strcmp(const char *a, const char *b);
char *strcpy(char *d, const char *s);
char *strcat(char *d, const char *s);
void qsort(void *base, size_t n, size_t size, int (*cmp)(const void *, const void *));
double strtod(const char *s, char **end);
typedef struct Node \{ int v; struct Node *next; unsigned flag:1; unsigned kind:3; \} Node;
typedef union \{ double d; unsigned long long u; \} DU;
static int counter = 5;
static const int table[4] = \{1, 2, 3, 4\};
static const char *names[] = \{\"a\", \"bc\", \"def\"\};
static int add(int a, int b) \{ return a + b; \}
static int (*op)(int, int) = add;
int sum(Node *n) \{ int s = 0; while (n) \{ s += n->v; n = n->next; \} return s; \}
int classify(int x) \{
    switch (x) \{ case 0: return 10; case 1: case 2: x += 5; break; default: x = -x; \}
    return x;
\}
int main(void) \{
    Node a = \{1, 0\}, b = \{2, &a\};
    b.flag = 1; b.kind = 5;
    DU du; du.d = 1.5;
    char buf[32];
    int i;
    for (i = 0; i < 4; i++) counter += table[i];
    snprintf(buf, sizeof buf, \"%d-%s\", counter, names[2]);
    printf(\"%s %d %d %u %u %llx %d %d %d\\n\", buf, sum(&b), op(3, 4), b.flag, b.kind, du.u, classify(0), classify(2), classify(-7));
    printf(\"%zu %d\\n\", strlen(buf), (int)(unsigned char)-1);
    return 0;
\}
", "15-def 3 7 1 5 3ff8000000000000 10 7 7
6 255
", 0);
}

// TestCEndToEndLowLevel: varargs, qsort callbacks, static locals, a backward goto,
// Duff's device, struct returns, wrapping arithmetic, realloc, 2-D arrays, %g %e %f.
fn TestCEndToEndLowLevel(ref t.T tt) {
    runC(ref tt, "typedef unsigned long size_t;
typedef long int64_t;
typedef unsigned int uint32_t;
typedef __builtin_va_list va_list;
int printf(const char *fmt, ...);
int snprintf(char *buf, size_t n, const char *fmt, ...);
int vsnprintf(char *buf, size_t n, const char *fmt, va_list ap);
void *malloc(size_t n);
void *realloc(void *p, size_t n);
void free(void *p);
void *memset(void *d, int c, size_t n);
void *memcpy(void *d, const void *s, size_t n);
size_t strlen(const char *s);
int strcmp(const char *a, const char *b);
char *strcpy(char *d, const char *s);
char *strcat(char *d, const char *s);
void qsort(void *base, size_t n, size_t size, int (*cmp)(const void *, const void *));
double strtod(const char *s, char **end);
struct P \{ int x, y; \};
struct S \{ signed int a:5; unsigned b:11; int c; char name[8]; struct P pts[2]; \};
typedef int (*cmpfn)(const void *, const void *);
struct Ops \{ const char *name; int (*f)(int); \};
static int dbl(int x) \{ return x * 2; \}
static int neg(int x) \{ return -x; \}
static const struct Ops ops[] = \{ \{\"dbl\", dbl\}, \{\"neg\", neg\} \};
static int cmpint(const void *a, const void *b) \{ return *(const int *)a - *(const int *)b; \}
static int vsum(int n, ...) \{ __builtin_va_list ap; int s = 0; __builtin_va_start(ap, n); while (n-- > 0) s += __builtin_va_arg(ap, int); __builtin_va_end(ap); return s; \}
static void logf2(const char *fmt, ...) \{ char buf[64]; __builtin_va_list ap; __builtin_va_start(ap, fmt); vsnprintf(buf, sizeof buf, fmt, ap); __builtin_va_end(ap); printf(\"[%s]\\n\", buf); \}
static int counter(void) \{ static int n = 100; return n++; \}
static int gcd(int a, int b) \{ while (b) \{ int t = a % b; a = b; b = t; \} return a; \}
static int back(int n) \{
    int acc = 0;
again:
    acc += n;
    if (--n > 0) goto again;
    return acc;
\}
static int duff(int count) \{ int n = (count + 3) / 4, k = 0; switch (count % 4) \{ case 0: do \{ k++; case 3: k++; case 2: k++; case 1: k++; \} while (--n > 0); \} return k; \}
static struct P mk(int x, int y) \{ struct P p = \{ x, y \}; return p; \}
int main(int argc, char **argv) \{
    struct S s; memset(&s, 0, sizeof s);
    s.a = -3; s.b = 1000; s.c = 7; strcpy(s.name, \"abc\");
    s.pts[1] = mk(4, 5);
    s.a += 1;
    printf(\"%d %u %d %s %d %d\\n\", s.a, s.b, s.c, s.name, s.pts[1].x, s.pts[1].y);
    int arr[5] = \{5, 3, 9, 1, 7\};
    qsort(arr, 5, sizeof(int), cmpint);
    for (int i = 0; i < 5; i++) printf(\"%d%c\", arr[i], i == 4 ? '\\n' : ',');
    for (unsigned i = 0; i < sizeof ops / sizeof ops[0]; i++) printf(\"%s=%d \", ops[i].name, ops[i].f(21));
    printf(\"\\n%d %d %d\\n\", vsum(3, 1, 2, 3), counter(), 0);
    logf2(\"x=%5.2f|%-4d|%04x|%s\", 3.14159, 42, 255, \"hi\");
    printf(\"%d %d %d %d %d\\n\", gcd(84, 36), back(4), duff(7), duff(8), argc);
    long big = 1LL << 40; unsigned u = 0xffffffffu; u += 2;
    printf(\"%lld %u %d %lu\\n\", (long long)big, u, (int)(char)200, (unsigned long)-1);
    char *p = malloc(10); memcpy(p, \"hello\", 6); p = realloc(p, 100); strcat(p, \" world\");
    printf(\"%s %zu %d\\n\", p, strlen(p), strcmp(p, \"hello\"));
    free(p);
    double d = 1e300; d *= 1e10;
    printf(\"%g %g %.3e %f %d\\n\", d, -0.0, 12345.678, 1.0/3, (int)2.9);
    int m[3][4]; int *q = &m[0][0];
    for (int i = 0; i < 12; i++) q[i] = i;
    printf(\"%d %d %ld\\n\", m[2][3], m[1][2], (long)(&m[2][0] - &m[0][0]));
    const char *str = \"xyz\"; int cnt = 0;
    while (*str) \{ cnt += *str++; \}
    printf(\"%d %d\\n\", cnt, (int)sizeof(struct S));
    unsigned char ub = 250; ub += 10; short sh = 32767; sh++;
    printf(\"%d %d %d\\n\", ub, sh, -7 >> 1);
    return 3;
\}
", "-2 1000 7 abc 4 5
1,3,5,7,9
dbl=42 neg=-21 
6 100 0
[x= 3.14|42  |00ff|hi]
12 10 7 8 1
1099511627776 1 -56 18446744073709551615
hello world 11 32
inf -0 1.235e+04 0.333333 2
11 6 8
363 32
4 -32768 -4
", 3);
}

const C_ALLOCA = "typedef unsigned long size_t;
int printf(const char *fmt, ...);
void *alloca(size_t n);
static inline int twice(int x) \{ return x * 2; \}
static __attribute__((noinline)) int slow(int x) \{ return x + 1; \}
static long sum(int n, int salt) \{
    long *a = alloca(n * sizeof(long));
    int *b = __builtin_alloca(16);
    long s = 0;
    b[0] = salt;
    for (int i = 0; i < n; i++) a[i] = twice(i) + b[0];
    for (int i = 0; i < n; i++) s += a[i];
    return s + slow(n);
\}
int main(void) \{
    long t = 0;
    for (int k = 0; k < 300000; k++) t += sum(200, k & 3);
    printf(\"%ld\\n\", t);
    return 0;
\}
";

// alloca is the calling function's stack frame (core.stackAlloc), released
// on return: 300000 calls of 1.6 KB would otherwise hold 480 MB. C's inline
// and noinline come through as Bismuth's hints.
fn TestCAllocaAndInlineHints(ref t.T tt) {
    let List<(str, str)> sources = [("main.c", C_ALLOCA)];
    let r = transpile.translate(sources, transpile.Options {});
    for e in r.errors { ref tt.errorf("translate: {e}"); }
    if r.errors.len() > 0 { return; }
    if r.code.contains("crt.alloca") || r.code.split("core.stackAlloc(").len() != 3 {
        ref tt.errorf("alloca should be core.stackAlloc at both calls:\n{r.code}");
    }
    if !r.code.contains("@inline\nfn twice(") { ref tt.errorf("inline not kept as @inline:\n{r.code}"); }
    if !r.code.contains("@noinline\nfn slow(") { ref tt.errorf("noinline not kept as @noinline:\n{r.code}"); }
    // 300000 * (sum of 2i for i < 200 + 201) + 200 * (sum of k & 3)
    runC(ref tt, C_ALLOCA, "12090300000\n", 0);
}

const C_BITFIELD_UNIT = "typedef unsigned int uint32_t;
typedef unsigned char uint8_t;
int printf(const char *fmt, ...);
struct S \{ int ref; uint32_t len : 31; uint8_t wide : 1; uint32_t hash : 30; uint8_t kind : 2; uint32_t next; \};
static __attribute__((noinline)) void init(struct S *s, int n, int w) \{
    s->ref = 1; s->wide = w; s->len = n; s->kind = 2; s->hash = n * 7; s->next = 9;
\}
int main(void) \{
    struct S s;
    unsigned char *p = (unsigned char *)&s;
    long t = 0;
    for (int i = 0; i < 16; i++) p[i] = 0xff;
    for (int k = 0; k < 1000; k++) \{
        init(&s, k, k & 1);
        t += s.len + s.wide * 3 + s.hash + s.kind + s.next;
    \}
    printf(\"%ld %d %d\\n\", t, (int)sizeof(struct S), p[7] >> 7);
    return 0;
\}
";

// Bit-fields that share a storage unit go through the widest of them: the
// 1-bit uint8_t flag in the top byte of the 31-bit length's word is read
// and written as part of that u32, not as the byte at offset 7 (a byte
// store followed by the word's load is not forwarded from the store
// buffer).
fn TestCBitfieldSharedUnit(ref t.T tt) {
    let List<(str, str)> sources = [("main.c", C_BITFIELD_UNIT)];
    let r = transpile.translate(sources, transpile.Options {});
    for e in r.errors { ref tt.errorf("translate: {e}"); }
    if r.errors.len() > 0 { return; }
    if r.code.contains("mem.offset(mem.cast<u8>(s), 7)") || r.code.contains("mem.offset(mem.cast<u8>(s), 11)") {
        ref tt.errorf("the flag is accessed as its own byte:\n{r.code}");
    }
    // the sum over k < 1000 of k + 3 * (k & 1) + 7 * k + 2 + 9
    runC(ref tt, C_BITFIELD_UNIT, "4008500 16 1\n", 0);
}

const C_PACKED_ENUM = "int printf(const char *fmt, ...);
enum __attribute__((packed)) small \{ A = 0, B = 1, C = 2 \};
enum __attribute__((packed)) clip \{ CLIP_FALSE, CLIP_TRUE, CLIP_NOT_SET \};
enum __attribute__((packed)) tagged \{ T0, T1 = 200 \};
enum trailing \{ R0, R1 = 300 \} __attribute__((packed));
enum __attribute__((packed)) neg \{ N0 = -1, N1 = 100 \};
enum __attribute__((packed)) wide \{ W0 = 0, W1 = 70000 \};
enum __attribute__((packed)) wideneg \{ V0 = -40000, V1 = 1 \};
enum plain \{ P0, P1 \};
enum big \{ G0, G1 = 0x80000000u \};
enum withattr \{ X0 __attribute__((deprecated)), X1 \};
enum fixed8 : unsigned char \{ F0, F1 = 250 \};
enum fixedneg : short \{ H0 = -5, H1 \};
struct s \{ enum small e; unsigned char x; \};
struct t \{ enum clip c; enum neg n; enum trailing r; \};
int main(void) \{
    printf(\"%d %d\\n\", (int)sizeof(enum small), (int)sizeof(struct s));
    printf(\"%d %d %d %d %d %d\\n\", (int)sizeof(enum clip), (int)sizeof(enum tagged), (int)sizeof(enum trailing),
           (int)sizeof(enum neg), (int)sizeof(enum wide), (int)sizeof(enum wideneg));
    printf(\"%d %d %d %d %d %d\\n\", (int)sizeof(enum plain), (int)sizeof(enum big), (int)sizeof(enum withattr),
           (int)sizeof(enum fixed8), (int)sizeof(enum fixedneg), (int)sizeof(struct t));
    enum neg n = N0;
    enum tagged tg = T1;
    enum fixedneg fn = H0;
    enum wide w = W1;
    printf(\"%d %d %d %d\\n\", (int)n, (int)tg, (int)fn, (int)w);
    struct t v = \{CLIP_NOT_SET, N0, R1\};
    printf(\"%d %d %d %d\\n\", v.c, v.n, v.r, n < 0);
    return 0;
\}
";

// TestCPackedEnum: attributes after enum, after an enumerator and after
// the body; a packed enum takes the smallest type that holds its values,
// and C23's enum E : T fixes the type. The sizes are gcc's.
fn TestCPackedEnum(ref t.T tt) {
    runC(ref tt, C_PACKED_ENUM, "1 2
1 1 2 1 4 4
4 4 4 1 2 4
-1 200 -5 70000
2 -1 300 1
", 0);
}

// Wine's PE code (include/msvcrt/vadefs.h) and MinGW code use the Microsoft
// x64 va_list; glibc's headers declare functions on the TS 18661-3 types.
// Wine also declares typedefs again, names members after typedefs and
// takes offsetof with a subscript computed at run time.
const C_MS_VA_FLOATN = "int printf(const char *fmt, ...);
typedef __builtin_ms_va_list ms_va_list;
static int __attribute__((ms_abi)) sum(int n, ...) \{
    ms_va_list ap, ap2;
    __builtin_ms_va_start(ap, n);
    __builtin_ms_va_copy(ap2, ap);
    int s = 0;
    for (int i = 0; i < n; i++) s += __builtin_va_arg(ap, int);
    s += __builtin_va_arg(ap2, int) * 100;
    __builtin_ms_va_end(ap2);
    __builtin_ms_va_end(ap);
    return s;
\}
_Float32 half(_Float32 x) \{ return x / 2; \}
typedef void *HANDLE;
typedef HANDLE HMODULE;
typedef HANDLE HMODULE;
typedef struct \{ int a; \} frame_info;
typedef struct \{ unsigned char Revision; unsigned char Count; unsigned int Sub[1]; \} SID;
typedef struct \{ frame_info frame_info; HANDLE HMODULE; \} ctx;
static unsigned long sidlen(const SID *s) \{ return __builtin_offsetof(SID, Sub[s->Count]); \}
static const char *me(void) \{ return __PRETTY_FUNCTION__; \}
int main(void) \{
    SID sid = \{ 1, 3, \{ 0 \} \};
    ctx c;
    c.frame_info.a = 7;
    c.HMODULE = 0;
    printf(\"%lu %d %s %d\\n\", sidlen(&sid), c.frame_info.a, me(), c.HMODULE == 0);
    _Float64 d = 2.25;
    _Float32x e = 0.25;
    __float128 q = 1.5;
    printf(\"%d %.2f %.2f %.2f %d %d\\n\", sum(3, 1, 2, 3), (double)half(3.0f), d + e, (double)q,
        (int)sizeof(_Float32), (int)sizeof(_Float64));
    return 0;
\}
";

fn TestCMsVaListAndFloatN(ref t.T tt) {
    runC(ref tt, C_MS_VA_FLOATN, "16 7 me 1\n106 1.50 2.50 1.50 4 8\n", 0);
}

// An error stops only the declaration it is in: the functions after it are
// translated, and a function whose body failed stays declared.
fn TestCErrorRecovery(ref t.T tt) {
    let src = "int before(void) \{ return 1; \}
struct S \{ int a; \} s1 = \{ 1 \};
int bad(void) \{ __auto_type x = 1; return x; \}
int after(int x) \{ if (x) \{ return x + 1; \} return 0; \}
typedef struct \{ int b; \} T;
T t1;";
    let lx = lex.tokenize(src);
    var p = parse.newParser(lx);
    parse.parseProgram(ref p);
    if p.prog.errors.len() != 1 { ref tt.errorf("errors: {p.prog.errors}"); }
    var List<str> defined = List<str>();
    var List<str> declared = List<str>();
    for o in p.prog.objs {
        if o.isFunction && o.isDefinition { ref defined.push(o.name); }
        if o.isFunction && !o.isDefinition { ref declared.push(o.name); }
    }
    if defined.len() != 2 || !defined.contains("before") || !defined.contains("after") { ref tt.errorf("defined: {defined}"); }
    if !declared.contains("bad") { ref tt.errorf("declared: {declared}"); }
    var hasT1 = false;
    for o in p.prog.objs { if o.name == "t1" { hasT1 = true; } }
    if !hasT1 { ref tt.errorf("t1 after the error was not parsed"); }
    if p.prog.notes.len() == 0 { ref tt.errorf("no note for bad"); }
}

// A declaration that fails part-way leaves nothing half-built behind: a
// static local whose initializer failed is dropped with its function, and
// the parser does not loop at the end of the input.
fn TestCErrorRecoveryStatics(ref t.T tt) {
    let src = "static int q(int x) \{ static int a[] = \{ 1 + \}; return a[x]; \}
int g(void) \{ return 2; \}
int h(void) \{ static const short w[] = L\"1\" 1 \"2\"; return w[0]; \}
int k(void) \{ return 3; \}";
    let List<(str, str)> sources = [("main.c", src)];
    let r = transpile.translate(sources, transpile.Options {});
    if r.errors.len() != 2 { ref tt.errorf("errors: {r.errors}"); }
    if !r.code.contains("fn g()") || !r.code.contains("fn k()") { ref tt.errorf("g or k missing:\n{r.code}"); }
    if r.code.contains("q_a") || r.code.contains("h_w") { ref tt.errorf("a failed static local was emitted:\n{r.code}"); }
}

// Adjacent narrow and wide literals join into one wide literal (C11 6.4.5),
// and --short-wchar makes L"..." UTF-16, as cc -fshort-wchar does.
const C_WIDE_JOIN = "int printf(const char *fmt, ...);
typedef unsigned short WCHAR;
static const WCHAR s[] = L\"ab\" \"c\\0\" \"1847\";
static const WCHAR u[] = \"x\" L\"\\u00e9\" \"é\";
int main(void) \{
    printf(\"%d %d %d %d\\n\", (int)sizeof(s), s[1], s[3], s[4]);
    printf(\"%d %d %d %d\\n\", (int)sizeof(u), u[0], u[1], u[2]);
    return 0;
\}";

fn TestCWideStringJoin(ref t.T tt) {
    runCWith(ref tt, C_WIDE_JOIN, "18 98 0 49\n8 120 233 233\n", 0, transpile.Options { shortWchar: true });
}

// Two anonymous structs alike but for their pointer targets stay two
// structs (msvcrt's __lc_time_data has one of char pointers and one of
// WCHAR pointers).
fn TestCAnonRecordsPointerTypes(ref t.T tt) {
    runC(ref tt, "int printf(const char *fmt, ...);
struct T \{
    union \{ const char *s[2]; struct \{ const char *a; const char *b; \} names; \} str;
    union \{ const unsigned short *s[2]; struct \{ const unsigned short *a; const unsigned short *b; \} names; \} wstr;
\};
static const unsigned short w[] = \{ 104, 105, 0 \};
int main(void) \{
    struct T t;
    t.str.names.a = \"x\";
    t.wstr.names.a = w;
    printf(\"%d %d %c\\n\", (int)sizeof(t), t.wstr.names.a[1], t.str.names.a[0]);
    return 0;
\}", "32 105 x\n", 0);
}

// An enumerator that does not fit int takes the enum's type, as in GCC:
// unsigned int for 0x80000200 (msvcrt's FENV_Y_UP), long past that.
fn TestCEnumLargeConstants(ref t.T tt) {
    runC(ref tt, "int printf(const char *fmt, ...);
enum E \{ A = 1, B = 0x80000200 \};
enum F \{ C = -1, D = 0x100000000 \};
int main(void) \{
    unsigned r = 0;
    r |= B;
    printf(\"%u %d %d %ld\\n\", r, (int)sizeof(B), B > 0, (long)D);
    return 0;
\}", "2147484160 4 1 4294967296\n", 0);
}

// C locals with the names of the emitter's temporaries (lp, sp, old, st,
// a1, sw1) keep their own values (kernelbase/file.c has
// tmpshortpath[sp++] = longpath[lp++]).
fn TestCTempNamesHygiene(ref t.T tt) {
    runC(ref tt, "int printf(const char *fmt, ...);
int main(void) \{
    unsigned short src[4] = \{ 7, 8, 9, 0 \}, dst[4] = \{ 0 \};
    unsigned lp = 1, sp = 0, old = 5, st = 2, a1 = 3, sw1 = 1;
    dst[sp++] = src[lp++];
    dst[sp++] = src[lp++];
    switch (sw1) \{ case 1: old += a1; break; default: break; \}
    printf(\"%d %d %u %u %u %u\\n\", dst[0], dst[1], lp, sp, old, st);
    return 0;
\}", "8 9 3 2 8 2\n", 0);
}
