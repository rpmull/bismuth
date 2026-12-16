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
    ref s.add("TestCAtomics");
    ref s.add("TestCThreads");
    ref s.add("TestCPosixFiles");
    ref s.add("TestCOverflowSignals");
    ref s.add("TestCDirsParser");
    ref s.add("TestCRuntimeOffsetof");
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
    if name == "TestCThreads" { TestCThreads(ref tt); return true; }
    if name == "TestCPosixFiles" { TestCPosixFiles(ref tt); return true; }
    if name == "TestCOverflowSignals" { TestCOverflowSignals(ref tt); return true; }
    if name == "TestCDirsParser" { TestCDirsParser(ref tt); return true; }
    if name == "TestCRuntimeOffsetof" { TestCRuntimeOffsetof(ref tt); return true; }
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
    let dir = toolutil.tempDir();
    defer toolutil.removeAll(dir);
    let List<(str, str)> sources = [("main.c", src)];
    let r = transpile.translate(sources, transpile.Options {});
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
