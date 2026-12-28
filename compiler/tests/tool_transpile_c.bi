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
import mc.ast;
import mc.emit;
import std.time;

fn register(ref t.Suite s) {
    ref s.add("TestCSmoke");
    ref s.add("TestCParse");
    ref s.add("TestCEndToEndBasics");
    ref s.add("TestCEndToEndLowLevel");
    ref s.add("TestCAllocaAndInlineHints");
    ref s.add("TestCBitfieldSharedUnit");
    ref s.add("TestCPackedEnum");
    ref s.add("TestCAtomics");
    ref s.add("TestCLinuxDmaBufHeaders");
    ref s.add("TestCMemfdShared");
    ref s.add("TestCMemfdOver");
    ref s.add("TestCThreads");
    ref s.add("TestCPosixFiles");
    ref s.add("TestCOverflowSignals");
    ref s.add("TestCDirsParser");
    ref s.add("TestCRuntimeOffsetof");
    ref s.add("TestCLocalLabels");
    ref s.add("TestCCleanup");
    ref s.add("TestCPragmaPack");
    ref s.add("TestCTwoFilesNestedStruct");
    ref s.add("TestCVectorTypes");
    ref s.add("TestCSseHeaders");
    ref s.add("TestCRegex");
    ref s.add("TestCElfInotify");
    ref s.add("TestCLibcExtras");
    ref s.add("TestCStreams");
    ref s.add("TestCZlib");
    ref s.add("TestCAlignasMember");
    ref s.add("TestCTwoFilesIncompletePointer");
    ref s.add("TestCTruncateAndLocks");
    ref s.add("TestCMmapShared");
    ref s.add("TestCMsVaListAndFloatN");
    ref s.add("TestCErrorRecovery");
    ref s.add("TestCErrorRecoveryStatics");
    ref s.add("TestCWideStringJoin");
    ref s.add("TestCAnonRecordsPointerTypes");
    ref s.add("TestCEnumLargeConstants");
    ref s.add("TestCCaseConstants");
    ref s.add("TestCFlexibleMemberInit");
    ref s.add("TestCBitfieldChain");
    ref s.add("TestCTempNamesHygiene");
    ref s.add("TestCManyStructs");
    ref s.add("TestCManySources");
    ref s.add("TestCTwoFilesOpaqueHandle");
    ref s.add("TestCTwoFilesOtherTypes");
    ref s.add("TestCLastArray");
    ref s.add("TestCConstructors");
    ref s.add("TestCWeakFunctions");
    ref s.add("TestCExternFunctions");
    ref s.add("TestCGeneric");
    ref s.add("TestCRunTimeArrays");
    ref s.add("TestCSmallGaps");
    ref s.add("TestCConstantBits");
    ref s.add("TestCAlign");
    ref s.add("TestCStackAndTail");
    ref s.add("TestCTables");
    ref s.add("TestCHeaderFunctions");
    ref s.add("TestCSetjmp");
    ref s.add("TestCLabelsAsValues");
    ref s.add("TestCFunctionAddresses");
    ref s.add("TestCLibcOtherTypes");
    ref s.add("TestCFrameAddress");
    ref s.add("TestCRoundingModes");
    ref s.add("TestCNoProcessHeaders");
    ref s.add("TestCOwnLibrary");
    ref s.add("TestCCrtSignatures");
}

fn run(str name, ref t.T tt) : bool {
    if name == "TestCSmoke" { TestCSmoke(ref tt); return true; }
    if name == "TestCParse" { TestCParse(ref tt); return true; }
    if name == "TestCEndToEndBasics" { TestCEndToEndBasics(ref tt); return true; }
    if name == "TestCEndToEndLowLevel" { TestCEndToEndLowLevel(ref tt); return true; }
    if name == "TestCAllocaAndInlineHints" { TestCAllocaAndInlineHints(ref tt); return true; }
    if name == "TestCBitfieldSharedUnit" { TestCBitfieldSharedUnit(ref tt); return true; }
    if name == "TestCPackedEnum" { TestCPackedEnum(ref tt); return true; }
    if name == "TestCAtomics" { TestCAtomics(ref tt); return true; }
    if name == "TestCLinuxDmaBufHeaders" { TestCLinuxDmaBufHeaders(ref tt); return true; }
    if name == "TestCMemfdShared" { TestCMemfdShared(ref tt); return true; }
    if name == "TestCMemfdOver" { TestCMemfdOver(ref tt); return true; }
    if name == "TestCThreads" { TestCThreads(ref tt); return true; }
    if name == "TestCPosixFiles" { TestCPosixFiles(ref tt); return true; }
    if name == "TestCOverflowSignals" { TestCOverflowSignals(ref tt); return true; }
    if name == "TestCDirsParser" { TestCDirsParser(ref tt); return true; }
    if name == "TestCRuntimeOffsetof" { TestCRuntimeOffsetof(ref tt); return true; }
    if name == "TestCLocalLabels" { TestCLocalLabels(ref tt); return true; }
    if name == "TestCCleanup" { TestCCleanup(ref tt); return true; }
    if name == "TestCPragmaPack" { TestCPragmaPack(ref tt); return true; }
    if name == "TestCTwoFilesNestedStruct" { TestCTwoFilesNestedStruct(ref tt); return true; }
    if name == "TestCVectorTypes" { TestCVectorTypes(ref tt); return true; }
    if name == "TestCSseHeaders" { TestCSseHeaders(ref tt); return true; }
    if name == "TestCRegex" { TestCRegex(ref tt); return true; }
    if name == "TestCElfInotify" { TestCElfInotify(ref tt); return true; }
    if name == "TestCLibcExtras" { TestCLibcExtras(ref tt); return true; }
    if name == "TestCStreams" { TestCStreams(ref tt); return true; }
    if name == "TestCZlib" { TestCZlib(ref tt); return true; }
    if name == "TestCAlignasMember" { TestCAlignasMember(ref tt); return true; }
    if name == "TestCTwoFilesIncompletePointer" { TestCTwoFilesIncompletePointer(ref tt); return true; }
    if name == "TestCTruncateAndLocks" { TestCTruncateAndLocks(ref tt); return true; }
    if name == "TestCMmapShared" { TestCMmapShared(ref tt); return true; }
    if name == "TestCMsVaListAndFloatN" { TestCMsVaListAndFloatN(ref tt); return true; }
    if name == "TestCErrorRecovery" { TestCErrorRecovery(ref tt); return true; }
    if name == "TestCErrorRecoveryStatics" { TestCErrorRecoveryStatics(ref tt); return true; }
    if name == "TestCWideStringJoin" { TestCWideStringJoin(ref tt); return true; }
    if name == "TestCAnonRecordsPointerTypes" { TestCAnonRecordsPointerTypes(ref tt); return true; }
    if name == "TestCEnumLargeConstants" { TestCEnumLargeConstants(ref tt); return true; }
    if name == "TestCCaseConstants" { TestCCaseConstants(ref tt); return true; }
    if name == "TestCFlexibleMemberInit" { TestCFlexibleMemberInit(ref tt); return true; }
    if name == "TestCBitfieldChain" { TestCBitfieldChain(ref tt); return true; }
    if name == "TestCTempNamesHygiene" { TestCTempNamesHygiene(ref tt); return true; }
    if name == "TestCManyStructs" { TestCManyStructs(ref tt); return true; }
    if name == "TestCManySources" { TestCManySources(ref tt); return true; }
    if name == "TestCTwoFilesOpaqueHandle" { TestCTwoFilesOpaqueHandle(ref tt); return true; }
    if name == "TestCWeakFunctions" { TestCWeakFunctions(ref tt); return true; }
    if name == "TestCExternFunctions" { TestCExternFunctions(ref tt); return true; }
    if name == "TestCGeneric" { TestCGeneric(ref tt); return true; }
    if name == "TestCHeaderFunctions" { TestCHeaderFunctions(ref tt); return true; }
    if name == "TestCTables" { TestCTables(ref tt); return true; }
    if name == "TestCStackAndTail" { TestCStackAndTail(ref tt); return true; }
    if name == "TestCAlign" { TestCAlign(ref tt); return true; }
    if name == "TestCConstructors" { TestCConstructors(ref tt); return true; }
    if name == "TestCLastArray" { TestCLastArray(ref tt); return true; }
    if name == "TestCTwoFilesOtherTypes" { TestCTwoFilesOtherTypes(ref tt); return true; }
    if name == "TestCRunTimeArrays" { TestCRunTimeArrays(ref tt); return true; }
    if name == "TestCSmallGaps" { TestCSmallGaps(ref tt); return true; }
    if name == "TestCConstantBits" { TestCConstantBits(ref tt); return true; }
    if name == "TestCSetjmp" { TestCSetjmp(ref tt); return true; }
    if name == "TestCLabelsAsValues" { TestCLabelsAsValues(ref tt); return true; }
    if name == "TestCFunctionAddresses" { TestCFunctionAddresses(ref tt); return true; }
    if name == "TestCLibcOtherTypes" { TestCLibcOtherTypes(ref tt); return true; }
    if name == "TestCFrameAddress" { TestCFrameAddress(ref tt); return true; }
    if name == "TestCRoundingModes" { TestCRoundingModes(ref tt); return true; }
    if name == "TestCNoProcessHeaders" { TestCNoProcessHeaders(ref tt); return true; }
    if name == "TestCOwnLibrary" { TestCOwnLibrary(ref tt); return true; }
    if name == "TestCCrtSignatures" { TestCCrtSignatures(ref tt); return true; }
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
    // a call to an undeclared function is an error, as in C99 and GCC 14
    var q = parse.newParser(lex.tokenize("int f(void) \{ return undeclared(1); \}"));
    parse.parseProgram(ref q);
    if q.prog.errors.len() != 1 || !q.prog.errors[0].contains("implicit declaration of function undeclared") {
        ref tt.errorf("implicit declaration: {q.prog.errors}");
    }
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
    buildRun(ref tt, dir, r.code, want, wantCode);
}

