/* osmx.c: C linked into an OSMX program (tests/static/osmx.bi), built with
 * -ffreestanding. On x86-64, bic calls C on OSMX with Microsoft's
 * convention, so what crosses between the two is ms_abi. */
#ifdef __x86_64__
#define BI __attribute__((ms_abi))
#else
#define BI
#endif

BI int osmxc_twice(int x);          /* Bismuth's */
#ifdef OSMXC_UNDEFINED
int osmxc_nowhere(int x);
#else
static int osmxc_nowhere(int x) { return x; }
#endif

static const char *const names[] = {"one", "three", "fifteen"}; /* absolute pointers in data */
static int plus(int a, int b) { return a + b; }
static int times(int a, int b) { return a * b; }
static int (*const ops[])(int, int) = {plus, times};
static int calls;                   /* .bss */
int osmxc_base = 1000;              /* .data */

BI int osmxc_op(int op, int a, int b, int c, int d, int e) {
    calls++;
    return osmxc_base + ops[op & 1](a, b) + osmxc_twice(c) + d * e;
}
BI int osmxc_calls(void) { return osmxc_nowhere(calls); }
BI long osmxc_name(int i) {
    long n = 0;
    for (const char *p = names[i]; *p; p++) n++;
    return n;
}
