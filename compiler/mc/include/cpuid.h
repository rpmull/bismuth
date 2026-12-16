#ifndef _MC_CPUID_H
#define _MC_CPUID_H
/* No CPUID: every leaf reads as zero, so code finds no CPU features and
 * takes its portable paths. */
#define __cpuid(level, a, b, c, d) ((void)(level), (a) = 0, (b) = 0, (c) = 0, (d) = 0)
#define __cpuid_count(level, count, a, b, c, d) ((void)(level), (void)(count), (a) = 0, (b) = 0, (c) = 0, (d) = 0)
static inline unsigned int __get_cpuid_max(unsigned int ext, unsigned int *sig) { (void)ext; if (sig) *sig = 0; return 0; }
static inline int __get_cpuid(unsigned int leaf, unsigned int *a, unsigned int *b, unsigned int *c, unsigned int *d) {
    (void)leaf; *a = *b = *c = *d = 0; return 0;
}
static inline int __get_cpuid_count(unsigned int leaf, unsigned int sub, unsigned int *a, unsigned int *b, unsigned int *c, unsigned int *d) {
    (void)leaf; (void)sub; *a = *b = *c = *d = 0; return 0;
}
#endif
