#ifndef _MC_STDATOMIC_H
#define _MC_STDATOMIC_H
/* C11 atomics on the GCC __atomic builtins, which bic c2bi writes as
 * std.crt atomics (sequentially consistent, objects of up to 8 bytes).
 * _Atomic itself is accepted and dropped: plain reads and writes of an
 * _Atomic object are single accesses, but ++ and op= on one are not
 * atomic; use atomic_fetch_add and the others. */
#include <stddef.h>
#include <stdint.h>
typedef enum memory_order {
    memory_order_relaxed = 0,
    memory_order_consume = 1,
    memory_order_acquire = 2,
    memory_order_release = 3,
    memory_order_acq_rel = 4,
    memory_order_seq_cst = 5
} memory_order;
#define __ATOMIC_RELAXED 0
#define __ATOMIC_CONSUME 1
#define __ATOMIC_ACQUIRE 2
#define __ATOMIC_RELEASE 3
#define __ATOMIC_ACQ_REL 4
#define __ATOMIC_SEQ_CST 5
#define ATOMIC_BOOL_LOCK_FREE 2
#define ATOMIC_CHAR_LOCK_FREE 2
#define ATOMIC_SHORT_LOCK_FREE 2
#define ATOMIC_INT_LOCK_FREE 2
#define ATOMIC_LONG_LOCK_FREE 2
#define ATOMIC_LLONG_LOCK_FREE 2
#define ATOMIC_POINTER_LOCK_FREE 2
typedef _Bool atomic_bool;
typedef char atomic_char;
typedef signed char atomic_schar;
typedef unsigned char atomic_uchar;
typedef short atomic_short;
typedef unsigned short atomic_ushort;
typedef int atomic_int;
typedef unsigned int atomic_uint;
typedef long atomic_long;
typedef unsigned long atomic_ulong;
typedef long long atomic_llong;
typedef unsigned long long atomic_ullong;
typedef int8_t atomic_int_least8_t;
typedef uint8_t atomic_uint_least8_t;
typedef int16_t atomic_int_least16_t;
typedef uint16_t atomic_uint_least16_t;
typedef int32_t atomic_int_least32_t;
typedef uint32_t atomic_uint_least32_t;
typedef int64_t atomic_int_least64_t;
typedef uint64_t atomic_uint_least64_t;
typedef intptr_t atomic_intptr_t;
typedef uintptr_t atomic_uintptr_t;
typedef size_t atomic_size_t;
typedef ptrdiff_t atomic_ptrdiff_t;
typedef intmax_t atomic_intmax_t;
typedef uintmax_t atomic_uintmax_t;
typedef struct atomic_flag { _Bool _Value; } atomic_flag;
#define ATOMIC_FLAG_INIT { 0 }
#define ATOMIC_VAR_INIT(v) (v)
#define kill_dependency(y) (y)
#define atomic_init(obj, v) ((void)(*(obj) = (v)))
#define atomic_is_lock_free(obj) (sizeof(*(obj)) <= 8)
#define atomic_thread_fence(o) __atomic_thread_fence(o)
#define atomic_signal_fence(o) __atomic_signal_fence(o)
#define atomic_load(obj) __atomic_load_n(obj, __ATOMIC_SEQ_CST)
#define atomic_load_explicit(obj, o) __atomic_load_n(obj, o)
#define atomic_store(obj, v) __atomic_store_n(obj, v, __ATOMIC_SEQ_CST)
#define atomic_store_explicit(obj, v, o) __atomic_store_n(obj, v, o)
#define atomic_exchange(obj, v) __atomic_exchange_n(obj, v, __ATOMIC_SEQ_CST)
#define atomic_exchange_explicit(obj, v, o) __atomic_exchange_n(obj, v, o)
#define atomic_compare_exchange_strong(obj, e, d) __atomic_compare_exchange_n(obj, e, d, 0, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST)
#define atomic_compare_exchange_strong_explicit(obj, e, d, s, f) __atomic_compare_exchange_n(obj, e, d, 0, s, f)
#define atomic_compare_exchange_weak(obj, e, d) __atomic_compare_exchange_n(obj, e, d, 1, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST)
#define atomic_compare_exchange_weak_explicit(obj, e, d, s, f) __atomic_compare_exchange_n(obj, e, d, 1, s, f)
#define atomic_fetch_add(obj, v) __atomic_fetch_add(obj, v, __ATOMIC_SEQ_CST)
#define atomic_fetch_add_explicit(obj, v, o) __atomic_fetch_add(obj, v, o)
#define atomic_fetch_sub(obj, v) __atomic_fetch_sub(obj, v, __ATOMIC_SEQ_CST)
#define atomic_fetch_sub_explicit(obj, v, o) __atomic_fetch_sub(obj, v, o)
#define atomic_fetch_or(obj, v) __atomic_fetch_or(obj, v, __ATOMIC_SEQ_CST)
#define atomic_fetch_or_explicit(obj, v, o) __atomic_fetch_or(obj, v, o)
#define atomic_fetch_xor(obj, v) __atomic_fetch_xor(obj, v, __ATOMIC_SEQ_CST)
#define atomic_fetch_xor_explicit(obj, v, o) __atomic_fetch_xor(obj, v, o)
#define atomic_fetch_and(obj, v) __atomic_fetch_and(obj, v, __ATOMIC_SEQ_CST)
#define atomic_fetch_and_explicit(obj, v, o) __atomic_fetch_and(obj, v, o)
#define atomic_flag_test_and_set(f) __atomic_test_and_set(&(f)->_Value, __ATOMIC_SEQ_CST)
#define atomic_flag_test_and_set_explicit(f, o) __atomic_test_and_set(&(f)->_Value, o)
#define atomic_flag_clear(f) __atomic_clear(&(f)->_Value, __ATOMIC_SEQ_CST)
#define atomic_flag_clear_explicit(f, o) __atomic_clear(&(f)->_Value, o)
#endif
