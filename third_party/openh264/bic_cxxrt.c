/*
 * bic_cxxrt.c: the few pieces of the C++ runtime OpenH264's encoder uses,
 * so a Bismuth program links it without libstdc++ (bic's openh264 recipe
 * compiles the C++ sources with -fno-exceptions -fno-rtti). Not part of
 * OpenH264; written for Bismuth.
 *
 *   operator new / new[]      malloc (null on failure: no exceptions)
 *   operator delete / delete[] free
 *   __cxa_guard_*             the guard of a function-local static
 *   __cxa_pure_virtual        a call of a pure virtual function
 *
 * On Windows (mingw-w64's GNU C++ ABI, where size_t is unsigned long long)
 * also gettimeofday, which mingw's static libmingwex has (bic makes the
 * printf family itself, over the UCRT).
 */
#ifdef _WIN32
#include <stddef.h>
#include <stdint.h>

/* declared here rather than with <stdlib.h> and <sys/time.h> */
void *malloc(size_t n);
void free(void *p);
void abort(void);
__declspec(dllimport) int __stdcall SwitchToThread(void);
__declspec(dllimport) void __stdcall GetSystemTimeAsFileTime(unsigned long long *t);

void *_Znwy(size_t n) { return malloc(n ? n : 1); }
void *_Znay(size_t n) { return malloc(n ? n : 1); }
void _ZdlPv(void *p) { free(p); }
void _ZdaPv(void *p) { free(p); }
void _ZdlPvy(void *p, size_t n) { (void)n; free(p); }
void _ZdaPvy(void *p, size_t n) { (void)n; free(p); }
#define bic_yield() SwitchToThread()

struct bic_timeval { long tv_sec; long tv_usec; };
int gettimeofday(struct bic_timeval *tv, void *tz) {
    unsigned long long t;
    (void)tz;
    GetSystemTimeAsFileTime(&t); /* 100 ns since 1601 */
    t -= 116444736000000000ULL;
    tv->tv_sec = (long)(t / 10000000);
    tv->tv_usec = (long)(t % 10000000 / 10);
    return 0;
}
#else
#include <stdlib.h>
#include <stdint.h>
#include <sched.h>

void *_Znwm(size_t n) { return malloc(n ? n : 1); }
void *_Znam(size_t n) { return malloc(n ? n : 1); }
void _ZdlPv(void *p) { free(p); }
void _ZdaPv(void *p) { free(p); }
void _ZdlPvm(void *p, size_t n) { (void)n; free(p); }
void _ZdaPvm(void *p, size_t n) { (void)n; free(p); }

#define bic_yield() sched_yield()
#endif

/* The Itanium C++ ABI's guard: byte 0 is set once the static is
 * initialized; byte 1 marks an initialization in progress. */
int __cxa_guard_acquire(uint64_t *g) {
    unsigned char *b = (unsigned char *)g;
    for (;;) {
        if (__atomic_load_n(&b[0], __ATOMIC_ACQUIRE)) return 0;
        unsigned char expected = 0;
        if (__atomic_compare_exchange_n(&b[1], &expected, 1, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) return 1;
        bic_yield();
    }
}

void __cxa_guard_release(uint64_t *g) {
    unsigned char *b = (unsigned char *)g;
    __atomic_store_n(&b[0], 1, __ATOMIC_RELEASE);
    __atomic_store_n(&b[1], 0, __ATOMIC_RELEASE);
}

void __cxa_guard_abort(uint64_t *g) {
    unsigned char *b = (unsigned char *)g;
    __atomic_store_n(&b[1], 0, __ATOMIC_RELEASE);
}

void __cxa_pure_virtual(void) { abort(); }
