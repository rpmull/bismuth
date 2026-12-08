extern int bi_scale(int x);
extern void js_note(int code);
static int table[4] = {1, 2, 3, 4};
int counter = 5;
static char buf[32];
const char *greeting = "hello from C";
typedef int (*cb)(int);
static int twice(int x) { return 2 * x; }
cb pick[2] = {twice, bi_scale};
int apply(cb f, int x) { return f(x); }
int c_sum(int n) {
    int s = 0;
    for (int i = 0; i < n; i++) s += table[i & 3] * bi_scale(i);
    counter += s;
    js_note(s);
    return s + apply(bi_scale, 2) + pick[0](3) + pick[1](1);
}
const char *c_greeting(void) { return greeting; }
char *c_fill(int n) { for (int i = 0; i < n && i < 31; i++) buf[i] = 'a' + i; buf[n < 31 ? n : 31] = 0; return buf; }
long long c_big(long long x) { return x * 3 + counter; }
int ctor_ran = 0;
__attribute__((constructor)) static void init_lib(void) { ctor_ran = 42; }
int c_ctor(void) { return ctor_ran; }
