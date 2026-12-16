#ifndef _MC_ASSERT_H
#define _MC_ASSERT_H
void __mc_assert_fail(const char *expr, const char *file, int line, const char *fn);
#ifndef __cplusplus
#define static_assert _Static_assert
#endif
#endif
#undef assert
#ifdef NDEBUG
#define assert(e) ((void)0)
#else
#define assert(e) ((e) ? (void)0 : __mc_assert_fail(#e, __FILE__, __LINE__, __func__))
#endif
