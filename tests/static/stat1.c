/* stat1.c: the first member of libstat.a, which tests/static/prog.bi links
 * statically (tests/rt_cinterop.bi builds it with cc -fPIC). */
#include <stdio.h>
#include <string.h>

typedef int (*op)(int);

extern int bis_callback(int x);          /* an export c fn of the program */
extern int maybe_hook(void) __attribute__((weak));   /* defined nowhere */
extern int shared_count;                 /* stat2.c's */

/* read-only data with pointers (.data.rel.ro: dynamic relocations) */
static const char *const names[] = {"zero", "one", "two", "three", "four", "five", "six"};
static int twice(int x) { return 2 * x; }
static int thrice(int x) { return 3 * x; }
static op const ops[] = {twice, thrice};

/* writable data, zero-filled data and a tentative definition */
int counter = 5;
static int table[100];
const char *greeting = "hello from C";

int add3(int a, int b, int c) { return a + b + c; }

const char *name_of(int i) { return i >= 0 && i < 7 ? names[i] : "many"; }

/* a jump table: PC-relative relocations in .rodata */
int sw(int x) {
    switch (x) {
    case 0: return 11; case 1: return 22; case 2: return 37; case 3: return 41;
    case 4: return 53; case 5: return 67; case 6: return 71; case 7: return 89;
    default: return -1;
    }
}

/* function pointers both ways */
int apply(op f, int x) { return f(x) + bis_callback(x); }
op get_op(int i) { return ops[i & 1]; }

int bump(void) {
    table[3] += counter;
    shared_count++;
    return table[3];
}

/* libc through PLT stubs and the GOT */
int format_into(char *buf, int n, int v) { return snprintf(buf, (size_t)n, "<%d:%s>", v, greeting); }
int length_of(const char *s) { return (int)strlen(s); }

/* a weak reference nothing defines is null */
int has_hook(void) { return maybe_hook ? maybe_hook() : -1; }
