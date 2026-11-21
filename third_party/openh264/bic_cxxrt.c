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
 */
#include <stdlib.h>
#include <stdint.h>
#include <sched.h>

void *_Znwm(size_t n) { return malloc(n ? n : 1); }
void *_Znam(size_t n) { return malloc(n ? n : 1); }
void _ZdlPv(void *p) { free(p); }
void _ZdaPv(void *p) { free(p); }
void _ZdlPvm(void *p, size_t n) { (void)n; free(p); }
void _ZdaPvm(void *p, size_t n) { (void)n; free(p); }

/* The Itanium C++ ABI's guard: byte 0 is set once the static is
 * initialized; byte 1 marks an initialization in progress. */
int __cxa_guard_acquire(uint64_t *g) {
    unsigned char *b = (unsigned char *)g;
    for (;;) {
        if (__atomic_load_n(&b[0], __ATOMIC_ACQUIRE)) return 0;
        unsigned char expected = 0;
        if (__atomic_compare_exchange_n(&b[1], &expected, 1, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) return 1;
        sched_yield();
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
