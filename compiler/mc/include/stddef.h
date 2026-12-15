/* bic transpile --lang c: freestanding headers for the Bismuth C runtime (mc.crt). */
#ifndef _MC_STDDEF_H
#define _MC_STDDEF_H
typedef unsigned long size_t;
typedef long ptrdiff_t;
typedef long ssize_t;
typedef int wchar_t;
typedef long max_align_t;
#define NULL ((void *)0)
#define offsetof(type, member) __builtin_offsetof(type, member)
#endif