// buildRun compiles the Bismuth code in dir, runs it and compares its output and exit code.
fn buildRun(ref t.T tt, view str dir, view str code, view str want, int wantCode) {
    toolutil.write("{dir}/main.bi", code);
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

// runCHeaders translates src as bic c2bi does from the command line:
// preprocessed by cc against the bundled headers. Without a cc it skips.
fn runCHeaders(ref t.T tt, view str src, view str want, int wantCode) {
    let List<str> probe = ["cc", "--version"];
    match process.run(probe, { stdin: .discard }) {
        Ok(res) => {
            if (res.status.code ?? -1) != 0 {
                ref tt.skip("no cc to preprocess with");
                return;
            }
        },
        Err(e) => {
            ref tt.skip("no cc to preprocess with");
            return;
        },
    }
    let dir = toolutil.tempDir();
    defer toolutil.removeAll(dir);
    toolutil.write("{dir}/main.c", src.replace("@PATH@", "{dir}/data.txt"));
    let List<str> args = ["{dir}/main.c", "-o", "{dir}/c.bi", "--report", "{dir}/report.md"];
    if transpile.cMain(args) != 0 {
        ref tt.errorf("bic c2bi failed");
        return;
    }
    var err = "";
    let code = toolutil.read("{dir}/c.bi", ref err);
    if err != "" {
        ref tt.errorf("read c.bi: {err}");
        return;
    }
    buildRun(ref tt, dir, code, want, wantCode);
}

const C_ATOMICS = "#include <stdio.h>
#include <stdint.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdalign.h>
#include <endian.h>

struct s \{ char c; uint8_t b; uint16_t h; uint32_t w; uint64_t q; void *p; \};
static atomic_int counter = ATOMIC_VAR_INIT(5);

int main(void) \{
    struct s v = \{ 1, 250, 65530, 4000000000u, 1, 0 \};
    printf(\"%d\\n\", __atomic_fetch_add(&v.b, 10, __ATOMIC_SEQ_CST));
    printf(\"%d %d\\n\", v.b, v.c);
    printf(\"%u\\n\", (unsigned)__atomic_add_fetch(&v.h, 10, __ATOMIC_RELAXED));
    uint32_t e = 4000000000u;
    bool ok = __atomic_compare_exchange_n(&v.w, &e, 7, 0, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST);
    printf(\"%d %u\\n\", ok, v.w);
    e = 99;
    ok = __atomic_compare_exchange_n(&v.w, &e, 8, 0, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST);
    printf(\"%d %u %u\\n\", ok, v.w, e);
    printf(\"%lu\\n\", (unsigned long)__sync_fetch_and_or(&v.q, 6));
    printf(\"%lu\\n\", (unsigned long)__sync_sub_and_fetch(&v.q, 1));
    printf(\"%d\\n\", __sync_bool_compare_and_swap(&v.q, 6, 40));
    printf(\"%lu\\n\", (unsigned long)__sync_val_compare_and_swap(&v.q, 1, 2));
    void *old = __atomic_exchange_n(&v.p, (void *)&v, __ATOMIC_SEQ_CST);
    printf(\"%d %d\\n\", old == 0, v.p == &v);
    atomic_fetch_add(&counter, 3);
    atomic_fetch_sub_explicit(&counter, 1, memory_order_relaxed);
    printf(\"%d\\n\", atomic_load(&counter));
    atomic_store(&counter, -2);
    int x = atomic_exchange(&counter, 11);
    printf(\"%d %d\\n\", x, counter);
    int16_t sh = -5;
    __atomic_fetch_sub(&sh, 3, __ATOMIC_SEQ_CST);
    printf(\"%d\\n\", sh);
    __atomic_thread_fence(__ATOMIC_SEQ_CST);
    __sync_synchronize();
    atomic_flag f = ATOMIC_FLAG_INIT;
    int f1 = atomic_flag_test_and_set(&f);
    int f2 = atomic_flag_test_and_set(&f);
    printf(\"%d %d\\n\", f1, f2);
    atomic_flag_clear(&f);
    printf(\"%d\\n\", atomic_flag_test_and_set(&f));
    printf(\"%d %d\\n\", (int)__atomic_always_lock_free(8, 0), (int)alignof(uint64_t));
    printf(\"%x %x\\n\", htobe32(0x11223344), le16toh(0x1234));
    return 0;
\}
";

const C_DMABUF = "#include <stdio.h>
#include <linux/dma-buf.h>
#include <linux/udmabuf.h>

int main(void) \{
    struct udmabuf_create c = \{ .memfd = 3, .flags = UDMABUF_FLAGS_CLOEXEC, .size = 4096 \};
    printf(\"%x %x %x\\n\", (unsigned)UDMABUF_CREATE, (unsigned)UDMABUF_CREATE_LIST, (unsigned)DMA_BUF_IOCTL_SYNC);
    printf(\"%x %x %x\\n\", (unsigned)DMA_BUF_SET_NAME_B, (unsigned)DMA_BUF_IOCTL_EXPORT_SYNC_FILE, (unsigned)DMA_BUF_IOCTL_IMPORT_SYNC_FILE);
    printf(\"%d %d %d %d\\n\", (int)sizeof(c), (int)sizeof(struct udmabuf_create_list), DMA_BUF_SYNC_RW | DMA_BUF_SYNC_END, DMA_BUF_NAME_LEN);
    printf(\"%u %u %lu\\n\", c.memfd, c.flags, (unsigned long)c.size);
    return 0;
\}
";

// linux/dma-buf.h and linux/udmabuf.h (virglrenderer's Venus renderer
// includes them) give the kernel's ioctl numbers and struct sizes.
fn TestCLinuxDmaBufHeaders(ref t.T tt) {
    runCHeaders(ref tt, C_DMABUF, "40187542 40087543 40086200
40086201 c0086202 40086203
24 8 7 32
3 1 4096
", 0);
}

const C_MEMFD = "#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <sys/mman.h>
#include <sys/stat.h>

int main(void) \{
    int fd = memfd_create(\"t\", MFD_CLOEXEC);
    if (fd < 0 || ftruncate(fd, 10000) != 0) \{ printf(\"create failed\\n\"); return 1; \}
    char *a = mmap(NULL, 12288, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    char *b = mmap(NULL, 8192, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 4096);
    if (a == MAP_FAILED || b == MAP_FAILED) \{ printf(\"map failed\\n\"); return 1; \}
    strcpy(a + 4096, \"shared\");
    b[100] = 'x';
    struct stat st;
    fstat(fd, &st);
    printf(\"%s %c %ld\\n\", b, a[4196], (long)st.st_size);
    char buf[8] = \{0\};
    lseek(fd, 4096, SEEK_SET);
    printf(\"%ld %s\\n\", (long)read(fd, buf, 6), buf);
    char *p = mmap(NULL, 4096, PROT_READ | PROT_WRITE, MAP_PRIVATE, fd, 4096);
    p[0] = 'S';
    printf(\"%c %c %d\\n\", p[0], a[4096], ftruncate(fd, 1 << 20));
    munmap(p, 4096);
    munmap(b, 8192);
    munmap(a, 12288);
    printf(\"%d %ld\\n\", ftruncate(fd, 1 << 20), (long)lseek(fd, 0, SEEK_END));
    printf(\"%d\\n\", close(fd));
    return 0;
\}
";

// memfd_create: two MAP_SHARED mappings of one memfd are the same memory,
// read sees what they wrote, MAP_PRIVATE is a copy, and the file cannot
// grow past its buffer while mapped (as vkr's shared-memory blobs need).
fn TestCMemfdShared(ref t.T tt) {
    runCHeaders(ref tt, C_MEMFD, "shared x 10000
6 shared
S s -1
0 1048576
0
", 0);
}

// std.crt's memfdOver: a memfd over memory its caller owns. MAP_SHARED
// gives that memory, its size is fixed (EFBIG), closing it frees nothing,
// and over null it is a size alone (mmap: ENXIO). memfdMemory: memfds'
// buffers from the program's functions, and back to them; memfdData
const BI_MEMFD_OVER = "import std.crt;

fn given() : *int unsafe \{ mem.cast<int>(core.static<[4]int>(\"test.given\")) \}

export c fn testAlloc(i64 n) : *u8 \{
    unsafe \{
        let g = given();
        g[0] += 1;
        g[1] = int(n);
        let raw = mem.alloc<u8>(int(n) + 4096);
        let p = core.bitcast<*u8>((core.bitcast<int>(raw) + 4095) & -4096);
        for i in 0..int(n) \{ p[i] = u8(0); \}
        g[2] = core.bitcast<int>(p);
        p
    \}
\}

export c fn testFree(*u8 p) \{
    unsafe \{
        let g = given();
        if core.bitcast<int>(p) == g[2] \{ g[3] += 1; \}
    \}
\}

fn main() \{
    unsafe \{
        let p = mem.alloc<u8>(8192);
        p[0] = u8(65);
        let fd = crt.memfdOver(p, 8192);
        let q = crt.mmap(mem.null<u8>(), u64(8192), i32(3), i32(1), fd, i64(0));
        q[1] = u8(66);
        print(\"\{core.bitcast<int>(q) == core.bitcast<int>(p)\} \{p[1]\} \{crt.lseek(fd, i64(0), i32(2))\}\");
        let grow = crt.ftruncate(fd, i64(16384));
        print(\"\{grow\} \{crt.__mc_errno()[0]\} \{crt.ftruncate(fd, i64(8192))\}\");
        let _ = crt.lseek(fd, i64(8190), i32(0));
        var [4]u8 w = [u8(1), u8(2), u8(3), u8(4)];
        let wrote = crt.write(fd, mem.addr(w[0]), u64(4));
        print(\"\{wrote\} \{crt.__mc_errno()[0]\}\");
        let _ = crt.munmap(q, u64(8192));
        let _ = crt.close(fd);
        p[2] = u8(67);
        print(\"\{p[0]\} \{p[1]\} \{p[2]\}\");
        let t = crt.memfdOver(mem.null<u8>(), 4096);
        let r = crt.mmap(mem.null<u8>(), u64(4096), i32(3), i32(1), t, i64(0));
        print(\"\{crt.lseek(t, i64(0), i32(2))\} \{core.bitcast<int>(r)\} \{crt.__mc_errno()[0]\} \{crt.close(t)\}\");
        crt.memfdMemory(core.bitcast<crt.MemfdAlloc>(core.fnAddr(testAlloc)), core.bitcast<crt.MemfdFree>(core.fnAddr(testFree)));
        let s = crt.memfd_create(core.bitcast<*i8>(0), u32(0));
        let _ = crt.ftruncate(s, i64(5000));
        let d = crt.mmap(mem.null<u8>(), u64(5000), i32(3), i32(1), s, i64(0));
        d[4999] = u8(9);
        let g = given();
        print(\"\{g[0]\} \{g[1]\} \{core.bitcast<int>(d) == g[2]\} \{core.bitcast<int>(crt.memfdData(s)) == g[2]\}\");
        let _ = crt.close(s);
        let before = g[3];
        let _ = crt.munmap(d, u64(5000));
        print(\"\{before\} \{g[3]\}\");
    \}
\}
";

fn TestCMemfdOver(ref t.T tt) {
    let dir = toolutil.tempDir();
    defer toolutil.removeAll(dir);
    buildRun(ref tt, dir, BI_MEMFD_OVER, "true 66 8192
-1 27 0
-1 27
65 66 67
4096 -1 6 0
1 8192 true true
0 1
", 0);
}

// The GCC __atomic and __sync builtins and stdatomic.h, on objects of 1 to
// 8 bytes (a byte inside a struct, a short, pointers), give what gcc's do.
fn TestCAtomics(ref t.T tt) {
    runCHeaders(ref tt, C_ATOMICS, "250
4 1
4
1 7
0 7 7
1
6
1
40
1 1
7
-2 11
-8
0 1
0
1 8
44332211 1234
", 0);
}

const C_THREADS = "#include <stdio.h>
#include <stdlib.h>
#include <pthread.h>
#include <threads.h>
#include <stdatomic.h>
#include <errno.h>
#include <time.h>

#define N 8
#define ITERS 2000

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t cv = PTHREAD_COND_INITIALIZER;
static long total = 0;
static int ready = 0;
static atomic_long hits = 0;
static pthread_once_t once = PTHREAD_ONCE_INIT;
static int onceRuns = 0;
static pthread_key_t key;
static int dtorRuns = 0;
static pthread_rwlock_t rw = PTHREAD_RWLOCK_INITIALIZER;

static void initOnce(void) \{ onceRuns++; \}
static void dtor(void *p) \{ __atomic_fetch_add(&dtorRuns, 1, __ATOMIC_SEQ_CST); free(p); \}

static void *worker(void *arg) \{
    long id = (long)arg;
    pthread_once(&once, initOnce);
    long *mine = malloc(sizeof(long));
    *mine = id;
    pthread_setspecific(key, mine);
    for (int i = 0; i < ITERS; i++) \{
        pthread_mutex_lock(&lock);
        total += 1;
        pthread_mutex_unlock(&lock);
        atomic_fetch_add(&hits, 1);
    \}
    pthread_rwlock_rdlock(&rw);
    pthread_rwlock_unlock(&rw);
    pthread_mutex_lock(&lock);
    while (!ready) pthread_cond_wait(&cv, &lock);
    pthread_mutex_unlock(&lock);
    long *back = pthread_getspecific(key);
    return (void *)(*back * 10);
\}

static int c11(void *arg) \{ return *(int *)arg + 1; \}

int main(void) \{
    pthread_key_create(&key, dtor);
    pthread_t t[N];
    for (long i = 0; i < N; i++) pthread_create(&t[i], NULL, worker, (void *)i);
    struct timespec ts;
    clock_gettime(CLOCK_REALTIME, &ts);
    ts.tv_nsec += 50000000;
    if (ts.tv_nsec >= 1000000000) \{ ts.tv_sec++; ts.tv_nsec -= 1000000000; \}
    pthread_mutex_lock(&lock);
    int r = pthread_cond_timedwait(&cv, &lock, &ts);
    printf(\"timedwait: %s\\n\", r == ETIMEDOUT ? \"timed out\" : \"woke\");
    ready = 1;
    pthread_cond_broadcast(&cv);
    pthread_mutex_unlock(&lock);
    long sum = 0;
    for (int i = 0; i < N; i++) \{
        void *res;
        pthread_join(t[i], &res);
        sum += (long)res;
    \}
    printf(\"total %ld hits %ld sum %ld once %d dtors %d\\n\", total, (long)hits, sum, onceRuns, dtorRuns);
    pthread_mutexattr_t a;
    pthread_mutexattr_init(&a);
    pthread_mutexattr_settype(&a, PTHREAD_MUTEX_RECURSIVE);
    pthread_mutex_t rm;
    pthread_mutex_init(&rm, &a);
    pthread_mutex_lock(&rm);
    pthread_mutex_lock(&rm);
    printf(\"trylock again: %d\\n\", pthread_mutex_trylock(&rm));
    pthread_mutex_unlock(&rm);
    pthread_mutex_unlock(&rm);
    pthread_mutex_unlock(&rm);
    printf(\"busy: %d\\n\", pthread_mutex_trylock(&lock) == 0 && pthread_mutex_trylock(&lock) == EBUSY);
    pthread_mutex_unlock(&lock);
    pthread_rwlock_wrlock(&rw);
    printf(\"rw busy: %d\\n\", pthread_rwlock_tryrdlock(&rw) == EBUSY);
    pthread_rwlock_unlock(&rw);
    thrd_t ct;
    int in = 41, out = 0;
    thrd_create(&ct, c11, &in);
    thrd_join(ct, &out);
    mtx_t m;
    mtx_init(&m, mtx_plain);
    mtx_lock(&m);
    mtx_unlock(&m);
    mtx_destroy(&m);
    printf(\"c11 %d self %d\\n\", out, thrd_equal(thrd_current(), thrd_current()));
    return 0;
\}
";

// pthreads (mutex, condition with a timeout, once, keys and their
// destructors, read-write and recursive locks) and C11 threads.h.
fn TestCThreads(ref t.T tt) {
    runCHeaders(ref tt, C_THREADS, "timedwait: timed out
total 16000 hits 16000 sum 280 once 1 dtors 8
trylock again: 0
busy: 1
rw busy: 1
c11 42 self 1
", 0);
}

const C_POSIX_FILES = "#include <stdio.h>
#include <string.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#include <sys/stat.h>
#include <sys/mman.h>
#include <sys/types.h>
#include <sys/random.h>
#include <sys/ioctl.h>
#include <dlfcn.h>
#include <locale.h>
#include <sched.h>
#include <netinet/in.h>

int main(int argc, char **argv) \{
    const char *path = argc > 1 ? argv[1] : \"@PATH@\";
    int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
    printf(\"open %d\\n\", fd >= 0);
    printf(\"write %zd\\n\", write(fd, \"hello, posix\\n\", 13));
    close(fd);
    struct stat st;
    int sr = stat(path, &st);
    printf(\"stat %d size %ld reg %d\\n\", sr, (long)st.st_size, S_ISREG(st.st_mode));
    fd = open(path, O_RDONLY);
    char buf[64] = \{0\};
    printf(\"pread %zd \", pread(fd, buf, 5, 7));
    printf(\"[%s]\\n\", buf);
    printf(\"lseek %ld\\n\", (long)lseek(fd, 0, SEEK_END));
    struct stat fs;
    int fr = fstat(fd, &fs);
    printf(\"fstat %d size %ld\\n\", fr, (long)fs.st_size);
    char *m = mmap(NULL, 13, PROT_READ, MAP_PRIVATE, fd, 0);
    printf(\"mmap %d [%.5s]\\n\", m != MAP_FAILED, m);
    munmap(m, 13);
    long *z = mmap(NULL, 1 << 16, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    printf(\"anon %d aligned %d zero %ld\\n\", z != MAP_FAILED, ((unsigned long)z & 4095) == 0, z[100]);
    munmap(z, 1 << 16);
    close(fd);
    int a1 = access(path, F_OK);
    int a2 = access(\"/nonexistent/x\", F_OK) == -1 && errno == ENOENT;
    printf(\"access %d %d\\n\", a1, a2);
    printf(\"unlink %d\\n\", unlink(path));
    int ir = ioctl(0, 0x1234);
    printf(\"ioctl %d %d\\n\", ir, errno == ENOTTY);
    unsigned char r[16];
    printf(\"random %zd\\n\", getrandom(r, sizeof r, 0));
    printf(\"dlopen %d\\n\", dlopen(\"libfoo.so\", RTLD_NOW) == NULL);
    printf(\"pagesize %ld cpus %d\\n\", sysconf(_SC_PAGESIZE), sysconf(_SC_NPROCESSORS_ONLN) > 0);
    cpu_set_t cs;
    sched_getaffinity(0, sizeof cs, &cs);
    printf(\"affinity %d\\n\", CPU_COUNT(&cs) > 0);
    printf(\"pid %d\\n\", getpid() > 0);
    printf(\"htons %x\\n\", htons(0x1234));
    printf(\"locale %s\\n\", setlocale(LC_ALL, \"C\"));
    return 0;
\}
";

// open, write, pread, lseek, stat, fstat, mmap (a file and anonymous),
// access, unlink; ioctl and dlopen fail as documented; getrandom,
// sysconf, sched_getaffinity, setlocale.
fn TestCPosixFiles(ref t.T tt) {
    runCHeaders(ref tt, C_POSIX_FILES, "open 1
write 13
stat 0 size 13 reg 1
pread 5 [posix]
lseek 13
fstat 0 size 13
mmap 1 [hello]
anon 1 aligned 1 zero 0
access 0 1
unlink 0
ioctl -1 1
random 16
dlopen 1
pagesize 4096 cpus 1
affinity 1
pid 1
htons 3412
locale C
", 0);
}

const C_OVERFLOW_SIGNALS = "#include <stdio.h>
#include <stdint.h>
#include <limits.h>
#include <signal.h>
#include <strings.h>
#include <assert.h>
#include <pthread.h>
#include <sys/resource.h>

static_assert(sizeof(int) == 4, \"int\");
static pthread_barrier_t bar;
static int arrived = 0;
static void *w(void *a) \{ __atomic_fetch_add(&arrived, 1, __ATOMIC_SEQ_CST); pthread_barrier_wait(&bar); return a; \}

int main(void) \{
    int r; unsigned u; long l; unsigned long ul; int8_t c; uint16_t h;
    int o;
    o = __builtin_add_overflow(INT_MAX, 1, &r); printf(\"%d %d\\n\", o, r);
    o = __builtin_add_overflow(1, 2, &r); printf(\"%d %d\\n\", o, r);
    o = __builtin_sub_overflow(0u, 1u, &u); printf(\"%d %u\\n\", o, u);
    o = __builtin_sub_overflow(-1, INT_MIN, &r); printf(\"%d %d\\n\", o, r);
    o = __builtin_mul_overflow(LONG_MAX, 2L, &l); printf(\"%d %ld\\n\", o, l);
    o = __builtin_mul_overflow(-3, 5, &l); printf(\"%d %ld\\n\", o, l);
    o = __builtin_mul_overflow(ULONG_MAX, ULONG_MAX, &ul); printf(\"%d %lu\\n\", o, ul);
    o = __builtin_add_overflow(-1, 0u, &u); printf(\"%d %u\\n\", o, u);
    o = __builtin_add_overflow(100, 27, &c); printf(\"%d %d\\n\", o, c);
    o = __builtin_add_overflow(100, 28, &c); printf(\"%d %d\\n\", o, c);
    o = __builtin_mul_overflow(300, 300, &h); printf(\"%d %u\\n\", o, h);
    o = __builtin_mul_overflow(LONG_MIN, -1L, &l); printf(\"%d %ld\\n\", o, l);
    sigset_t s; sigemptyset(&s); sigaddset(&s, SIGUSR1);
    printf(\"%d %d\\n\", sigismember(&s, SIGUSR1), sigismember(&s, SIGUSR2));
    printf(\"%d %d\\n\", strcasecmp(\"HeLLo\", \"hello\") == 0, strncasecmp(\"abcX\", \"ABCy\", 3) == 0);
    struct rlimit rl; getrlimit(RLIMIT_NOFILE, &rl); printf(\"%d\\n\", rl.rlim_cur > 0);
    pthread_barrier_init(&bar, NULL, 4);
    pthread_t t[3];
    for (long i = 0; i < 3; i++) pthread_create(&t[i], NULL, w, (void *)i);
    int serial = pthread_barrier_wait(&bar);
    for (int i = 0; i < 3; i++) pthread_join(t[i], NULL);
    printf(\"barrier %d\\n\", arrived);
    (void)serial;
    return 0;
\}
";

// __builtin_{add,sub,mul}_overflow with mixed signedness and narrow
// results; signal.h's sets, strings.h, getrlimit, static_assert and a
// pthread barrier.
fn TestCOverflowSignals(ref t.T tt) {
    runCHeaders(ref tt, C_OVERFLOW_SIGNALS, "1 -2147483648
0 3
1 4294967295
0 2147483647
1 -2
0 -15
1 1
1 4294967295
0 127
1 -128
1 24464
1 -9223372036854775808
1 0
1 1
1
barrier 3
", 0);
}

const C_DIRS_PARSER = "#define _GNU_SOURCE
#include <stdio.h>
#include <string.h>
#include <errno.h>
#include <dirent.h>
#include <sys/stat.h>
#include <sys/socket.h>
#include <sys/uio.h>
#include <syslog.h>
#include <sys/auxv.h>

typedef int once_flag;
typedef void *handle_t;
typedef void *handle_t;
struct holder \{ once_flag once_flag; handle_t h; \};

static int kind(int v) \{
    int r = 0;
    switch (v) \{
    case 0:
        r += 1;
        __attribute__((fallthrough));
    case 1:
        r += 10;
        break;
    default:
        __attribute__((unused));
        r = -1;
    \}
    return r;
\}

int main(void) \{
    struct holder hd = \{7, 0\};
    printf(\"%d %d %d %d\\n\", hd.once_flag, kind(0), kind(1), kind(5));
    char dir[512];
    snprintf(dir, sizeof dir, \"%s.d\", \"@PATH@\");
    if (mkdir(dir, 0755) != 0) \{ printf(\"mkdir failed\\n\"); return 1; \}
    const char *names[] = \{\"b.txt\", \"a.txt\", \"c.txt\"\};
    for (int i = 0; i < 3; i++) \{
        char p[600];
        snprintf(p, sizeof p, \"%s/%s\", dir, names[i]);
        FILE *f = fopen(p, \"w\");
        fputs(\"x\", f);
        fclose(f);
    \}
    DIR *d = opendir(dir);
    if (!d) \{ printf(\"opendir failed\\n\"); return 1; \}
    char seen[3][16];
    int n = 0;
    struct dirent *e;
    while ((e = readdir(d)) != NULL) \{
        if (e->d_name[0] == '.') continue;
        if (n < 3) strcpy(seen[n], e->d_name);
        n++;
    \}
    closedir(d);
    /* readdir order is not fixed: sort before printing */
    for (int i = 0; i < n; i++)
        for (int j = i + 1; j < n; j++)
            if (strcmp(seen[j], seen[i]) < 0) \{ char t[16]; strcpy(t, seen[i]); strcpy(seen[i], seen[j]); strcpy(seen[j], t); \}
    printf(\"%d\", n);
    for (int i = 0; i < n; i++) printf(\" %s\", seen[i]);
    printf(\"\\n\");
    printf(\"%d\\n\", opendir(\"/no/such/dir\") == NULL && errno == ENOENT);
    syslog(LOG_INFO, \"dropped %d\", 1);
    printf(\"%d\\n\", getauxval(AT_PAGESZ) == 4096);
    printf(\"%d\\n\", program_invocation_name[0] != 0);
    return 0;
\}
";

// TestCDirsParser: dirent.h on std.io.fs, the socket, syslog and auxv
// stubs, libgen.h and pwd.h, a typedef name reused as a member, a repeated typedef and
// attribute statements.
fn TestCDirsParser(ref t.T tt) {
    runCHeaders(ref tt, C_DIRS_PARSER, "7 11 10 -1
3 a.txt b.txt c.txt
1
1
1
", 0);
    runCHeaders(ref tt, C_LIBGEN_PWD, "/usr/lib/x.so|x.so|/usr/lib
/usr/lib/|lib|/usr
x.so|x.so|.
/|/|/
a/b|b|a
/x|x|/
1
", 0);
}

const C_LIBGEN_PWD = "#include <stdio.h>
#include <string.h>
#include <libgen.h>
#include <pwd.h>
int main(void) \{
    const char *in[] = \{\"/usr/lib/x.so\", \"/usr/lib/\", \"x.so\", \"/\", \"a/b\", \"/x\"\};
    for (int i = 0; i < 6; i++) \{
        char a[64], b[64];
        strcpy(a, in[i]); strcpy(b, in[i]);
        char *bn = basename(a);
        char *dn = dirname(b);
        printf(\"%s|%s|%s\\n\", in[i], bn, dn);
    \}
    printf(\"%d\\n\", getpwuid(12345) == NULL);
    return 0;
\}
";

const C_RUNTIME_OFFSETOF = "#include <stdio.h>
#include <stddef.h>
#include <stdlib.h>
struct item \{ int a; double b; \};
struct set \{ int n; long pad; struct item items[]; \};
struct grid \{ char tag; int cells[4][5]; \};
static int sum(int n, const struct item arr[n], int m, int mat[][2]) \{
    int s = 0;
    for (int i = 0; i < n; i++) s += arr[i].a + mat[i][0];
    return s;
\}
int main(void) \{
    int k = 3;
    size_t sz = offsetof(struct set, items[k + 1]);
    printf(\"%zu %zu\\n\", sz, offsetof(struct set, items[2]));
    int i = 2, j = 3;
    printf(\"%zu %zu\\n\", offsetof(struct grid, cells[i][j]), offsetof(struct grid, cells[1][j]));
    struct set *s = malloc(offsetof(struct set, items[k]));
    s->n = k;
    for (int x = 0; x < k; x++) s->items[x].a = x + 1;
    int mat[3][2] = \{\{10, 0\}, \{20, 0\}, \{30, 0\}\};
    printf(\"%d\\n\", sum(k, s->items, 2, mat));
    free(s);
    return 0;
\}
";

const C_CANCEL_STATVFS = "#include <stdio.h>
#include <errno.h>
#include <pthread.h>
#include <sys/statvfs.h>
int main(void) \{
    int old = -1;
    printf(\"%d %d\\n\", pthread_setcanceltype(PTHREAD_CANCEL_ASYNCHRONOUS, &old), old);
    struct statvfs st;
    printf(\"%d %d\\n\", statvfs(\"/\", &st), errno == ENOSYS);
    return 0;
\}
";

// TestCRuntimeOffsetof: offsetof with indexes known only at run time, an
// array parameter whose size names an earlier parameter, and the
// pthread cancel, statvfs and utime stubs, and __auto_type. The first and
// last programs give gcc's output.
fn TestCRuntimeOffsetof(ref t.T tt) {
    runCHeaders(ref tt, C_RUNTIME_OFFSETOF, "80 48
56 36
66
", 0);
    runCHeaders(ref tt, C_CANCEL_STATVFS, "0 0
-1 1
", 0);
    runCHeaders(ref tt, C_AUTO_TYPE, "10 3 3.5 3 5 50 8 1099511627776
-1 1
", 0);
}

// TestCLocalLabels: GNU C of Linux's headers: __label__ in a statement
// expression whose value has the label (wait_event), beside gotos that need
// the state machine, __typeof_unqual__, __builtin_object_size and the ctype
// builtins. gcc's output, with __typeof__ of the value for __typeof_unqual__.
fn TestCLocalLabels(ref t.T tt) {
    runCHeaders(ref tt, C_LOCAL_LABELS, "4005
5006
101999 304 909
6 7 10 0 1 1 12
1 0 B
", 0);
}

// TestCCleanup: __attribute__((cleanup(f))) at each way out of a scope, and
// Linux's guard and scoped_guard. gcc's output, which is clang's too.
fn TestCCleanup(ref t.T tt) {
    runCHeaders(ref tt, C_CLEANUP, "bye 100
bye 2
= 1
bye 7
bye 100
bye 7
= 14
bye 8
bye 100
bye 50
= 50
body 0
bye 0
bye 10
body 2
bye 20
bye 30
lock a
bye 1000
held 1
unlock a
lock a
bye 1001
unlock a
lock a
two
held 1
unlock a
lock a
unlock a
held 0
bye 0
bye 1
lock b
in
inner 1
unlock b
bye 2
free 1
= 900
bye 0
bye 1
lock b
inner 1
unlock b
bye 2
free 1
= 900
bye 0
bye 1
lock b
unlock b
bye 2
free 1
= 200
lock a
lock b
unlock b
unlock a
= 120
lock a
unlock a
= 41
lock a
lock b
unlock b
unlock a
= 20
lock a
bye 3
unlock a
lock b
unlock b
= 30
lock a
bye 6
unlock a
lock b
unlock b
= 110
lock a
fell
unlock a
lock a
unlock a
0 0
", 0);
}

// TestCPragmaPack: struct layouts under #pragma pack, and with packed and
// aligned on a member. gcc's output, which is clang's too.
fn TestCPragmaPack(ref t.T tt) {
    runCHeaders(ref tt, C_PRAGMA_PACK, "24 24 8
p1 14 1 5 13 1
un 1 3
al1 5 1 1
p2 16 2 6 14 2
p4 40 4 12 16 4
12 10
holds 64 4 44 45 60
own 24 1 8 16
all 16 1 8 12
all4 12 1 9
big 32 16 outer 20 4 16
115d555555df9b57018877
115d555555ab99
11050000abaaaa2a55990000
2aaaaaab abcdef 2aaaaaab 55 2aaaaaab
0100000002000000000000000300000004000000050000000600000000000000
3 7 11 12 14
28
", 0);
}

const C_PRAGMA_PACK = "#include <stdio.h>
#include <string.h>
#include <stddef.h>
typedef unsigned char u8; typedef unsigned short u16; typedef unsigned u32; typedef unsigned long long u64;
struct natural \{ u8 a; u32 b; u64 c; u8 d; \};
#pragma pack(1)
struct p1 \{ u8 a; u32 b; u64 c; u8 d; \};
struct bits1 \{ u8 a; u32 x : 3; u32 y : 30; u32 z : 24; u16 w; \};
union un1 \{ u32 x : 3; u8 b; \};
union un1b \{ u32 x : 17; u8 b; \};
struct al1 \{ u8 a; u32 b __attribute__((aligned(8))); \};
#pragma pack(push, 2)
struct p2 \{ u8 a; u32 b; u64 c; u8 d; \};
#pragma pack(push)
#pragma pack(4)
struct p4 \{ u8 a; u64 c; u8 d; struct natural n; \};
#pragma pack(pop)
struct p2b \{ u8 a; u64 c; u8 d; \};
#pragma pack(pop)
struct p1b \{ u8 a; u64 c; u8 d; \};
#pragma pack()
struct natural2 \{ u8 a; u32 b; u64 c; u8 d; \};
struct holds \{ u8 k; struct p4 p; u8 l; struct p1 q; u32 m; \};
struct own \{ u8 a; u32 b __attribute__((packed)); u32 c; u16 d __attribute__((aligned(sizeof(long)))); \};
struct all \{ u8 a; u32 b; u32 c __attribute__((aligned(4))); u8 d; \} __attribute__((packed));
struct all4 \{ u8 a; u64 b; u8 d; \} __attribute__((packed, aligned(4)));
struct bitsp \{ u8 a; u32 x : 3; u32 y : 30; u32 z : 7; u8 q; \} __attribute__((packed));
struct bits \{ u8 a; u32 x : 3; u32 y : 30; u16 z : 7; u8 q; \};
struct big \{ char c; int v __attribute__((aligned)); \};
struct outer \{ u8 x; struct all4 y; u8 z; \};
#define O(s, m) (int)offsetof(struct s, m)
static void dump(const void *p, size_t n) \{ const u8 *b = p; for (size_t i = 0; i < n; i++) printf(\"%02x\", b[i]); printf(\"\\n\"); \}
int main(void) \{
    printf(\"%d %d %d\\n\", (int)sizeof(struct natural), (int)sizeof(struct natural2), O(natural2, c));
    printf(\"p1 %d %d %d %d %d\\n\", (int)sizeof(struct p1), O(p1, b), O(p1, c), O(p1, d), (int)_Alignof(struct p1));
    printf(\"un %d %d\\n\", (int)sizeof(union un1), (int)sizeof(union un1b));
    printf(\"al1 %d %d %d\\n\", (int)sizeof(struct al1), O(al1, b), (int)_Alignof(struct al1));
    printf(\"p2 %d %d %d %d %d\\n\", (int)sizeof(struct p2), O(p2, b), O(p2, c), O(p2, d), (int)_Alignof(struct p2));
    printf(\"p4 %d %d %d %d %d\\n\", (int)sizeof(struct p4), O(p4, c), O(p4, d), O(p4, n), (int)_Alignof(struct p4));
    printf(\"%d %d\\n\", (int)sizeof(struct p2b), (int)sizeof(struct p1b));
    printf(\"holds %d %d %d %d %d\\n\", (int)sizeof(struct holds), O(holds, p), O(holds, l), O(holds, q), O(holds, m));
    printf(\"own %d %d %d %d\\n\", (int)sizeof(struct own), O(own, b), O(own, c), O(own, d));
    printf(\"all %d %d %d %d\\n\", (int)sizeof(struct all), O(all, b), O(all, c), O(all, d));
    printf(\"all4 %d %d %d\\n\", (int)sizeof(struct all4), O(all4, b), O(all4, d));
    printf(\"big %d %d outer %d %d %d\\n\", (int)sizeof(struct big), O(big, v), (int)sizeof(struct outer), O(outer, y), O(outer, z));
    struct bits1 b1; memset(&b1, 0, sizeof b1); b1.a = 0x11; b1.x = 5; b1.y = 0x2aaaaaab; b1.z = 0xabcdef; b1.w = 0x7788; dump(&b1, sizeof b1);
    struct bitsp bp; memset(&bp, 0, sizeof bp); bp.a = 0x11; bp.x = 5; bp.y = 0x2aaaaaab; bp.z = 0x55; bp.q = 0x99; dump(&bp, sizeof bp);
    struct bits bn; memset(&bn, 0, sizeof bn); bn.a = 0x11; bn.x = 5; bn.y = 0x2aaaaaab; bn.z = 0x55; bn.q = 0x99; dump(&bn, sizeof bn);
    printf(\"%x %x %x %x %x\\n\", b1.y, b1.z, bp.y, bp.z, bn.y);
    static struct p4 s = \{ 1, 2, 3, \{ 4, 5, 6, 7 \} \}; dump(&s, sizeof s - 8);
    static struct holds h = \{ 1, \{ 2, 3, 4, \{ 5, 6, 7, 8 \} \}, 9, \{ 10, 11, 12, 13 \}, 14 \};
    struct holds g = h; printf(\"%d %d %d %d %d\\n\", (int)g.p.c, (int)g.p.n.c, g.q.b, (int)g.q.c, g.m);
    printf(\"%d\\n\", h.m + *(u8 *)&((char *)&h)[offsetof(struct holds, m)]);
    return 0;
\}
";

const C_CLEANUP = "#include <stdio.h>
#include <stdlib.h>
#define cleanup(f) __attribute__((__cleanup__(f)))
struct lock \{ int held; char name; \};
static void bye(int *p) \{ printf(\"bye %d\\n\", *p); \}
static void unlock(struct lock **l) \{ (*l)->held--; printf(\"unlock %c\\n\", (*l)->name); \}
static struct lock *lock(struct lock *l) \{ l->held++; printf(\"lock %c\\n\", l->name); return l; \}
static void free_ptr(void *p) \{ void **q = p; printf(\"free %d\\n\", *q != NULL); free(*q); \}
typedef struct lock *class_t;
static inline __attribute__((always_inline)) int is_locked(class_t *l) \{ return *l != NULL; \}
/* Linux's scoped_guard */
#define scoped_(label, l) \\
    for (class_t scope cleanup(unlock) = lock(l); is_locked(&scope) || !0; (\{ goto label; \})) \\
        if (0) \{ \\
label: \\
            break; \\
        \} else
#define guard(l) class_t guard_##l cleanup(unlock) = lock(&l)
static struct lock a = \{0, 'a'\}, b = \{0, 'b'\};
static int ret(int n) \{
    int x cleanup(bye) = n;
    cleanup(bye) int y = 100;
    if (n == 1) return x++;                 /* the value before the cleanups */
    \{ int z cleanup(bye) = 7; if (n == 2) return z + (x += 5); z++; \}
    x = 50;
    return x;
\}
static void loops(void) \{
    for (int i = 0; i < 5; i++) \{
        int t cleanup(bye) = i * 10;
        if (i == 1) continue;
        if (i == 3) break;
        printf(\"body %d\\n\", i);
    \}
    int n = 0;
    while (1) \{
        guard(a);
        switch (n++) \{
        case 0: \{ int s cleanup(bye) = 1000; break; \}
        case 1: \{ int s cleanup(bye) = 1001; continue; \}
        case 2: printf(\"two\\n\"); break;
        default: goto done;
        \}
        printf(\"held %d\\n\", a.held);
    \}
done:
    printf(\"held %d\\n\", a.held);
\}
static int jumps(int n) \{
    int tries = 0;
    char *m cleanup(free_ptr) = NULL;
again: ;
    int v cleanup(bye) = tries;
    if (tries++ < 2) goto again;
    m = malloc(4);
    \{
        guard(b);
        if (n > 1) goto out;
        if (n > 0) goto inner;
        printf(\"in\\n\");
inner:
        printf(\"inner %d\\n\", b.held);
    \}
    n = 9;
out:
    return n * 100 + b.held;
\}
static int scoped(int n) \{
    int r = 0;
    scoped_(l1, &a) \{
        r = a.held;
        if (n == 1) return r + 40;
        scoped_(l2, &b) r += b.held;
        if (n == 2) break;
        r += 10;
    \}
    return r * 10 + a.held + b.held;
\}
static int value(int n) \{
    int k = (\{ guard(a); int q cleanup(bye) = n; q = a.held + n; q; \});
    k += (\{ __label__ out; guard(b); int v = n; if (n > 3) goto out; v = 0; out: v; \});
    return k * 10 + a.held + b.held;
\}
static void empty(int n) \{
    guard(a);
    if (n) return;
    printf(\"fell\\n\");
\}
int main(void) \{
    printf(\"= %d\\n\", ret(1));
    printf(\"= %d\\n\", ret(2));
    printf(\"= %d\\n\", ret(3));
    loops();
    for (int i = 0; i < 3; i++) printf(\"= %d\\n\", jumps(i));
    for (int i = 0; i < 3; i++) printf(\"= %d\\n\", scoped(i));
    printf(\"= %d\\n\", value(2));
    printf(\"= %d\\n\", value(5));
    empty(0);
    empty(1);
    printf(\"%d %d\\n\", a.held, b.held);
    return 0;
\}
";

const C_LOCAL_LABELS = "#include <stdio.h>
#define WAIT(cond, max) (\{ \\
    __label__ out; \\
    long ret = 0; \\
    for (;;) \{ \\
        if (cond) break; \\
        if (ret == (max)) \{ ret = -1; goto out; \} \\
        ret++; \\
    \} \\
    ret += 100; \\
out: ret; \})
static int calls;
static int step(int n) \{ return ++calls >= n; \}
static int twice(void) \{
    calls = 0;
    int a = WAIT(step(3), 10);
    int b = 5;
    if (!a) return 7;
    b = WAIT(step(100), 4);
    WAIT(step(1), 1);
    return a * 1000 + b;
\}
/* a goto that needs the state machine around one */
static int back(int n) \{
    int k = 0;
again:
    calls = 0;
    k += WAIT(step(2), 9);
    if (--n) goto again;
    \{
        __label__ again;
        if (k > 500) goto again;
        k++;
again:  ;
    \}
    return k;
\}
struct s \{ const int c; char b[8]; \};
struct lock \{ int owner, turns; \};
struct limit \{ struct lock lock; int n; \};
/* a compound literal in a static local (DEFINE_RATELIMIT_STATE) */
static int limit(void) \{
    static struct limit l = \{ .lock = (struct lock)\{ .turns = 3 \}, .n = 5 \};
    return ++l.lock.turns * 1000 + l.n++;
\}
int main(void) \{
    printf(\"%d\\n\", limit());
    printf(\"%d\\n\", limit());
    const int x = 4;
    __typeof_unqual__(x) y = x;
    typeof_unqual(const long) z = 6;
    struct s v = \{1, \"ab7\"\};
    __typeof_unqual__(v.c) w = v.c;
    y += 2; z++; w += 9;
    int side = 0;
    unsigned long most = __builtin_object_size((side++, &v), 0), least = __builtin_object_size(&v, 2);
    printf(\"%d %d %d\\n\", twice(), back(3), back(9));
    printf(\"%d %ld %d %d %d %d %d\\n\", y, z, w, side, most >= sizeof v, least <= sizeof v,
           (int)sizeof(__typeof_unqual__(int[3])));
    printf(\"%d %d %c\\n\", !!__builtin_isdigit(v.b[2]), !!__builtin_isdigit(v.b[0]), __builtin_toupper(v.b[1]));
    return 0;
\}
";

const C_AUTO_TYPE = "#include <stdio.h>
#include <errno.h>
#include <utime.h>
#define SWAP(a, b) do \{ __auto_type _t = (a); (a) = (b); (b) = _t; \} while (0)
struct pt \{ int x, y; \};
int main(void) \{
    int a = 3, b = 9;
    SWAP(a, b);
    const double d = 2.5;
    __auto_type e = d;
    e += 1.0;
    int arr[4] = \{1, 2, 3, 4\};
    __auto_type p = arr;
    p += 2;
    struct pt q = \{5, 6\};
    __auto_type r = q;
    r.x = 50;
    __auto_type big = 1ul << 40;
    for (__auto_type i = 0; i < 2; i++) a += i;
    printf(\"%d %d %.1f %d %d %d %d %lu\\n\", a, b, e, *p, q.x, r.x, (int)sizeof(big), big);
    int u = utime(\"/nonexistent\", NULL);
    printf(\"%d %d\\n\", u, errno != 0);
    return 0;
\}
";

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

const C_VECTOR_TYPES = "#include <stdio.h>
typedef float __attribute__((vector_size(16))) v4f;
typedef long long __attribute__((vector_size(16))) v2i;
typedef float __attribute__((vector_size(16))) v4f_again;
struct holder \{ char c; v4f v; \};
static v4f make(float a) \{ v4f r = \{a, a + 1, a + 2, a + 3\}; return r; \}
static float sum(v4f v) \{ return v[0] + v[1] + v[2] + v[3]; \}
int main(void) \{
    v4f a = \{1.5f\};
    v4f b = make(2.0f);
    b[3] = 10.0f;
    v2i c = \{7, -8\};
    v4f_again d = b;
    const v4f e = b;
    struct holder h;
    h.v = a;
    printf(\"%d %d %d\\n\", (int)sizeof(v4f), (int)_Alignof(v4f), (int)sizeof(struct holder));
    printf(\"%.1f %.1f %.1f %.1f\\n\", a[0], a[1], b[2], sum(b));
    printf(\"%lld %lld %.1f %.1f %.1f\\n\", c[0], c[1], d[3], e[1], h.v[0]);
    return 0;
\}
";

// TestCVectorTypes: GCC vector_size types are a struct of one array: their
// size and alignment, brace initialisers and subscripts. The output is gcc's.
fn TestCVectorTypes(ref t.T tt) {
    runCHeaders(ref tt, C_VECTOR_TYPES, "16 16 32
1.5 0.0 4.0 19.0
7 -8 10.0 3.0 1.5
", 0);
}

const C_SSE_HEADERS = "#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include <math.h>
#include <smmintrin.h>
#include <nmmintrin.h>

static void p4(const char *n, __m128 v) \{ float f[4]; _mm_storeu_ps(f, v); printf(\"%s %g %g %g %g\\n\", n, f[0], f[1], f[2], f[3]); \}
static void pi(const char *n, __m128i v) \{ uint32_t u[4]; _mm_storeu_si128((__m128i *)u, v); printf(\"%s %08x %08x %08x %08x\\n\", n, u[0], u[1], u[2], u[3]); \}
static void pd(const char *n, __m128d v) \{ double d[2]; _mm_storeu_pd(d, v); printf(\"%s %g %g\\n\", n, d[0], d[1]); \}

int main(void) \{
    float fa[4] = \{1.5f, -2.25f, 3.0f, NAN\}, fb[4] = \{0.5f, 4.0f, -1.0f, 2.0f\};
    __m128 a = _mm_loadu_ps(fa), b = _mm_loadu_ps(fb);
    p4(\"add\", _mm_add_ps(a, b));
    p4(\"mul\", _mm_mul_ps(a, b));
    p4(\"min\", _mm_min_ps(a, b));
    p4(\"max\", _mm_max_ps(a, b));
    p4(\"shuf\", _mm_shuffle_ps(a, b, _MM_SHUFFLE(0, 1, 2, 3)));
    p4(\"unlo\", _mm_unpacklo_ps(a, b));
    p4(\"unhi\", _mm_unpackhi_ps(a, b));
    p4(\"sets\", _mm_set_ps(4, 3, 2, 1));
    p4(\"addss\", _mm_add_ss(a, b));
    printf(\"mask %d %d\\n\", _mm_movemask_ps(_mm_cmplt_ps(a, b)), _mm_movemask_ps(a));
    float halves[6] = \{2.5f, 3.5f, -2.5f, 1e10f, -0.5f, 2147483647.0f\};
    for (int i = 0; i < 6; i++) \{
        __m128 h = _mm_load_ss(&halves[i]);
        printf(\"cvt %d %d %lld %lld\\n\", _mm_cvtss_si32(h), _mm_cvttss_si32(h), _mm_cvtss_si64(h), _mm_cvttss_si64(h));
    \}
    double dd = -3.5, de = 7.25;
    __m128d d1 = _mm_load_sd(&dd);
    printf(\"cvtsd %d %lld %d\\n\", _mm_cvtsd_si32(d1), _mm_cvtsd_si64(d1), _mm_cvttsd_si32(d1));
    pd(\"pd\", _mm_add_pd(_mm_set_pd(de, dd), _mm_set1_pd(1.0)));
    float r = 2.5f, out;
    __m128 m = _mm_load_ss(&r);
    __m128d md = _mm_load_sd(&dd);
    double dout;
#define ROUND(mode) \\
    _mm_store_ss(&out, _mm_round_ss(m, m, (mode) | _MM_FROUND_NO_EXC)); \\
    _mm_store_sd(&dout, _mm_round_sd(md, md, (mode) | _MM_FROUND_NO_EXC)); \\
    printf(\"round %d %g %g\\n\", (mode), out, dout);
    ROUND(0) ROUND(1) ROUND(2) ROUND(3) ROUND(4)
    uint32_t ia[4] = \{0x80000001u, 2, 0xffffffffu, 7\}, ib[4] = \{3, 0xfffffffeu, 1, 0x10000u\};
    __m128i x = _mm_loadu_si128((const __m128i *)ia), y = _mm_loadu_si128((const __m128i *)ib);
    pi(\"add32\", _mm_add_epi32(x, y));
    pi(\"add64\", _mm_add_epi64(x, y));
    pi(\"sub32\", _mm_sub_epi32(x, y));
    pi(\"xor\", _mm_xor_si128(x, y));
    pi(\"andn\", _mm_andnot_si128(x, y));
    pi(\"mulu\", _mm_mul_epu32(x, y));
    pi(\"mullo\", _mm_mullo_epi32(x, y));
    pi(\"shuf\", _mm_shuffle_epi32(x, _MM_SHUFFLE(2, 3, 0, 1)));
    pi(\"sll64\", _mm_slli_epi64(x, 5));
    pi(\"srl64\", _mm_srli_epi64(x, 33));
    pi(\"sra32\", _mm_srai_epi32(x, 4));
    pi(\"srl32\", _mm_srli_epi32(x, 31));
    pi(\"slsi\", _mm_slli_si128(x, 3));
    pi(\"srsi\", _mm_srli_si128(x, 5));
    pi(\"cmpgt\", _mm_cmpgt_epi32(x, y));
    pi(\"cmpeq8\", _mm_cmpeq_epi8(x, x));
    pi(\"min32\", _mm_min_epi32(x, y));
    pi(\"maxu32\", _mm_max_epu32(x, y));
    pi(\"unlo32\", _mm_unpacklo_epi32(x, y));
    pi(\"unhi16\", _mm_unpackhi_epi16(x, y));
    pi(\"set\", _mm_set_epi64x(0x1122334455667788ll, -2));
    pi(\"set1\", _mm_set1_epi32(-5));
    pi(\"pshufb\", _mm_shuffle_epi8(x, _mm_set_epi32(0x80808080, 0x0f0e0d0c, 0x03020100, 0x07060504)));
    pi(\"abs\", _mm_abs_epi32(x));
    pi(\"cvtps\", _mm_cvtps_epi32(_mm_setr_ps(1.5f, 2.5f, -1.5f, 1e10f)));
    p4(\"cvtepi\", _mm_cvtepi32_ps(x));
    printf(\"ext %d %d %d %08x\\n\", _mm_extract_epi32(x, 2), _mm_extract_epi16(x, 1), _mm_movemask_epi8(x), _mm_cvtsi128_si32(y));
    printf(\"popc %d %lld crc %08x %08x\\n\", _mm_popcnt_u32(0xf0f0f001u), _mm_popcnt_u64(~0ull), _mm_crc32_u32(0xffffffffu, 0x12345678u), (unsigned)_mm_crc32_u64(0, 0x1122334455667788ull));
    printf(\"testz %d %d\\n\", _mm_testz_si128(x, _mm_setzero_si128()), _mm_testz_si128(x, y));
    unsigned int csr = _mm_getcsr();
    _mm_setcsr(csr | _MM_FLUSH_ZERO_MASK);
    printf(\"csr %x %x\\n\", csr & ~_MM_EXCEPT_MASK, _mm_getcsr() & _MM_FLUSH_ZERO_MASK);
    _mm_setcsr(csr);
    void *p = _mm_malloc(100, 64);
    printf(\"malloc %d\\n\", ((uintptr_t)p & 63) == 0);
    _mm_free(p);
    _mm_mfence();
    _mm_prefetch((const char *)fa, _MM_HINT_T0);
    return 0;
\}
";

// C_XMM_ONLY: xmmintrin.h gives __m128i, as GCC's does; __asm __volatile
// is dropped; limits.h has NAME_MAX; the streaming loads and stores are
// plain ones.
const C_XMM_ONLY = "#include <xmmintrin.h>
#include <smmintrin.h>
#include <limits.h>
#include <stdio.h>
int main(void) \{
    __m128i v = _mm_set_epi32(0, 0, 0, 3);
    __asm __volatile (\"\" ::: \"memory\");
    __m128i w;
    _mm_stream_si128(&w, v);
    __m128i z = _mm_stream_load_si128(&w);
    int s;
    _mm_stream_si32(&s, 5);
    printf(\"%d %d %d %d\\n\", _mm_cvtsi128_si32(v), NAME_MAX, _mm_cvtsi128_si32(z), s);
    return 0;
\}
";

// TestCSseHeaders: the portable SSE to SSE4.2 headers (xmmintrin.h to
// nmmintrin.h) in plain C. The output is that of gcc -msse4.2 on real SSE;
// the MXCSR exception flags are masked, as the portable MXCSR does not set them.
fn TestCSseHeaders(ref t.T tt) {
    runCHeaders(ref tt, C_SSE_HEADERS, "add 2 1.75 2 nan
mul 0.75 -9 -3 nan
min 0.5 -2.25 -1 2
max 1.5 4 3 2
shuf nan 3 4 0.5
unlo 1.5 0.5 -2.25 4
unhi 3 -1 nan 2
sets 1 2 3 4
addss 2 -2.25 3 nan
mask 2 2
cvt 2 2 2 2
cvt 4 3 4 3
cvt -2 -2 -2 -2
cvt -2147483648 -2147483648 10000000000 10000000000
cvt 0 0 0 0
cvt -2147483648 -2147483648 2147483648 2147483648
cvtsd -4 -4 -3
pd -2.5 8.25
round 0 2 -4
round 1 2 -4
round 2 3 -3
round 3 2 -3
round 4 2 -4
add32 80000004 00000000 00000000 00010007
add64 80000004 00000000 00000000 00010008
sub32 7ffffffe 00000004 fffffffe ffff0007
xor 80000002 fffffffc fffffffe 00010007
andn 00000002 fffffffc 00000000 00010000
mulu 80000003 00000001 ffffffff 00000000
mullo 80000003 fffffffc ffffffff 00070000
shuf 00000002 80000001 00000007 ffffffff
sll64 00000020 00000050 ffffffe0 000000ff
srl64 00000001 00000000 00000003 00000000
sra32 f8000000 00000000 ffffffff 00000000
srl32 00000001 00000000 00000001 00000000
slsi 01000000 02800000 ff000000 07ffffff
srsi ff000000 07ffffff 00000000 00000000
cmpgt 00000000 ffffffff 00000000 00000000
cmpeq8 ffffffff ffffffff ffffffff ffffffff
min32 80000001 fffffffe ffffffff 00000007
maxu32 80000001 fffffffe ffffffff 00010000
unlo32 80000001 00000003 00000002 fffffffe
unhi16 0001ffff 0000ffff 00000007 00010000
set fffffffe ffffffff 55667788 11223344
set1 fffffffb fffffffb fffffffb fffffffb
pshufb 00000002 80000001 00000007 00000000
abs 7fffffff 00000002 00000001 00000007
cvtps 00000002 00000002 fffffffe 80000000
cvtepi -2.14748e+09 2 -1 7
ext -1 32768 3848 00000003
popc 13 64 crc 4dece20c 2371e39c
testz 1 0
csr 1f80 8000
malloc 1
", 0);
    runCHeaders(ref tt, C_XMM_ONLY, "3 255 3 5\n", 0);
}

const C_REGEX = "#include <regex.h>
#include <stdio.h>
#include <string.h>

static void t(const char *pat, int cf, const char *s) \{
    regex_t re;
    regmatch_t m[3] = \{\{7, 7\}, \{7, 7\}, \{7, 7\}\};
    int rc = regcomp(&re, pat, cf);
    if (rc != 0) \{
        char buf[64];
        regerror(rc, &re, buf, sizeof buf);
        printf(\"%s: comp %d %s\\n\", pat, rc, buf);
        return;
    \}
    rc = regexec(&re, s, 3, m, 0);
    if (rc == REG_NOMATCH) printf(\"%s ~ %s: no (nsub %d)\\n\", pat, s, (int)re.re_nsub);
    else printf(\"%s ~ %s: %d-%d %d-%d %d-%d\\n\", pat, s, m[0].rm_so, m[0].rm_eo, m[1].rm_so, m[1].rm_eo,
                (int)re.re_nsub > 1 ? m[2].rm_so : -9, (int)re.re_nsub > 1 ? m[2].rm_eo : -9);
    regfree(&re);
\}

int main(void) \{
    t(\"^1\\\\.[0-9]+\", REG_EXTENDED | REG_NOSUB, \"1.25 x\");
    t(\"^1\\\\.[0-9]+\", REG_EXTENDED | REG_NOSUB, \"2.0\");
    t(\"([a-z]+)-([0-9]+)\", REG_EXTENDED, \"xx abc-123 yy\");
    t(\"a\\\\(b*\\\\)c\", 0, \"zabbbc\");
    t(\"a(b)c\", 0, \"a(b)c\");
    t(\"[]x]+\", REG_EXTENDED, \"q]x]z\");
    t(\"[\\\\.]\", REG_EXTENDED, \"ab\\\\c\");
    t(\"[[:digit:]]+\", REG_EXTENDED, \"ab42\");
    t(\"HELLO\", REG_EXTENDED | REG_ICASE, \"say hello\");
    t(\"^b\", REG_EXTENDED | REG_NEWLINE, \"a\\nb\");
    t(\"^b\", REG_EXTENDED, \"a\\nb\");
    t(\"a.b\", REG_EXTENDED, \"a\\nb\");
    t(\"*a\", 0, \"x*a\");
    t(\"a\\\\\{2\\\\\}\", 0, \"caaa\");
    t(\"x$y\", 0, \"x$y\");
    return 0;
\}
";

// TestCRegex: regex.h on std.text.regex, ERE and BRE, bracket expressions,
// REG_ICASE, REG_NEWLINE and REG_NOSUB. The output is glibc's.
fn TestCRegex(ref t.T tt) {
    runCHeaders(ref tt, C_REGEX, "^1\\.[0-9]+ ~ 1.25 x: 7-7 7-7 -9--9
^1\\.[0-9]+ ~ 2.0: no (nsub 0)
([a-z]+)-([0-9]+) ~ xx abc-123 yy: 3-10 3-6 7-10
a\\(b*\\)c ~ zabbbc: 1-6 2-5 -9--9
a(b)c ~ a(b)c: 0-5 -1--1 -9--9
[]x]+ ~ q]x]z: 1-4 -1--1 -9--9
[\\.] ~ ab\\c: 2-3 -1--1 -9--9
[[:digit:]]+ ~ ab42: 2-4 -1--1 -9--9
HELLO ~ say hello: 4-9 -1--1 -9--9
^b ~ a
b: 2-3 -1--1 -9--9
^b ~ a
b: no (nsub 0)
a.b ~ a
b: 0-3 -1--1 -9--9
*a ~ x*a: 1-3 -1--1 -9--9
a\\\{2\\\} ~ caaa: 1-3 -1--1 -9--9
x$y ~ x$y: 0-3 -1--1 -9--9
", 0);
}

const C_ELF = "#include <sys/auxv.h>
#include <elf.h>
#include <sys/inotify.h>
#include <errno.h>
#include <stdio.h>
#include <string.h>

int main(void) \{
    Elf64_Ehdr h;
    memset(&h, 0, sizeof h);
    memcpy(h.e_ident, ELFMAG, SELFMAG);
    h.e_ident[EI_CLASS] = ELFCLASS64;
    h.e_machine = EM_X86_64;
    printf(\"%d %d %d %d %d\\n\", (int)sizeof(Elf64_Ehdr), (int)sizeof(Elf64_Phdr), (int)sizeof(Elf64_Shdr),
           (int)sizeof(Elf64_Sym), (int)sizeof(Elf32_Ehdr));
    printf(\"%d %d %d\\n\", h.e_ident[1], h.e_ident[EI_CLASS], h.e_machine);
    printf(\"%d %d\\n\", AT_HWCAP, (int)sizeof(struct inotify_event));
    printf(\"%x %x\\n\", IN_CLOSE_WRITE | IN_MOVE, IN_ONLYDIR);
    return 0;
\}
";

const C_INOTIFY = "#include <sys/inotify.h>
#include <errno.h>
#include <stdio.h>
int main(void) \{
    int fd = inotify_init1(IN_NONBLOCK);
    printf(\"%d %d\\n\", fd, errno == ENOSYS);
    return 0;
\}
";

const C_INTTYPES = "#include <inttypes.h>
#include <stdio.h>
int main(void)\{int8_t a=-5; uint64_t b=1ull<<40; int_fast16_t c=-300; printf(\"%\" PRIi8 \" %\" PRIu64 \" %\" PRIdFAST16 \" %\" PRIxMAX \" %\" PRIXLEAST32 \" %\" PRIo16 \"\\n\", a, b, c, (intmax_t)255, (uint_least32_t)0xabc, (uint16_t)8); return 0;\}
";

// TestCElfInotify: elf.h's types have glibc's sizes; inotify_init1 fails
// with ENOSYS; inttypes.h has every PRI format. The outputs are gcc's.
fn TestCElfInotify(ref t.T tt) {
    runCHeaders(ref tt, C_ELF, "64 56 64 24 52
69 2 62
16 16
c8 1000000
", 0);
    runCHeaders(ref tt, C_INOTIFY, "-1 1
", 0);
    runCHeaders(ref tt, C_INTTYPES, "-5 1099511627776 -300 ff ABC 10
", 0);
}

const C_LIBC_EXTRAS = "#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <math.h>
#include <unistd.h>
#include <fcntl.h>
#include <sys/types.h>
#include <sys/sysmacros.h>

static void bye(void) \{ printf(\"atexit ran\\n\"); \}

static int cmp_r(const void *a, const void *b, void *arg) \{
    int d = *(const int *)a - *(const int *)b;
    return *(int *)arg ? -d : d;
\}
static int cmp(const void *a, const void *b) \{ return *(const int *)a - *(const int *)b; \}

static int counter_once(void) \{ return 41; \}
static int counter(void) \{
    static int once = 0;   /* a static local named like a function */
    once++;
    return counter_once() + once;
\}

int main(void) \{
    atexit(bye);
    void *p = 0;
    int rc = posix_memalign(&p, 64, 100);
    printf(\"memalign %d %d\\n\", rc, (int)((uintptr_t)p % 64));
    memset(p, 7, 100);
    p = realloc(p, 200);
    printf(\"realloc %d\\n\", ((unsigned char *)p)[99]);
    free(p);
    printf(\"einval %d\\n\", posix_memalign(&p, 24, 8));

    setenv(\"MC_T\", \"one\", 1);
    setenv(\"MC_T\", \"two\", 0);
    printf(\"env %s\\n\", getenv(\"MC_T\"));
    unsetenv(\"MC_T\");
    printf(\"unset %d\\n\", getenv(\"MC_T\") == 0);

    char *ms = 0;
    size_t msn = 0;
    FILE *m = open_memstream(&ms, &msn);
    fprintf(m, \"hello %d\", 42);
    fflush(m);
    printf(\"memstream [%s] %d\\n\", ms, (int)msn);
    fprintf(m, \" more\");
    fclose(m);
    printf(\"memstream [%s] %d\\n\", ms, (int)msn);
    free(ms);

    int a, n;
    unsigned u;
    long l;
    double d;
    float f;
    char w[16], set[16], c2[3] = \{0\};
    int got = sscanf(\"  -12 0x1f 99999999999 3.5e2 2.25 word abc123 XY\", \"%d %x %ld %lf %f %15s %15[a-c]%*d %2c%n\",
                     &a, &u, &l, &d, &f, w, set, c2, &n);
    printf(\"sscanf %d: %d %u %ld %g %g %s %s %s %d\\n\", got, a, u, l, d, f, w, set, c2, n);
    printf(\"sscanf2 %d %d\\n\", sscanf(\"\", \"%d\", &a), sscanf(\"x\", \"%d\", &a));
    int ma, mi;
    printf(\"sscanf3 %d\", sscanf(\"1.25-rc\", \"%d.%d\", &ma, &mi));
    printf(\" %d %d\\n\", ma, mi);

    char tmpl[] = \"@PATH@.XXXXXX\";
    int fd = mkstemp(tmpl);
    printf(\"mkstemp %d %d\\n\", fd >= 0, strlen(tmpl) == sizeof tmpl - 1 && strcmp(tmpl + strlen(tmpl) - 6, \"XXXXXX\") != 0);
    char *rp = realpath(tmpl, 0);
    printf(\"realpath %d\\n\", rp != 0 && rp[0] == '/');
    free(rp);
    FILE *wf = fopen(tmpl, \"w\");
    fputs(\"line one\\nline two\\n3 4\\n\", wf);
    fclose(wf);
    FILE *rf = fopen(tmpl, \"r\");
    char buf[64];
    printf(\"fgets [%s]\", fgets(buf, sizeof buf, rf));
    char *line = 0;
    size_t cap = 0;
    ssize_t k = getline(&line, &cap, rf);
    printf(\"getline %d [%s]\", (int)k, line);
    int x, y;
    int fs = fscanf(rf, \"%d %d\", &x, &y);
    printf(\"fscanf %d %d %d\\n\", fs, x, y);
    rewind(rf);
    printf(\"rewind %c\\n\", fgetc(rf));
    fclose(rf);
    free(line);
    if (fd >= 0) close(fd);
    int r1 = remove(tmpl);
    int r2 = remove(tmpl);
    printf(\"remove %d %d\\n\", r1, r2);

    char s1[] = \"a,b,,c\";
    char *save, *t;
    for (t = strtok_r(s1, \",\", &save); t; t = strtok_r(0, \",\", &save)) printf(\"[%s]\", t);
    char s2[] = \"a,b,,c\";
    char *sp = s2;
    while ((t = strsep(&sp, \",\"))) printf(\"<%s>\", t);
    printf(\"\\n\");
    char *nd = strndup(\"abcdef\", 3);
    char cat[16];
    char *e = stpcpy(cat, \"ab\");
    stpcpy(e, \"cd\");
    printf(\"%s %s %s %s %d\\n\", nd, strpbrk(\"hello\", \"ol\"), cat, (char *)memmem(\"xxabcxx\", 7, \"bc\", 2), strcasecmp(\"ABC\", \"abd\") < 0);
    free(nd);

    int arr[] = \{5, 1, 4, 2, 3\};
    int desc = 1;
    qsort_r(arr, 5, sizeof(int), cmp_r, &desc);
    printf(\"qsort_r %d %d %d %d %d\\n\", arr[0], arr[1], arr[2], arr[3], arr[4]);
    int sorted[] = \{1, 3, 5, 7, 9\}, key = 7;
    int *hit = bsearch(&key, sorted, 5, sizeof(int), cmp);
    printf(\"bsearch %d\\n\", hit ? (int)(hit - sorted) : -1);

    printf(\"lrintf %ld %g %ld\\n\", lrintf(2.5f), rintf(3.5f), lrintf(-1.5f));
    char *as = 0;
    int an = asprintf(&as, \"%s-%04d\", \"id\", 7);
    printf(\"asprintf %d %s\\n\", an, as);
    free(as);
    dev_t dv = makedev(226, 128);
    printf(\"dev %u %u\\n\", major(dv), minor(dv));
    int c1 = counter();
    int c2b = counter();
    printf(\"static %d %d\\n\", c1, c2b);
    return 0;
\}
";

// TestCLibcExtras: posix_memalign, atexit, setenv, open_memstream, the
// scanf family, mkstemp, fgets, getline, the string.h and stdlib.h
// extensions, the float math functions, a ternary with i++ in it, and a
// static local named like a function. The output is glibc's.
fn TestCLibcExtras(ref t.T tt) {
    runCHeaders(ref tt, C_LIBC_EXTRAS, "memalign 0 0
realloc 7
einval 22
env one
unset 1
memstream [hello 42] 8
memstream [hello 42 more] 13
sscanf 8: -12 31 99999999999 350 2.25 word abc XY 48
sscanf2 -1 0
sscanf3 2 1 25
mkstemp 1 1
realpath 1
fgets [line one
]getline 9 [line two
]fscanf 2 3 4
rewind l
remove 0 -1
[a][b][c]<a><b><><c>
abc llo abcd bcxx 1
qsort_r 5 4 3 2 1
bsearch 3
lrintf 2 4 -2
asprintf 7 id-0007
dev 226 128
static 42 43
atexit ran
", 0);
}

const C_STREAMS = "#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>

static void show(const char *what, FILE *f) \{
    char buf[64];
    size_t n = fread(buf, 1, sizeof buf - 1, f);
    buf[n] = 0;
    printf(\"%s %zu [%s] at %ld eof %d err %d\\n\", what, n, buf, ftell(f), feof(f) != 0, ferror(f) != 0);
\}

int main(void)
\{
    char name[] = \"/tmp/mcstreamXXXXXX\";
    int fd = mkstemp(name);
    FILE *f = fdopen(fd, \"w+\");
    fputs(\"hello world\", f);
    rewind(f);
    show(\"w+\", f);
    fseek(f, 0, SEEK_CUR);
    fputs(\"!\", f);
    fseek(f, -6, SEEK_END);
    show(\"end\", f);
    printf(\"close %d\\n\", fclose(f));

    f = fopen(name, \"r+\");
    printf(\"getc %c\", fgetc(f));
    int c = fgetc(f);
    printf(\"%c at %ld\\n\", c, ftell(f));
    fseek(f, 0, SEEK_SET);
    fputs(\"HELLO\", f);
    fseek(f, 1, SEEK_CUR);
    show(\"r+\", f);
    clearerr(f);
    printf(\"clear %d\\n\", feof(f));
    fclose(f);

    f = fopen(name, \"a+\");
    show(\"a+\", f);
    fseek(f, 0, SEEK_SET);
    fputs(\" more\", f);
    printf(\"at %ld\\n\", ftell(f));
    fflush(f);
    FILE *g = fopen(name, \"r\");
    show(\"flushed\", g);
    int put = fputc('x', g);
    printf(\"put %d err %d\", put, ferror(g) != 0);
    clearerr(g);
    printf(\" %d\\n\", ferror(g));
    fclose(g);
    fclose(f);

    errno = 0;
    f = fopen(name, \"wx\");
    printf(\"wx %d %d\\n\", f != 0, errno == EEXIST);
    f = fopen(\"/nosuch/file\", \"r\");
    printf(\"none %d %d\\n\", f != 0, errno == ENOENT);

    /* more than a buffer, and a scan over the buffer's end */
    f = fopen(name, \"w+\");
    long sum = 0, got = 0;
    int v, n = 0;
    for (int i = 0; i < 20000; i++) \{ fprintf(f, \"%d \", i * 7); sum += i * 7; \}
    fseek(f, 0, SEEK_SET);
    while (fscanf(f, \"%d\", &v) == 1) \{ got += v; n++; \}
    printf(\"scan %d %d eof %d\\n\", n, got == sum, feof(f) != 0);
    long size = ftell(f);
    char *all = malloc(size);
    rewind(f);
    fgetc(f);
    size_t r = fread(all, 1, size, f);
    printf(\"all %d %d\\n\", (long)r == size - 1, all[size - 3] == '3' && all[size - 2] == ' ');
    free(all);
    fclose(f);
    remove(name);
    return 0;
\}
";

// TestCStreams: streams that read and write (w+, r+, a+), wx, clearerr, and
// more than a buffer. The output is glibc's.
fn TestCStreams(ref t.T tt) { runCHeaders(ref tt, C_STREAMS, "w+ 11 [hello world] at 11 eof 1 err 0
end 6 [world!] at 12 eof 1 err 0
close 0
getc he at 2
r+ 6 [world!] at 12 eof 1 err 0
clear 0
a+ 12 [HELLO world!] at 12 eof 1 err 0
at 17
flushed 17 [HELLO world! more] at 17 eof 1 err 0
put -1 err 1 0
wx 0 1
none 0 1
scan 20000 1 eof 1
all 1 1
", 0); }

const C_ZLIB = "#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <zlib.h>

static unsigned seed = 12345;
static unsigned rnd(void) \{ seed = seed * 1103515245u + 12345u; return seed >> 16; \}

/* Mesa's util/compress.c pattern. */
static size_t mesa_compress(const unsigned char *in, size_t n, unsigned char *out, size_t cap)
\{
    z_stream strm;
    strm.zalloc = Z_NULL;
    strm.zfree = Z_NULL;
    strm.opaque = Z_NULL;
    strm.next_in = (Bytef *)in;
    strm.avail_in = n;
    strm.next_out = out;
    strm.avail_out = cap;
    int ret = deflateInit(&strm, Z_BEST_COMPRESSION);
    if (ret != Z_OK) \{ deflateEnd(&strm); return 0; \}
    int flush = Z_FINISH;
    ret = deflate(&strm, flush);
    if (ret != Z_STREAM_END) \{ deflateEnd(&strm); return 0; \}
    size_t r = strm.total_out;
    deflateEnd(&strm);
    return r;
\}

static int mesa_decompress(const unsigned char *in, size_t n, unsigned char *out, size_t outn)
\{
    z_stream strm;
    strm.zalloc = Z_NULL;
    strm.zfree = Z_NULL;
    strm.opaque = Z_NULL;
    strm.next_in = (Bytef *)in;
    strm.avail_in = n;
    strm.next_out = out;
    strm.avail_out = outn;
    int ret = inflateInit(&strm);
    if (ret != Z_OK) return 0;
    ret = inflate(&strm, Z_NO_FLUSH);
    int ok = ret == Z_STREAM_END && strm.avail_out == 0 && strm.total_out == outn;
    inflateEnd(&strm);
    return ok;
\}

int main(void)
\{
    /* checksums */
    const char *s = \"The quick brown fox jumps over the lazy dog\";
    unsigned long c = crc32(0, (const Bytef *)s, strlen(s));
    unsigned long a = adler32(1, (const Bytef *)s, strlen(s));
    unsigned long c2 = crc32(crc32(0, (const Bytef *)s, 10), (const Bytef *)s + 10, strlen(s) - 10);
    printf(\"crc %08lx adler %08lx split %08lx null %lu %lu\\n\", c, a, c2, crc32(0, Z_NULL, 0), adler32(0, Z_NULL, 0));
    printf(\"mesa crc %08lx\\n\", ~crc32(0, (const Bytef *)s, strlen(s)) & 0xffffffffUL);

    /* Mesa round trips, text and random, within Mesa's bound */
    for (int k = 0; k < 2; k++) \{
        size_t n = 100000;
        unsigned char *in = malloc(n);
        for (size_t i = 0; i < n; i++) in[i] = k == 0 ? \"abcabcabd\"[i % 9] : (unsigned char)rnd();
        size_t bound = n + 6 + 5 * ((n + 16383) / 16384);
        unsigned char *z = malloc(bound);
        size_t zn = mesa_compress(in, n, z, bound);
        unsigned char *back = malloc(n);
        int ok = zn > 0 && mesa_decompress(z, zn, back, n) && memcmp(in, back, n) == 0;
        printf(\"round %d ok %d small %d\\n\", k, ok, k == 0 ? zn < 2000 : zn <= bound);
        free(in); free(z); free(back);
    \}

    /* compress2/uncompress, and a buffer too small */
    unsigned char buf[256], out[256];
    uLongf bl = sizeof buf;
    int r = compress2(buf, &bl, (const Bytef *)s, strlen(s) + 1, 6);
    uLongf ol = sizeof out;
    int r2 = uncompress(out, &ol, buf, bl);
    printf(\"compress2 %d uncompress %d %lu %s\\n\", r, r2, ol, out);
    uLongf tiny = 4;
    printf(\"small dst %d\\n\", uncompress(out, &tiny, buf, bl));
    buf[bl / 2] ^= 0x55; buf[bl / 2 + 1] ^= 0x55;
    ol = sizeof out;
    printf(\"bad data %d\\n\", uncompress(out, &ol, buf, bl) < 0);
    printf(\"bound ok %d\\n\", compressBound(1000) >= 1000 + 6 + 5);

    /* streaming inflate in small pieces */
    bl = sizeof buf;
    compress2(buf, &bl, (const Bytef *)s, strlen(s) + 1, 9);
    z_stream st;
    memset(&st, 0, sizeof st);
    inflateInit(&st);
    unsigned char o2[256];
    st.next_out = o2;
    st.avail_out = 8;
    int ret = Z_OK;
    size_t fed = 0;
    while (ret == Z_OK) \{
        if (st.avail_in == 0 && fed < bl) \{ st.next_in = buf + fed; st.avail_in = (bl - fed) > 5 ? 5 : bl - fed; fed += st.avail_in; \}
        if (st.avail_out == 0) st.avail_out = 8;
        ret = inflate(&st, Z_NO_FLUSH);
    \}
    printf(\"stream %d %lu %lu %s\\n\", ret, st.total_in, st.total_out, o2);
    inflateEnd(&st);

    /* gzip file: write, append, read back */
    const char *path = \"@PATH@\";
    gzFile g = gzopen(path, \"wb\");
    gzwrite(g, \"line one\\n\", 9);
    gzputs(g, \"line two\\n\");
    gzflush(g, Z_SYNC_FLUSH);
    gzclose(g);
    g = gzopen(path, \"ab\");
    gzputs(g, \"line three\\n\");
    gzclose(g);
    FILE *f = fopen(path, \"rb\");
    int m0 = fgetc(f), m1 = fgetc(f);
    fclose(f);
    printf(\"magic %02x %02x\\n\", m0, m1);
    g = gzopen(path, \"rb\");
    char line[64];
    while (gzgets(g, line, sizeof line)) printf(\"got %s\", line);
    printf(\"eof %d\\n\", gzeof(g));
    gzclose(g);
    printf(\"version %d %s\\n\", zlibVersion()[0] == 0x31, zError(Z_DATA_ERROR));
    return 0;
\}
";

// TestCZlib: zlib.h on std.io.compression. The checksums, the round trips
// (Mesa's deflate and inflate pattern), the error codes and the gzip file
// lines are those of zlib 1.3.
fn TestCZlib(ref t.T tt) {
    runCHeaders(ref tt, C_ZLIB, "crc 414fa339 adler 5bdc0fda split 414fa339 null 0 1
mesa crc beb05cc6
round 0 ok 1 small 1
round 1 ok 1 small 1
compress2 0 uncompress 0 44 The quick brown fox jumps over the lazy dog
small dst -5
bad data 1
bound ok 1
stream 1 51 44 The quick brown fox jumps over the lazy dog
magic 1f 8b
got line one
got line two
got line three
eof 1
version 1 data error
", 0);
}

const C_ALIGNAS_MEMBER = "#include <stdio.h>
#include <stddef.h>
struct lh \{ void *prev, *next; \};
struct hdr \{ _Alignas(16) unsigned canary; unsigned size; struct hdr *parent; \};
struct after \{ unsigned a; unsigned b; unsigned c; \};
struct w \{ char c; _Alignas(32) struct lh l; \};
struct w2 \{ char c; struct lh l; \};
struct one \{ _Alignas(8) int v; \};
int main(void)
\{
    struct after x = \{ 1, 2, 3 \};
    struct hdr h = \{ 7, 8, 0 \};
    printf(\"hdr %zu %zu %zu\\n\", sizeof(struct hdr), _Alignof(struct hdr), offsetof(struct hdr, parent));
    printf(\"after %zu %zu %zu %u\\n\", sizeof(struct after), _Alignof(struct after), offsetof(struct after, c), x.b);
    printf(\"w %zu %zu %zu\\n\", sizeof(struct w), _Alignof(struct w), offsetof(struct w, l));
    printf(\"w2 %zu %zu %zu\\n\", sizeof(struct w2), _Alignof(struct w2), offsetof(struct w2, l));
    printf(\"one %zu %zu unsigned %zu int %zu %u\\n\", sizeof(struct one), _Alignof(struct one), _Alignof(unsigned), _Alignof(int), h.canary + h.size);
    return 0;
\}
";

// TestCAlignasMember: _Alignas on a member aligns that member only. It
// used to raise the alignment of the member's type itself (unsigned int
// here), so each later struct with such a member got the wrong layout, in
// the same file and in the files transpiled after it (Mesa's ralloc.c).
// The output is gcc's.
fn TestCAlignasMember(ref t.T tt) {
    runCHeaders(ref tt, C_ALIGNAS_MEMBER, "hdr 16 16 8
after 12 4 8 2
w 64 32 32
w2 24 8 8
one 8 8 unsigned 4 int 4 15
", 0);
}

// TestCTwoFilesIncompletePointer: struct db is the same in both files, but
// its member points to struct table, incomplete in one file and complete
// in the other. The two must stay one Bismuth struct, or main's &d is not
// count's parameter type (Mesa's foz_db and mesa_cache_db).
fn TestCTwoFilesIncompletePointer(ref t.T tt) {
    let List<(str, str)> sources = [("a.c", "struct table;
struct db \{ struct table *t; int n; \};
int printf(const char *, ...);
int count(struct db *d);
int main(void) \{
    struct db d = \{ 0, 41 \};
    printf(\"%d\\n\", count(&d));
    return 0;
\}
"), ("b.c", "struct table \{ long rows; \};
struct db \{ struct table *t; int n; \};
static struct table tb = \{ 1 \};
int count(struct db *d) \{
    d->t = &tb;
    return d->n + (int)d->t->rows;
\}
")];
    let dir = toolutil.tempDir();
    defer toolutil.removeAll(dir);
    let r = transpile.translate(sources, transpile.Options {});
    for e in r.errors { ref tt.errorf("translate: {e}"); }
    if r.errors.len() > 0 { return; }
    buildRun(ref tt, dir, r.code, "42\n", 0);
}

// TestCTwoFilesNestedStruct: each file has its own Row_t and its own struct
// node. Table_t, which has Row_ts inside, is two structs then; struct box,
// which points to a node, is one, and each file sees its own node behind
// the pointer (two of Linux's amdgpu headers have a WatermarkRowGeneric_t
// in a Watermarks_t).
fn TestCTwoFilesNestedStruct(ref t.T tt) {
    let List<(str, str)> sources = [("a.c", "int printf(const char *, ...);
typedef struct \{ unsigned short lo, hi; unsigned char set, pad[3]; \} Row_t;
typedef struct \{ Row_t row[2]; unsigned end; \} Table_t;
struct node \{ int a; int b; \};
struct box \{ struct node *n; int k; \};
int b_run(void);
int main(void) \{
    Table_t t = \{ \{ \{ 1, 2, 3, \{ 4, 5, 6 \} \}, \{ 7, 8, 9, \{ 10, 11, 12 \} \} \}, 13 \};
    struct node n = \{ 1, 2 \};
    struct box x = \{ &n, 3 \};
    printf(\"%d %d %u %d %d\\n\", t.row[1].pad[2], t.row[0].set, t.end, x.n->b, x.k);
    return b_run();
\}
"), ("b.c", "int printf(const char *, ...);
typedef struct \{ unsigned short min, max; unsigned char set, type, pad[2]; \} Row_t;
typedef struct \{ Row_t row[2]; unsigned end; \} Table_t;
struct node \{ char a; double b; \};
struct box \{ struct node *n; int k; \};
static struct node sn = \{ 5, 6.25 \};
static struct box sb = \{ &sn, 7 \};
static struct node *get(struct box *p) \{ struct node **q = &p->n; return *q; \}
int b_run(void) \{
    Table_t t = \{ \{ \{ 1, 2, 3, 4, \{ 5, 6 \} \}, \{ 7, 8, 9, 10, \{ 11, 12 \} \} \}, 13 \};
    struct node n = \{ 1, 2.5 \};
    struct box x = \{ &n, 3 \}, y;
    x.n->b += 1;
    y = x;
    printf(\"%d %d %u %.2f %d\\n\", t.row[1].type, t.row[0].max, t.end, y.n->b, y.k);
    struct box *p = &sb;
    p->n->b *= 2;
    p->n = p->n;
    printf(\"%.2f %d %.2f\\n\", sb.n->b, sb.n->a, get(&sb)->b);
    return 0;
\}
")];
    let dir = toolutil.tempDir();
    defer toolutil.removeAll(dir);
    let r = transpile.translate(sources, transpile.Options {});
    for e in r.errors { ref tt.errorf("translate: {e}"); }
    if r.errors.len() > 0 { return; }
    buildRun(ref tt, dir, r.code, "12 3 13 2 3\n10 2 13 3.50 3\n12.50 5 12.50\n", 0);
}

const C_TRUNCATE_LOCKS = "#include <stdio.h>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>
#include <sys/file.h>

static long size_of(const char *p)
\{
    struct stat st;
    if (stat(p, &st) != 0) return -1;
    return (long)st.st_size;
\}

int main(void)
\{
    const char *path = \"@PATH@\";
    int fd = open(path, O_RDWR | O_CREAT | O_TRUNC, 0644);
    printf(\"open %d\\n\", fd >= 0);
    printf(\"write %d\\n\", (int)write(fd, \"0123456789\", 10));
    int r = ftruncate(fd, 4);
    printf(\"cut %d size %ld\\n\", r, size_of(path));
    r = ftruncate(fd, 16);
    printf(\"grow %d size %ld\\n\", r, size_of(path));
    char buf[16];
    lseek(fd, 0, SEEK_SET);
    int n = (int)read(fd, buf, sizeof buf);
    int zeros = 0;
    for (int i = 4; i < n; i++) zeros += buf[i] == 0;
    printf(\"read %d [%.4s] zeros %d\\n\", n, buf, zeros);
    int bad = ftruncate(fd, -1);
    printf(\"negative %d EINVAL %d\\n\", bad, errno == EINVAL);
    struct flock lk = \{ .l_type = F_WRLCK, .l_whence = SEEK_SET, .l_start = 0, .l_len = 0 \};
    printf(\"setlk %d\\n\", fcntl(fd, F_SETLK, &lk));
    struct flock q = \{ .l_type = F_WRLCK, .l_whence = SEEK_SET, .l_start = 0, .l_len = 0 \};
    r = fcntl(fd, F_GETLK, &q);
    printf(\"getlk %d unlocked %d\\n\", r, q.l_type == F_UNLCK);
    printf(\"flock %d\\n\", flock(fd, LOCK_EX | LOCK_NB));
    r = posix_fallocate(fd, 0, 40);
    printf(\"fallocate %d size %ld\\n\", r, size_of(path));
    r = posix_fallocate(fd, 0, 8);
    printf(\"no cut %d size %ld\\n\", r, size_of(path));
    r = posix_fallocate(fd, 0, 0);
    printf(\"zero length EINVAL %d\\n\", r == EINVAL);
    close(fd);
    r = truncate(path, 2);
    printf(\"truncate %d size %ld\\n\", r, size_of(path));
    r = truncate(\"@PATH@.none\", 0);
    printf(\"missing %d ENOENT %d\\n\", r, errno == ENOENT);
    printf(\"remove %d\\n\", unlink(path));
    return 0;
\}
";

// TestCTruncateAndLocks: ftruncate cuts and grows a file (with zeros),
// posix_fallocate grows it and never cuts it, truncate works on a path,
// and fcntl record locks are taken at once as flock's are. Mesa's disk
// cache sizes its index with posix_fallocate (then ftruncate), and
// stopped when they failed. The output is glibc's.
fn TestCTruncateAndLocks(ref t.T tt) {
    runCHeaders(ref tt, C_TRUNCATE_LOCKS, "open 1
write 10
cut 0 size 4
grow 0 size 16
read 16 [0123] zeros 12
negative -1 EINVAL 1
setlk 0
getlk 0 unlocked 1
flock 0
fallocate 0 size 40
no cut 0 size 40
zero length EINVAL 1
truncate 0 size 2
missing -1 ENOENT 1
remove 0
", 0);
}

// TestCMmapShared: MAP_FIXED maps a file into a PROT_NONE reservation (as
// Mesa's disk cache maps its index), and writes to a MAP_SHARED mapping
// reach the file at msync and munmap, after close. A write() to bytes the
// program did not change in the mapping stays. The output is glibc's.
const C_MMAP_SHARED = "#include <stdio.h>
#include <string.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/mman.h>

static int file_byte(const char *p, long at)
\{
    int fd = open(p, O_RDONLY);
    unsigned char b = 0;
    lseek(fd, at, SEEK_SET);
    int n = (int)read(fd, &b, 1);
    close(fd);
    return n == 1 ? b : -1;
\}

int main(void)
\{
    const char *path = \"@PATH@\";
    int fd = open(path, O_RDWR | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
    printf(\"open %d\\n\", fd >= 0);
    printf(\"size %d\\n\", ftruncate(fd, 8192));
    printf(\"write %d\\n\", (int)pwrite(fd, \"ab\", 2, 100));
    long ps = sysconf(_SC_PAGESIZE);
    size_t rs = 8192 + 2 * ps;
    unsigned char *res = mmap(NULL, rs, PROT_NONE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    printf(\"reserve %d\\n\", res != MAP_FAILED);
    unsigned char *m = mmap(res + ps, 8192, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_FIXED, fd, 0);
    printf(\"fixed %d at %d sees [%c%c]\\n\", m != MAP_FAILED, m == res + ps, m[100], m[101]);
    close(fd);
    m[0] = 7;
    m[8191] = 9;
    printf(\"msync %d\\n\", msync(m, 8192, MS_SYNC));
    printf(\"after msync %d %d\\n\", file_byte(path, 0), file_byte(path, 8191));
    fd = open(path, O_RDWR);
    pwrite(fd, \"Z\", 1, 4000);
    close(fd);
    m[1] = 5;
    printf(\"munmap %d\\n\", munmap(res, rs));
    printf(\"after munmap %d %d kept %c\\n\", file_byte(path, 1), file_byte(path, 0), file_byte(path, 4000));
    unsigned char *p = mmap(NULL, 4096, PROT_READ | PROT_WRITE, MAP_PRIVATE, open(path, O_RDONLY), 0);
    p[0] = 1;
    int second = p[1];
    printf(\"private %d %d\\n\", second, munmap(p, 4096));
    printf(\"unchanged %d\\n\", file_byte(path, 0));
    printf(\"remove %d\\n\", unlink(path));
    return 0;
\}
";

fn TestCMmapShared(ref t.T tt) {
    runCHeaders(ref tt, C_MMAP_SHARED, "open 1
size 0
write 2
reserve 1
fixed 1 at 1 sees [ab]
msync 0
after msync 7 9
munmap 0
after munmap 5 7 kept Z
private 5 0
unchanged 7
remove 0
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
int bad(void) \{ return nosuch(1); \}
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

// A case's constant takes the type of the switch's value (nouveau compares
// an int with classes such as 0x8000000b).
fn TestCCaseConstants(ref t.T tt) {
    runC(ref tt, "int printf(const char *fmt, ...);
static int f(int v) \{
    switch (v) \{ case 0x8000000b: return 1; case 0xfffffff0 ... 0xffffffff: return 2; case 7: return 3; default: return 0; \}
\}
static int g(unsigned v) \{
    switch (v) \{ case -1: return 1; case 0x80000000: return 2; default: return 0; \}
\}
static int h(unsigned long v) \{
    switch (v) \{ case -1: goto one; case 0x8000000000000000: return 2; case -5: return 3; default: return 0; \}
one:
    return 1;
\}
int main(void) \{
    printf(\"%d %d %d %d\\n\", f((int)0x8000000b), f(-3), f(7), f(8));
    printf(\"%d %d %d\\n\", g(0xffffffff), g(1u << 31), g(1));
    printf(\"%d %d %d %d\\n\", h(~0ul), h(1ul << 63), h(-5ul), h(0xffffffff));
    return 0;
\}", "1 2 3 0\n1 2 0\n1 2 3 0\n", 0);
}

// The value stored into a bit-field can come from a store into its neighbor.
fn TestCBitfieldChain(ref t.T tt) {
    runC(ref tt, "int printf(const char *fmt, ...);
struct f \{ unsigned a : 2, b : 3, c : 3; int d : 5; unsigned long e : 40, g : 20; \};
static struct f s;
static int set(int v) \{ s.c = v; return v - 1; \}
int main(void) \{
    int bw = 6;
    s.a = s.b = s.c = bw;
    printf(\"%d %d %d\\n\", s.a, s.b, s.c);
    s.b = set(3);
    printf(\"%d %d %d\\n\", s.a, s.b, s.c);
    printf(\"%d\\n\", s.d = s.e = s.g = 0xfffff);
    printf(\"%d %d %d\\n\", s.d, (int)s.e, (int)s.g);
    return 0;
\}", "2 6 6\n2 2 3\n-1\n-1 1048575 1048575\n", 0);
}

// A static struct has space for the elements that its initializer gives to
// a last member with no length, and they do not touch the next variable.
// C compilers drop the elements of an array of length 0.
fn TestCFlexibleMemberInit(ref t.T tt) {
    runC(ref tt, "int printf(const char *fmt, ...);
struct page \{ unsigned char shift; const char *name; \};
struct func \{ int a; unsigned long b; struct page page[]; \};
struct text \{ int n; char s[]; \};
struct old \{ int n; struct page v[0]; \};
static const struct func one = \{ 1, 2, \{ \{ 47, \"p47\" \}, \{ 38, \"p38\" \}, \{ 12, \"p12\" \}, \{\} \} \};
static int after = 5;
static struct func two = \{ .a = 3, .page = \{ [1] = \{ 21, \"p21\" \} \} \};
static struct text t = \{ 4, \"flex\" \};
struct old o = \{ 3, \{ \{ 7, \"lost\" \} \} \};
static struct func none = \{ 9, 9 \};
static int walk(const struct func *f) \{
    const struct page *p = f->page;
    int n = 0;
    while (p[n].shift) \{ printf(\"%d %s, \", p[n].shift, p[n].name); n++; \}
    return n;
\}
int main(void) \{
    static struct func in = \{ 6, 7, \{ \{ 16, \"p16\" \}, \{\} \} \};
    printf(\"%d\\n\", walk(&one));
    printf(\"%d\\n\", walk(&in));
    printf(\"%d %d %s %d\\n\", after, two.page[0].shift, two.page[1].name, none.a);
    printf(\"%s %d\\n\", t.s, o.n);
    printf(\"%d %d\\n\", (int)sizeof(one), (int)sizeof(t));
    return 0;
\}", "47 p47, 38 p38, 12 p12, 3\n16 p16, 1\n5 0 p21 9\nflex 3\n16 4\n", 0);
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

// TestCManyStructs: a program with many struct definitions, as when the
// preprocessed sources of a large library (each with the same headers)
// become one module. A definition gives its layout to the const copies of
// its type made before it; finding them by a walk over every type made
// the parse quadratic (Mesa's Venus driver: minutes in structDecl).
fn TestCManyStructs(ref t.T tt) {
    // with the walk over every type this took about 14 s; now about 0.4 s
    let n = 60000;
    var b = StrBuf.new();
    var i = 0;
    while i < n {
        ref b.write("struct S{i}; typedef const struct S{i} CS{i}; struct S{i} \{ int a; char c; \};\n");
        i += 1;
    }
    let start = time.now();
    var p = parse.newParser(lex.tokenize(b.str()));
    parse.parseProgram(ref p);
    let d = start.elapsed();
    if p.prog.errors.len() != 0 {
        ref tt.errorf("errors: {p.prog.errors[0]}");
        return;
    }
    if d.secs() > 3.0 {
        ref tt.errorf("{n} struct definitions took {d.millis()}ms");
    }
    var copies = 0;
    for ty in p.prog.types {
        if ty.kind != ast.TY_STRUCT || ty.rec < 0 { continue; }
        copies += 1;
        if ty.size != 8 || ty.align != 4 {
            ref tt.errorf("struct S{ty.rec}: size {ty.size} align {ty.align}, want 8 and 4");
            return;
        }
    }
    if copies < 2 * n {
        ref tt.errorf("{copies} struct type entries, want the const copies too ({2 * n})");
    }
}

// TestCManySources: many preprocessed sources with the same header become
// one module, as for a large library. The program moved into the parser of
// each source and back by copy, and the unique name of each copy of a static
// function was searched from its first suffix: both quadratic in the sources.
fn TestCManySources(ref t.T tt) {
    // the copies of the program took about 150 s here, and now it takes about 1.5 s
    let n = 400;
    var hb = StrBuf.new();
    var k = 0;
    while k < 200 {
        ref hb.write("struct H{k} \{ int a; long b[4]; \}; static inline int h{k}(struct H{k} *p) \{ return p->a + (int)p->b[1]; \}\n");
        k += 1;
    }
    let header = hb.str();
    var List<(str, str)> sources = List<(str, str)>();
    var i = 0;
    while i < n {
        ref sources.push(("s{i}.i", "{header}int f{i}(int x) \{ struct H1 h = \{ x, \{ 0, {i} \} \}; return h1(&h); \}\n"));
        i += 1;
    }
    let start = time.now();
    let r = transpile.translate(sources, transpile.Options {});
    let d = start.elapsed();
    if r.errors.len() != 0 {
        ref tt.errorf("errors: {r.errors[0]}");
        return;
    }
    if d.secs() > 30.0 {
        ref tt.errorf("{n} sources took {d.millis()}ms");
    }
    // each source has its own copy of the static h1: h1, h1_, h1_2 ... h1_399
    for want in ["fn f399(", "fn h1(", "fn h1_(", "fn h1_2(", "fn h1_399("] {
        if !r.code.contains(want) { ref tt.errorf("no {want} in the module"); }
    }
    if r.code.contains("fn h1_400(") { ref tt.errorf("h1_400: one copy too many"); }
}

// TestCTwoFilesOpaqueHandle: a struct that no file completes, used only
// through pointers in several files (Vulkan's handles: typedef struct
// VkDevice_T *VkDevice), is one type in the module, shared by all the files.
fn TestCTwoFilesOpaqueHandle(ref t.T tt) {
    let List<(str, str)> sources = [("a.c", "typedef struct Handle_T *Handle;
typedef union Any_U *Any;
int printf(const char *, ...);
Handle make(int n);
int value(Handle h);
Any pick(Handle h);
int main(void) \{
    Handle h = make(41);
    printf(\"%d %d\\n\", value(h), pick(h) == (Any)h);
    return 0;
\}
"), ("b.c", "typedef struct Handle_T *Handle;
typedef union Any_U *Any;
static int cells[4];
Handle make(int n) \{ cells[1] = n + 1; return (Handle)&cells[1]; \}
int value(Handle h) \{ return *(int *)h; \}
Any pick(Handle h) \{ return (Any)h; \}
")];
    let dir = toolutil.tempDir();
    defer toolutil.removeAll(dir);
    let r = transpile.translate(sources, transpile.Options {});
    for e in r.errors { ref tt.errorf("translate: {e}"); }
    if r.errors.len() > 0 { return; }
    buildRun(ref tt, dir, r.code, "42 1\n", 0);
}

// TestCTwoFilesOtherTypes: a file that declares another file's functions
// and variables with other types of the same size, as C made from another
// language does (ryan/osmx#385: LLVM IR has only one pointer type), and
// the constants and the 128-bit shifts of such C. A declaration that the
// definition cannot be called by is an error.
fn TestCTwoFilesOtherTypes(ref t.T tt) {
    let first = "int printf(const char *, ...);
typedef unsigned char u8;
typedef unsigned int u32;
typedef unsigned __int128 u128;
u8 *push(u8 *list, u32 value, u32 kind);
u32 total(u8 *list);
void drop(u8 *list);
void visit(u8 *list, u8 *each, u8 *arg);
u32 *scale(u32 *by, ...);
extern u8 *last;
static int shown(u8 *arg, int v) \{ return printf(\"%d %d\\n\", *(int *)arg, v); \}
u32 all(int on) \{ return on ? -1u : -2u; \}
int main(void) \{
    int tag = 7;
    u8 *l = push(push(0, 3u, 1u), 4u, 2u);
    visit(l, (u8 *)shown, (u8 *)&tag);
    printf(\"%u %d %u %u\\n\", total(l), last == l, all(1), all(0));
    u32 by = 3;
    printf(\"%u\\n\", *scale(&by, 5));
    drop(l);
    u128 v = (u128)0x1234 << 64;
    v >>= (u128)8;
    v <<= 4;
    printf(\"%llx %llx\\n\", (unsigned long long)(v >> 64), (unsigned long long)v);
    return 0;
\}
";
    let second = "typedef __builtin_va_list va_list;
enum kind \{ NONE, ONE, TWO \};
struct node \{ struct node *next; int value; enum kind kind; \};
static struct node pool[4];
static int used;
struct node *last;
struct node *push(struct node *list, int value, enum kind kind) \{
    struct node *n = &pool[used++];
    n->next = list; n->value = value; n->kind = kind;
    return last = n;
\}
int total(const struct node *list) \{
    int t = 0;
    for (; list; list = list->next) t += list->value * list->kind;
    return t;
\}
int drop(struct node *list) \{ used = 0; return list != 0; \}
void visit(struct node *list, int (*each)(void *, int), void *arg) \{
    for (; list; list = list->next) each(arg, list->value);
\}
int *scale(int *by, ...) \{
    va_list ap;
    __builtin_va_start(ap, by);
    *by *= __builtin_va_arg(ap, int);
    __builtin_va_end(ap);
    return by;
\}
";
    let List<(str, str)> sources = [("a.c", first), ("b.c", second)];
    let dir = toolutil.tempDir();
    defer toolutil.removeAll(dir);
    let r = transpile.translate(sources, transpile.Options {});
    for e in r.errors { ref tt.errorf("translate: {e}"); }
    if r.errors.len() > 0 { return; }
    buildRun(ref tt, dir, r.code, "7 4\n7 3\n11 1 4294967295 4294967294\n15\n123 4000000000000000\n", 0);

    let List<(str, str)> bad = [("a.c", "int f(double);\nint main(void) \{ return f(1.0); \}\n"),
        ("b.c", "int f(long x) \{ return (int)x; \}\n")];
    let rb = transpile.translate(bad, transpile.Options {});
    if rb.errors.len() != 1 || !rb.errors[0].contains("function f is declared as") {
        ref tt.errorf("a declaration with another calling convention: {rb.errors}");
    }
}

// TestCLastArray: the last array of a struct goes on in the memory behind
// the struct when a pointer leads to it (Mesa's struct ac_pm4_state).
fn TestCLastArray(ref t.T tt) {
    runC(ref tt, "int printf(const char *, ...);
void *calloc(unsigned long, unsigned long);
void free(void *);
struct words \{ int used, max; unsigned w[4]; \};
static struct words *make(int max) \{
    struct words *s = calloc(1, sizeof(*s) + 4 * (max - 4));
    s->max = max;
    return s;
\}
int main(void) \{
    struct words *s = make(20);
    unsigned sum = 0;
    while (s->used < s->max) \{ s->w[s->used] = s->used * 3; s->used++; \}
    for (int i = 0; i < s->used; i++) sum += s->w[i];
    printf(\"%u %u %d\\n\", sum, s->w[19], (int)sizeof(*s));
    free(s);
    return 0;
\}
", "570 57 24\n", 0);
}

// TestCConstructors: constructors run before main, the lowest priority
// first, and destructors after it, the lowest priority last.
fn TestCConstructors(ref t.T tt) {
    runC(ref tt, "int printf(const char *, ...);
static int table[3];
static void fill(void) __attribute__((constructor));
static void fill(void) \{ printf(\"fill\\n\"); table[1] = 5; \}
__attribute__((constructor(200))) static void second(void) \{ printf(\"second\\n\"); \}
static void __attribute__((__constructor__(101))) first(void) \{ printf(\"first\\n\"); \}
__attribute__((destructor)) static void early(void) \{ printf(\"early\\n\"); \}
__attribute__((destructor(101))) void late(void) \{ printf(\"late\\n\"); \}
int main(void) \{ printf(\"main %d\\n\", table[1]); return 3; \}
", "first\nsecond\nfill\nmain 5\nearly\nlate\n", 3);
}

// TestCWeakFunctions: the address of a weak function that no file defines
// is null, as Mesa's entry point tables need (each driver defines only some
// of the weak vn_* functions); a weak function with a definition is that
// definition.
fn TestCWeakFunctions(ref t.T tt) {
    runC(ref tt, "int printf(const char *, ...);
void maybe(void) __attribute__((weak));
__attribute__((weak)) int other(int);
int strong(int) __attribute__((__weak__));
int strong(int x) \{ return x + 1; \}
typedef void (*fp)(void);
struct table \{ fp a; int (*b)(int); int (*c)(int); \};
static const struct table tab = \{ maybe, other, strong \};
int main(void) \{
    fp f = maybe;
    int (*g)(int) = other;
    printf(\"%d %d %d\\n\", f == 0, g == 0, strong == 0);
    printf(\"%d %d %d\\n\", tab.a == 0, tab.b == 0, tab.c(2));
    if (maybe) maybe();
    return 0;
\}
", "1 1 0\n1 1 3\n", 0);
}

// TestCExternFunctions: with --extern, a function that no C file defines is
// an extern C function, and the program's export c fn defines it: called
// directly, through a pointer, and writing through a pointer C passed.
// Without --extern it is a stub that panics, and a note says so.
fn TestCExternFunctions(ref t.T tt) {
    let src = "int printf(const char *, ...);
int glue_add(int a, int b);
void glue_fill(unsigned char *p, unsigned long n);
int other(void);
int main(void) \{
    int (*f)(int, int) = glue_add;
    unsigned char buf[4] = \{ 0, 0, 0, 0 \};
    glue_fill(buf, sizeof buf);
    printf(\"%d %d %d %d\\n\", glue_add(2, 3), f(10, 20), buf[0], buf[3]);
    return 0;
\}
";
    let dir = toolutil.tempDir();
    defer toolutil.removeAll(dir);
    let List<(str, str)> sources = [("main.c", src)];
    let r = transpile.translate(sources, transpile.Options { externs: ["glue_"] });
    for e in r.errors { ref tt.errorf("translate: {e}"); }
    if r.errors.len() > 0 { return; }
    if !r.code.contains("extern c fn glue_add(i32 a0, i32 a1) : i32;") { ref tt.errorf("no extern glue_add:\n{r.code}"); }
    for n in r.notes {
        if n.contains("glue_") { ref tt.errorf("note for an extern function: {n}"); }
    }
    var other = false;
    for n in r.notes { if n.contains("function other is declared but not defined") { other = true; } }
    if other { ref tt.errorf("a note for other, which nothing uses"); }
    toolutil.write("{dir}/glue.bi", "export c fn glue_add(i32 a, i32 b) : i32 \{ a + b \}

export c fn glue_fill(*u8 p, u64 n) unsafe \{
    for i in 0..int(n) \{ p[i] = u8(7 + i); \}
\}
");
    buildRun(ref tt, dir, "import glue;\n{r.code}", "5 30 7 10\n", 0);

    let v = transpile.translate([("main.c", "int printf(const char *, ...);
int glue_v(int, ...);
int main(void) \{ return glue_v(1, 2); \}
")], transpile.Options { externs: ["glue_"] });
    var refused = false;
    for e in v.errors { if e.contains("glue_v is variadic") { refused = true; } }
    if !refused { ref tt.errorf("a variadic extern function was not refused: {v.errors}"); }
}

const C_GENERIC = "#include <stdio.h>
#include <math.h>
#include <fenv.h>

struct def \{ int n; \};
static int *mut(struct def *d) \{ return &d->n; \}
static const int *con(const struct def *d) \{ return &d->n; \}
#define value(d) _Generic((d), const struct def *: con, struct def *: mut)(d)
#define name(x) _Generic((x), int: \"int\", unsigned: \"unsigned\", long: \"long\", float: \"float\", double: \"double\", \\
    char *: \"char *\", const char *: \"const char *\", void (*)(void): \"function\", default: \"other\")

static int calls;
static int count(void) \{ return ++calls; \}
static void f(void) \{\}
static int read(const struct def *d) \{ return *value(d); \}

int main(void)
\{
    struct def d = \{ 41 \};
    *value(&d) += 1;
    printf(\"%d %d\\n\", d.n, read(&d));
    char text[4] = \"abc\";
    const int k = 3;
    const char *s = text;
    printf(\"%s|%s|%s|%s|%s|%s\\n\", name(1), name(1u), name(1L), name(1.0f), name(1.0), name(k));
    printf(\"%s|%s|%s|%s|%s\\n\", name(text), name(s), name(f), name(&d), name((short)1));
    struct pair \{ int _, x; \} _ = \{ 5, 6 \};
    printf(\"%d %d\\n\", _._, _.x);
    printf(\"%d\", _Generic(count(), int: 7, default: count()));
    printf(\" %d\\n\", calls);
    unsigned char u = 200, v = 100;
    printf(\"%d %d %d %d\\n\", __builtin_add_overflow_p(u, v, (unsigned char)0), __builtin_add_overflow_p(u, v, (short)0),
           __builtin_sub_overflow_p(v, u, 0u), __builtin_mul_overflow_p(1L << 40, 1L << 23, 0L));
    /* a bit-field narrower than int is an int in arithmetic */
    struct \{ unsigned a : 3; unsigned long w : 20; unsigned f : 32; signed char c : 4; \} b = \{ 3, 5, 1, 1 \};
    printf(\"%d %d %d %d %d\\n\", b.a - 5 < 0, b.w - 6 < 0, b.f - 2 < 0, b.c - 2 < 0, -b.a / 2);
    int e;
    fenv_t env;
    float m = frexpf(12.0f, &e);
    printf(\"%.4f %d %.4f %d\\n\", m, e, M_PI_2, feholdexcept(&env) + fesetenv(&env));
    /* rounded once: the product alone would lose the last bits */
    volatile double q = 1.0 + 0x1p-30;
    volatile float w = 1.0f + 0x1p-12f;
    printf(\"%.17g %.17g %.3f\\n\", fma(q, q, -1.0), (double)fmaf(w, w, -1.0f), tanhf(0.5f) + fdimf(3.0f, 1.0f));
    return 0;
\}
";

// TestCGeneric: _Generic picks by the control's type, const included, and
// evaluates only its choice; math.h's and fenv.h's names that Mesa uses.
fn TestCGeneric(ref t.T tt) {
    runCHeaders(ref tt, C_GENERIC, "42 42
int|unsigned|long|float|double|int
char *|const char *|function|other|other
5 6
7 0
1 0 1 1
1 1 0 1 -1
0.7500 4 1.5708 0
1.8626451500983188e-09 0.00048834085464477539 2.462
", 0);
}

const C_SETJMP = "#include <setjmp.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

struct state \{ jmp_buf fail; int depth; char why[32]; \};

static _Noreturn void fail(struct state *s, const char *why, int code)
\{
    strcpy(s->why, why);
    longjmp(s->fail, code);
\}

static int parse(struct state *s, const char *p, int depth)
\{
    int sum = 0;
    s->depth = depth;
    for (; *p; p++) \{
        if (*p == '(') sum += parse(s, p + 1, depth + 1);
        else if (*p == '!') fail(s, \"bang\", 7);
        else if (*p == '0') fail(s, \"zero\", 0);
        else sum += *p - '0';
    \}
    return sum;
\}

/* more values than registers, needed only when it fails: what they were
   must be there after the jump */
static long run(const char *text, long a, long b, long c, long d, long e, double x)
\{
    struct state *s = calloc(1, sizeof *s);
    long f = a * 3 + b, g = b * 5 + c, h = c * 7 + d, i = d * 11 + e, j = e * 13 + a, k = a ^ c, l = b ^ d;
    double y = x * 0.5, z = x * 0.25;
    int r = setjmp(s->fail);
    if (r) \{
        printf(\"%s: %s %d at %d, %.2f\\n\", text, s->why, r, s->depth, y + z);
        free(s);
        return f + g + h + i + j + k + l;
    \}
    long v = parse(s, text, 0);
    long t[8];
    for (int n = 0; n < 8; n++) t[n] = v * n + a;
    for (int n = 1; n < 8; n++) t[n] += t[n - 1] * b;
    printf(\"%s: %ld %ld\\n\", text, v, t[7]);
    if (v == 6) fail(s, \"six\", 6);
    free(s);
    return v;
\}

int main(void)
\{
    printf(\"%ld\\n\", run(\"12\", 1, 2, 3, 4, 5, 8.0));
    printf(\"%ld\\n\", run(\"1(2(3!\", 1, 2, 3, 4, 5, 8.0));
    printf(\"%ld\\n\", run(\"10\", 1, 2, 3, 4, 5, 8.0));
    printf(\"%ld\\n\", run(\"123\", 1, 2, 3, 4, 5, 8.0));
    return 0;
\}
";

// TestCSetjmp: longjmp out of nested calls, with values that only the code
// after the jump needs.
fn TestCSetjmp(ref t.T tt) {
    runCHeaders(ref tt, C_SETJMP, "12: 3 996
3
1(2(3!: bang 7 at 2, 6.00
166
10: zero 1 at 0, 6.00
166
123: 6 1737
123: six 6 at 0, 6.00
166
", 0);
}

const C_HEADER_FUNCTIONS = "# 1 \"main.c\"
int printf(const char *fmt, ...);
# 1 \"tools.h\" 1
struct box \{ int n; \};
static int late(int x);
static int early(int x) \{ return late(x) + 1; \}
static inline int inner(int x) \{ return x * 3; \}
static inline int outer(struct box *b)
\{
    static int calls;
    if (b->n < 0) \{ printf(\"%s\\n\", __func__); \}
    return inner(b->n) + ++calls;
\}
static int late(int x) \{ return x * 100; \}
static int fact(int n) \{ return n < 2 ? 1 : n * fact(n - 1); \}
static inline int spare_inner(int x) \{ return x; \}
static inline int spare(int x) \{ return spare_inner(x) + __builtin_no_such_thing(x); \}
static int by_pointer(int x) \{ return -x; \}
# 5 \"main.c\" 2
static int (*const table[])(int) = \{ by_pointer \};
int main(void)
\{
    struct box b = \{ 5 \};
    int a = outer(&b);
    b.n = -1;
    printf(\"%d %d %d %d %d\\n\", a, outer(&b), early(2), fact(5), table[0](7));
    return 0;
\}
";

// TestCHeaderFunctions: a header's static functions are translated when the
// file uses them, whatever the order, and left out unread when it does not.
fn TestCHeaderFunctions(ref t.T tt) {
    runC(ref tt, C_HEADER_FUNCTIONS, "outer
16 -1 201 120 -7
", 0);
    let List<(str, str)> sources = [("main.c", C_HEADER_FUNCTIONS)];
    let r = transpile.translate(sources, transpile.Options {});
    if r.code.contains("spare") { ref tt.errorf("an unused header function was written out"); }
}

const C_TABLES = "#include <stdio.h>
#include <string.h>

typedef int (*op)(int);
static int twice(int x) \{ return 2 * x; \}
static int minus(int x) \{ return -x; \}
enum kind \{ FIRST = 7, SECOND \};

struct row \{
    const char *name;
    op fn;
    unsigned a : 3, b : 12;
    int c : 5;
    _Bool on : 1, off : 1;
    float f;
    double d;
    union \{ int i; float f; short s[2]; \} u;
    short sh[3];
    _Bool flag;
    enum kind k;
    const struct row *next;
    long long big;
    unsigned char text[6];
\};

static const struct row last = \{ \"last\" \};

#define ROW(n) \{ \"row \" #n, n & 1 ? twice : minus, n, n * 65, n % 16 - 8, 1, 0, n / 4.0f, -(double)n * 0.1, \\
    \{ .s = \{ n, -n \} \}, \{ n, ~n, sizeof(struct row) \}, n > 9, n & 2 ? FIRST : SECOND, n % 3 ? &last : 0, \\
    0x123456789abLL * n - 5, \"ab\" \}
#define ROW8(n) ROW(n), ROW(n + 1), ROW(n + 2), ROW(n + 3), ROW(n + 4), ROW(n + 5), ROW(n + 6), ROW(n + 7)
static const struct row table[] = \{
    ROW8(0), ROW8(8), ROW8(16), ROW8(24), ROW8(32), ROW8(40), ROW8(48), [60] = ROW(1000), \{ .u.f = 1.5f, .d = 3 \}
\};

#define N8(n) n, n + 1, n - 2, n * 3, n ^ 4, -n, ~n, n << 5
#define N64(n) N8(n), N8(n + 8), N8(n + 16), N8(n + 24), N8(n + 32), N8(n + 40), N8(n + 48), N8(n + 56)
static short numbers[2][320] = \{
    \{ N64(0), N64(64), N64(128), N64(192), N64(256) \}, \{ N64(1), N64(65), N64(129), N64(193) \}
\};
static const float floats[600] = \{ N64(0), N64(1), N64(2), N64(3), N64(4), N64(5), N64(6), N64(7), N64((0.5f == 0.5 ? 9 : 8)), 0.1f, -2.5, 1e10 \};

int main(void)
\{
    unsigned long sum = 0;
    int n = sizeof table / sizeof table[0];
    for (int i = 0; i < n; i++) \{
        const struct row *r = &table[i];
        long v = r->a + r->b * 3 + r->c * 5 + r->on * 7 + r->off * 11 + (long)(r->f * 8) + (long)(r->d * 100) + r->u.i +
                 r->sh[0] + r->sh[1] * 3 + (r->sh[2] == sizeof *r) + r->flag * 13 + r->k * 17 + r->big + (r->next == &last) * 19;
        for (int k = 0; k < 6; k++) v = v * 3 + r->text[k];
        if (r->fn) v += r->fn(i);
        if (r->name) v += strlen(r->name) * 23 + r->name[strlen(r->name) - 1];
        sum = sum * 31 + v;
    \}
    printf(\"%d %lu\\n\", n, sum);
    printf(\"%s %s %d %d %.1f\\n\", table[13].name, table[1].next->name, table[13].fn(4), table[60].c, table[61].u.f);
    long s = 0;
    for (int i = 0; i < 640; i++) s = s * 7 + numbers[i / 320][i % 320];
    numbers[1][3]++;
    double f = 0;
    for (int i = 0; i < 600; i++) f = f / 2 + floats[i];
    printf(\"%ld %d %d %.6f\\n\", s, numbers[1][3], numbers[1][319], f);
    return 0;
\}
";

// TestCTables: large initializers, written as the bytes they have in memory
// and stores of the addresses in them.
fn TestCTables(ref t.T tt) {
    runCHeaders(ref tt, C_TABLES, "62 10129630922002131112
row 8 + 5 last 8 0 1.5
-1414448171092701816 4 0 4768.371709
", 0);
}

const C_STACK_AND_TAIL = "#include <stdio.h>
#include <stdlib.h>

struct chain \{ int n; int link[1]; \};

/* a local array whose address leaves the function, in a function small
   enough to be inlined into each of the 32 calls of a recursive one */
static void fill(int *a, int n) \{ for (int i = 0; i < 1024; i++) a[i] = n + i; \}
static void (*volatile filler)(int *, int) = fill;
static int probe(int n) \{ int a[1024]; filler(a, n); return a[n & 1023]; \}
#define P4(n) probe(n) + probe(n + 1) + probe(n + 2) + probe(n + 3)
#define P16(n) P4(n) + P4(n + 4) + P4(n + 8) + P4(n + 12)
static int (*volatile again)(int);
static int walk(int n) \{ return n <= 0 ? 0 : (P16(n) + P16(n + 16) + again(n - 1)) & 0xffff; \}

int main(void)
\{
    struct chain *c = malloc(sizeof *c + 4 * sizeof(int));
    c->n = 5;
    for (int i = 0; i < c->n; i++) c->link[i] = i * i;
    int sum = 0, *p = &c->link[3];
    for (int i = 0; i < c->n; i++) sum += c->link[i];
    printf(\"%d %d\\n\", sum, *p);
    again = walk;
    printf(\"%d\\n\", walk(400));
    return 0;
\}
";

// TestCStackAndTail: a last member int x[1] that is longer in memory, and a
// recursion whose stack stays small though the inliner could make it large.
fn TestCStackAndTail(ref t.T tt) {
    runCHeaders(ref tt, C_STACK_AND_TAIL, "30 9
24576
", 0);
}

const C_ALIGN = "#include <stdio.h>
#include <stddef.h>
#include <string.h>

/* structs whose alignment no plain field shows */
struct chan \{ unsigned type : 5; unsigned norm : 1; unsigned pure : 1; unsigned size : 9; unsigned shift : 16; \};
struct three \{ unsigned a : 17; \};
struct desc \{ int format; const char *name; unsigned n : 3; unsigned arr : 1; struct chan ch[4]; unsigned char sw[4]; struct three t; char end; \};
struct __attribute__((aligned(16))) wide \{ int a; char b; \};
union __attribute__((aligned(32))) uwide \{ int a; char b[5]; \};
struct part \{ char c; _Alignas(8) char d; char e; \};
struct all \{ char c; struct wide w; char d; union uwide u; struct part p; \};
struct __attribute__((packed)) tight \{ char c; struct chan ch; short s; \};

static const struct desc table[] = \{
    \{ 1, \"one\", 3, 1, \{ \{ 1, 0, 1, 32, 0 \}, \{ 2, 1, 0, 8, 24 \} \}, \{ 1, 2, 3, 4 \}, \{ 70000 \}, 'x' \},
    \{ 2, \"two\", 1, 0, \{ \{ 4, 1, 1, 16, 7 \} \}, \{ 9, 8 \}, \{ 5 \}, 'y' \},
\};

int main(void)
\{
    printf(\"%zu %zu %zu %zu %zu %zu %zu %zu\\n\", sizeof(struct chan), sizeof(struct three), sizeof(struct desc),
           sizeof(struct wide), sizeof(union uwide), sizeof(struct part), sizeof(struct all), sizeof(struct tight));
    printf(\"%zu %zu %zu %zu %zu %zu\\n\", offsetof(struct desc, ch), offsetof(struct desc, t), offsetof(struct all, w),
           offsetof(struct all, u), offsetof(struct part, d), offsetof(struct tight, s));
    static struct all a;
    static struct desc d;
    static struct tight t;
    /* the same distances between real addresses */
    printf(\"%d %d %d %d %d %d\\n\", (int)((char *)d.ch - (char *)&d), (int)((char *)&d.t - (char *)&d),
           (int)((char *)&a.w - (char *)&a), (int)((char *)&a.u - (char *)&a), (int)((char *)&a.p.d - (char *)&a.p),
           (int)((char *)&t.s - (char *)&t));
    printf(\"%d %d\\n\", (int)((size_t)&a.u % 32), (int)((char *)(&a + 1) - (char *)&a));
    for (int i = 0; i < 2; i++) \{
        const struct desc *p = &table[i];
        printf(\"%s %u %u %u %u %u %u %d %c\\n\", p->name, p->n, p->arr, p->ch[0].size, p->ch[1].shift, p->ch[0].type, p->t.a, p->sw[1], p->end);
    \}
    unsigned w;
    memcpy(&w, (const char *)&table[0] + offsetof(struct desc, ch) + 4, 4);
    printf(\"%x\\n\", w);
    return 0;
\}
";

// TestCAlign: structs of only bit-fields, aligned(n) and _Alignas members
// lie in memory as in C.
fn TestCAlign(ref t.T tt) {
    runCHeaders(ref tt, C_ALIGN, "4 4 48 16 32 16 128 7
20 40 16 64 8 5
20 40 16 64 8 5
0 128
one 3 1 32 24 1 70000 2 x
two 1 0 16 0 4 5 8 y
180422
", 0);
}

const C_RUN_TIME_ARRAYS = "#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <math.h>

struct op \{ unsigned char first, last; struct \{ unsigned char a, b; \} mux; unsigned char code, lo, hi; \};
/* a value after .mux.a goes to mux.b, the next one to code */
static const struct op ops[] = \{
    \{ 1, 2, .mux.a = 3, 4, 5, 6, 7 \},
    \{ 1, 2, .mux.b = 3, .mux.a = 9, 4, 5, 6 \},
    \{ 9, 9, .mux.a = 1, .mux.b = 2, 8 \},
\};
struct arr \{ int x; int v[4]; int y; \};
static const struct arr arrs[] = \{ \{ .v[1] = 5, 6, 7, 8 \}, \{ 1, .v[2] = 3 \} \};

static int sum(const int *p, int n) \{ int s = 0; for (int i = 0; i < n; i++) s += p[i]; return s; \}

static int vla(int n)
\{
    int a[n];
    float f[n + 1][2];
    int total = 0;
    memset(a, 0, sizeof(a));
    for (int i = 0; i < n; i++) \{ a[i] = i; f[i][1] = i / 2.0f; f[i][0] = 0; \}
    for (int i = 0; i < 100000; i++) \{
        char line[i % 1000 + 1];
        line[i % 1000] = (char)i;
        total += line[sizeof line - 1];
    \}
    if (n > 3) \{
        int *p = a, (*q)[2] = 0;
        total += p[3] + (q == 0);
    \}
    printf(\"%zu %zu %d %.1f %d\\n\", sizeof(a), sizeof f, sum(a, n), f[n - 1][1], total);
    return n > 1 ? vla(n / 2) + a[n - 1] : a[0];
\}

int main(void)
\{
    for (int i = 0; i < 3; i++)
        printf(\"%d %d %d %d %d %d %d\\n\", ops[i].first, ops[i].last, ops[i].mux.a, ops[i].mux.b, ops[i].code, ops[i].lo, ops[i].hi);
    for (int i = 0; i < 2; i++)
        printf(\"%d %d %d %d %d %d\\n\", arrs[i].x, arrs[i].v[0], arrs[i].v[1], arrs[i].v[2], arrs[i].v[3], arrs[i].y);
    printf(\"%d\\n\", vla(20));
    printf(\"%lld %lld %lld\\n\", atoll(\"123456789012\"), llround(2.5), llroundf(-2.5f));
    return 0;
\}
";

// TestCRunTimeArrays: local arrays with a length known at run time, and
// initializers that go on after a nested designator.
fn TestCRunTimeArrays(ref t.T tt) {
    runCHeaders(ref tt, C_RUN_TIME_ARRAYS, "1 2 3 4 5 6 7
1 2 9 4 5 6 0
9 9 1 2 8 0 0
0 0 5 6 7 8
1 0 0 3 0 0
80 168 190 9.5 -45388
40 88 45 4.5 -45388
20 48 10 2.0 -45388
8 24 1 0.5 -45392
4 16 0 0.0 -45392
33
123456789012 3 -3
", 0);
}

const C_SMALL_GAPS = "#include <limits.h>
#include <stdarg.h>
#include <stdio.h>

/* one ';' too many */
struct bits \{
    unsigned a : 3, b : 5;;
    int c;
    ;
\};
enum e \{ A, B = 7 \};
/* numbers of a table in another type than their own */
static const signed char c[] = \{ -128, 127, 200, 0x80 \};
static const short s[] = \{ -32768, 40000 \};
static const unsigned char u[] = \{ 255, 256, -1 \};
static const long l[] = \{ LONG_MIN, 0xffffffffffffffff, -1, 4294967295u \};
static const unsigned long ul[] = \{ -1, 0xffffffffffffffffu \};
static const enum e en[] = \{ 0, 7, B \};
static const _Bool bl[] = \{ 2, 0 \};

static void ignored(const char *format, ...) \{\}
static int sum(int va_count, ...)
\{
    int n = 0;
    va_list va_args;            /* the names of the module's own parameters */
    va_start(va_args, va_count);
    while (va_count--) n += va_arg(va_args, int);
    va_end(va_args);
    return n;
\}
static void log_v(const char *format, ...)
\{
    va_list args;
    va_start(args, format);
    ignored(format, args);      /* a va_list among variable arguments */
    vprintf(format, args);
    va_end(args);
\}

int main(void)
\{
    struct bits x = \{ 0, 31, 5 \};
    signed char n = 300;
    unsigned y = 5000000000;
    x.a--;
    ++x.b;
    int old = x.a--;
    log_v(\"%d %d %d %d\\n\", old, x.b, x.a, --x.c);
    if (c[0] == (signed char)128 && sum(3, 1, 20, 300) == 321) puts(\"same\");
    for (int i = 0; i < 4; i++) printf(\"%d %ld \", c[i], l[i]);
    printf(\"\\n%d %d %d %d %d %lu %lu\\n\", s[0], s[1], u[0], u[1], u[2], ul[0], ul[1]);
    printf(\"%d %d %d %d %d %u %d\\n\", en[0], en[1], en[2], bl[0], n, y, (\{ int q = 3; q * 2; \}));
    return 0;
\}
";

// TestCSmallGaps: what Mesa's Intel driver needed: a ';' too many in a
// struct, -- of an unsigned bit-field, a va_list passed on as a variable
// argument, and the numbers of tables in other types.
fn TestCSmallGaps(ref t.T tt) {
    runCHeaders(ref tt, C_SMALL_GAPS, "7 0 6 4
same
-128 -9223372036854775808 127 -1 -56 -1 -128 4294967295 
-32768 -25536 255 0 255 18446744073709551615 18446744073709551615
0 7 7 1 44 705032704 6
", 0);
}

const C_CONSTANT_BITS = "#include <stdio.h>

#define MASK 0xff0000ull
#define FIELD(m, v) (((v) << __builtin_ctzll(m)) & (m))
enum e \{ SYSTEM = FIELD(MASK, 3), TOP = 63 - __builtin_clzll(MASK), LOW = __builtin_ffs(0x10) \};
static const int table[__builtin_popcount(0xf0f)] = \{ [__builtin_parity(7)] = 5 \};
static const int zero = __builtin_ffsl(0), all = __builtin_popcount(-1), wide = __builtin_popcountl(-1);

static int pick(unsigned long v)
\{
    switch (v) \{
    case FIELD(MASK, 1): return 1;
    case FIELD(MASK, 2): return 2;
    case SYSTEM: return 3;
    \}
    return 0;
\}

int main(void)
\{
    printf(\"%x %d %d %d %d\\n\", SYSTEM, TOP, LOW, (int)(sizeof(table) / sizeof(table[0])), table[1]);
    printf(\"%d %d %d %d %d\\n\", pick(0x10000), pick(0x20000), pick(0x30000), pick(3), __builtin_clz(1));
    printf(\"%d %d %d\\n\", zero, all, wide);
    return 0;
\}
";

// TestCConstantBits: GCC's builtins on bits in constant expressions, as
// Linux's FIELD_PREP in a case or an enum.
fn TestCConstantBits(ref t.T tt) {
    runCHeaders(ref tt, C_CONSTANT_BITS, "30000 23 5 8 5
1 2 3 0 31
0 32 64
", 0);
}

const C_LABELSASVALUES = "#include <stdio.h>
#include <stdlib.h>
/* interpreter with backward gotos, range designators, offsets */
static int run(const unsigned char *pc) \{
    static const void *const tab[256] = \{ [0] = &&op_push, [1] = &&op_add, [2] = &&op_jnz, [3] = &&op_dec, [4] = &&op_ret, [5 ... 255] = &&bad \};
    long st[16]; int sp = 0; long acc = 0;
#define NEXT goto *tab[*pc++]
    NEXT;
op_push: st[sp++] = *pc++; NEXT;
op_add: acc += st[sp-1]; NEXT;
op_dec: st[sp-1]--; NEXT;
op_jnz: if (st[sp-1]) \{ pc -= *pc; NEXT; \} pc++; NEXT;
op_ret: return acc;
bad: return -1;
\}
static void v(int n) \{ void *p = n ? &&a : &&b; for (int i = 0; i < 2; i++) \{ goto *p; a: printf(\"a%d\\n\", i); p = &&b; continue; b: printf(\"b%d\\n\", i); \} \}
static int off(int i) \{ static const int t[] = \{ (char*)&&x - (char*)&&x, 0 \}; (void)t; if (i) goto *(&&x); return 1; x: return 2; \}
int main(void) \{ unsigned char c[] = \{0, 5, 1, 3, 2, 3, 4\}; unsigned char d[] = \{9\}; printf(\"%d %d\\n\", run(c), run(d)); v(1); v(0); printf(\"%d %d\\n\", off(0), off(1)); return 0; \}
";

// TestCLabelsAsValues: GNU's &&label and goto *p, forward and backward, in a static table and in a local.
fn TestCLabelsAsValues(ref t.T tt) {
    runCHeaders(ref tt, C_LABELSASVALUES, "15 -1
a0
b1
b0
b1
1 2
", 0);
}

const C_FUNCTIONADDRESSES = "#include <stdio.h>
void f(void) \{\} int g(int x) \{ return x+1; \}
void *p = f; void *q[] = \{ f, (void*)g, 0 \}; struct \{ const void *a; int (*b)(int); \} s = \{ g, g \};
unsigned long u; _Atomic(int) counter; struct S \{ _Atomic(int *) ptr; const _Atomic(unsigned) n; \};
int main(void) \{ void *l = g; u = (unsigned long)g; _Bool b = g; printf(\"%d %d %d %d %d %d\\n\", p==(void*)f, q[1]==l, s.b(3), u==(unsigned long)l, b, q[2]==0); counter = 4; counter++; printf(\"%d %d\\n\", counter, (int)sizeof(struct S)); return ((int(*)(int))l)(1); \}
";

// TestCFunctionAddresses: a function's address in a global's initializer and as other values, and _Atomic(T).
fn TestCFunctionAddresses(ref t.T tt) {
    runCHeaders(ref tt, C_FUNCTIONADDRESSES, "1 1 4 1 1 1
5 16
", 2);
}

const C_LIBCOTHERTYPES = "int printf(const char *fmt, ...); int strtol(const char *s, char **end, int base); unsigned strlen(const char *); int atol(const char*); void *memcpy(unsigned char *d, const char *s, unsigned n); char *malloc(unsigned); long abs(long); int memcmp(const char *a, const char*b, int n);
int main(void) \{ char *e; unsigned (*fp)(const char*) = strlen; char *m = malloc(8); memcpy((unsigned char*)m, \"abc\", 4); printf(\"%d %u %d %s %ld %d %u\\n\", strtol(\"-ff\", &e, 16), strlen(\"abcd\"), atol(\"77\"), m, abs(-5), memcmp(\"a\",\"a\",1), fp(\"xyz\")); return 0; \}
";

// TestCLibcOtherTypes: libc functions declared with other types than std.crt's: arguments and results are converted.
fn TestCLibcOtherTypes(ref t.T tt) {
    runCHeaders(ref tt, C_LIBCOTHERTYPES, "-255 4 77 abc 5 0 3
", 0);
}

const C_FRAMEADDRESS = "#include <stdio.h>
#include <stdint.h>
int main(void) \{ char local; uintptr_t fp = (uintptr_t)__builtin_frame_address(0);
 printf(\"%s\\n\", fp != 0 && fp - (uintptr_t)&local < 4096 ? \"near\" : \"null or far\"); return 0; \}
";

// TestCFrameAddress: __builtin_frame_address(0) is above the function's locals, for stack checks.
fn TestCFrameAddress(ref t.T tt) {
    runCHeaders(ref tt, C_FRAMEADDRESS, "near
", 0);
}

const C_ROUNDINGMODES = "#include <stdio.h>
#include <fenv.h>
#include <math.h>
int main(void) \{
    int modes[] = \{ FE_UPWARD, FE_DOWNWARD, FE_TOWARDZERO, FE_TONEAREST \};
    double v[] = \{ 2.5, 25, 0.5, 1.125, 9.995, 999999.5, 1e-7, 0.00009999999, 4.9e-324, 0 \};
    for (int m = 0; m < 4; m++) \{
        fesetround(modes[m]);
        for (int i = 0; i < 10; i++) printf(\"%.0f %.2f %.0e %.3e %g|\", v[i], -v[i], v[i], -v[i], v[i]);
        printf(\"%g %g %ld %d\\n\", rint(2.5), rint(-2.5), lrint(1.2), fegetround() == modes[m]);
    \}
    return 0;
\}
";

// TestCRoundingModes: printf and rint round by the mode fesetround set.
fn TestCRoundingModes(ref t.T tt) {
    runCHeaders(ref tt, C_ROUNDINGMODES, "3 -2.50 3e+00 -2.500e+00 2.5|25 -25.00 3e+01 -2.500e+01 25|1 -0.50 5e-01 -5.000e-01 0.5|2 -1.12 2e+00 -1.125e+00 1.125|10 -9.99 1e+01 -9.994e+00 9.995|1000000 -999999.50 1e+06 -9.999e+05 1e+06|1 -0.00 1e-07 -9.999e-08 1e-07|1 -0.00 1e-04 -9.999e-05 0.0001|1 -0.00 5e-324 -4.940e-324 4.94066e-324|0 -0.00 0e+00 -0.000e+00 0|3 -2 2 1
2 -2.50 2e+00 -2.500e+00 2.5|25 -25.00 2e+01 -2.500e+01 25|0 -0.50 5e-01 -5.000e-01 0.5|1 -1.13 1e+00 -1.125e+00 1.125|9 -10.00 9e+00 -9.995e+00 9.99499|999999 -999999.50 9e+05 -1.000e+06 999999|0 -0.01 9e-08 -1.000e-07 9.99999e-08|0 -0.01 9e-05 -1.000e-04 9.99999e-05|0 -0.01 4e-324 -4.941e-324 4.94065e-324|0 -0.00 0e+00 -0.000e+00 0|2 -3 1 1
2 -2.50 2e+00 -2.500e+00 2.5|25 -25.00 2e+01 -2.500e+01 25|0 -0.50 5e-01 -5.000e-01 0.5|1 -1.12 1e+00 -1.125e+00 1.125|9 -9.99 9e+00 -9.994e+00 9.99499|999999 -999999.50 9e+05 -9.999e+05 999999|0 -0.00 9e-08 -9.999e-08 9.99999e-08|0 -0.00 9e-05 -9.999e-05 9.99999e-05|0 -0.00 4e-324 -4.940e-324 4.94065e-324|0 -0.00 0e+00 -0.000e+00 0|2 -2 1 1
2 -2.50 2e+00 -2.500e+00 2.5|25 -25.00 2e+01 -2.500e+01 25|0 -0.50 5e-01 -5.000e-01 0.5|1 -1.12 1e+00 -1.125e+00 1.125|10 -9.99 1e+01 -9.995e+00 9.995|1000000 -999999.50 1e+06 -1.000e+06 1e+06|0 -0.00 1e-07 -1.000e-07 1e-07|0 -0.00 1e-04 -1.000e-04 0.0001|0 -0.00 5e-324 -4.941e-324 4.94066e-324|0 -0.00 0e+00 -0.000e+00 0|2 -2 1 1
", 0);
}

const C_NOPROCESSHEADERS = "#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <termios.h>
#include <signal.h>
#include <unistd.h>
#include <sys/ioctl.h>
#include <sys/time.h>
#include <sys/select.h>
#include <sys/wait.h>
extern char **environ;
int main(void) \{
 struct termios t; memset(&t, 0, sizeof t); struct winsize w; printf(\"%d %d %d\\n\", (int)sizeof(struct termios), (int)sizeof w, ioctl(-1, TIOCGWINSZ, &w));
 cfmakeraw(&t); printf(\"%x %d %d\\n\", t.c_cflag, tcgetattr(-1, &t), waitpid(-1, 0, WNOHANG));
 int s = 0x300; printf(\"%d %d %d %d\\n\", WIFEXITED(s), WEXITSTATUS(s), WIFSIGNALED(9), WTERMSIG(9));
 fd_set f; FD_ZERO(&f); FD_SET(70, &f); printf(\"%d %d\", FD_ISSET(70,&f)!=0, FD_ISSET(71,&f)!=0); FD_CLR(70,&f); printf(\" %d\\n\", FD_ISSET(70,&f)!=0);
 struct timeval a, b, d = \{0, 30000\}; gettimeofday(&a, 0); printf(\"%d \", select(0, 0, 0, 0, &d)); gettimeofday(&b, 0); long us = (b.tv_sec-a.tv_sec)*1000000+b.tv_usec-a.tv_usec; printf(\"%d\\n\", us >= 29000 && us < 900000);
 int n = 0, home = 0; for (char **e = environ; *e; e++) \{ n++; if (!strncmp(*e, \"HOME=\", 5)) home = !strcmp(*e + 5, getenv(\"HOME\")); \} printf(\"%d %d\\n\", n > 1, home);
 FILE *q = tmpfile(); fputs(\"hello\", q); fseeko(q, 1, SEEK_SET); char l[9]; fgets(l, 9, q); printf(\"%s %ld\\n\", l, (long)ftello(q)); fclose(q);
 printf(\"%d %d\\n\", SIGTTIN + SIGXFSZ + SIGPWR, setuid(getuid())); fflush(stdout); _exit(3); \}
";

// TestCNoProcessHeaders: termios.h, sys/wait.h, sys/select.h and the calls for processes, which fail as documented.
fn TestCNoProcessHeaders(ref t.T tt) {
    runCHeaders(ref tt, C_NOPROCESSHEADERS, "60 8 -1
30 -1 -1
1 3 1 9
1 0 0
0 1
1 1
ello 5
76 0
", 3);
}

// TestCOwnLibrary: a main that another module defines is no Bismuth main,
// and a libc function declared with the program's own FILE is not std.crt's.
fn TestCOwnLibrary(ref t.T tt) {
    let List<(str, str)> sources = [("main.c", "int main(int argc, char **argv, char **env);
typedef struct _iobuf \{ int cnt; \} FILE;
int fgetc(FILE *);
int start(FILE *f) \{ return main(fgetc(f), 0, 0); \}
")];
    let r = transpile.translate(sources, transpile.Options {});
    for e in r.errors { ref tt.errorf("translate: {e}"); }
    if !r.code.contains("fn cmain(i32 a0, **i8 a1, **i8 a2) : i32") { ref tt.errorf("no cmain:\n{r.code}"); }
    if r.code.contains("fn main(") { ref tt.errorf("a Bismuth main:\n{r.code}"); }
    if r.code.contains("crt.fgetc") { ref tt.errorf("std.crt's fgetc on the program's FILE:\n{r.code}"); }
}

// TestCCrtSignatures: the types that mc.emit has for std.crt's functions
// are the ones in std/crt/crt.bi.
fn TestCCrtSignatures(ref t.T tt) {
    var err = "";
    let src = "\n{toolutil.read("../std/crt/crt.bi", ref err)}";
    if err != "" {
        ref tt.errorf("read crt.bi: {err}");
        return;
    }
    for line in emit.CRT_FUNCS {
        let (name, sig) = emit.crtSig(line);
        let at = src.find("fn {name}(");
        if at == null {
            ref tt.errorf("{name} is not in std/crt/crt.bi");
            continue;
        }
        let text = src.sub(at, src.len());
        let line1 = text.sub(name.len() + 4, text.find("\n") ?? text.len()).trimEnd();
        let head = line1.sub(0, line1.find(" \{") ?? line1.find(";") ?? line1.len());
        // the parameters up to the `)` that closes them, then the result
        var depth = 0;
        var close = 0;
        var List<str> params = List<str>();
        var from = 0;
        for i in 0..head.len() {
            let c = head.byteAt(i);
            if c == 40 { depth += 1; }
            if c == 41 && depth == 0 { close = i; break; }
            if c == 41 { depth -= 1; }
            if c == 44 && depth == 0 {
                ref params.push(crtType(head.sub(from, i)));
                from = i + 1;
            }
        }
        if head.sub(from, close).trim() != "" { ref params.push(crtType(head.sub(from, close))); }
        let rest = head.sub(close + 1, head.len());
        let ret = rest.startsWith(" : ") ? crtBase(rest.sub(3, rest.len()).split(" ")[0]) : "void";
        let got = "{name}({params.join(",")}){ret}";
        if got != line { ref tt.errorf("mc.emit has {line}, std/crt/crt.bi {got}"); }
    }
}

// crtType: the type of the parameter `T name`, as mc.emit writes it.
fn crtType(view str param) : str {
    let p = param.trim();
    if p.contains("fn(") { return "fn"; }
    crtBase(p.sub(0, p.find(" ") ?? p.len()))
}

fn crtBase(view str ty) : str {
    var n = 0;
    while n < ty.len() && ty.byteAt(n) == 42 { n += 1; }
    let stars = ty.sub(0, n);
    let base = ty.sub(n, ty.len());
    match base {
        "int" => "{stars}i64",
        "i8" | "u8" | "i16" | "u16" | "i32" | "u32" | "i64" | "u64" | "f32" | "f64" | "never" => "{stars}{base}",
        _ => "{stars}crt.{base}",
    }
}
