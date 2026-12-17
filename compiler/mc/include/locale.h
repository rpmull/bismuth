#ifndef _MC_LOCALE_H
#define _MC_LOCALE_H
/* Only the "C" locale. */
#include <stddef.h>
#define LC_CTYPE 0
#define LC_NUMERIC 1
#define LC_TIME 2
#define LC_COLLATE 3
#define LC_MONETARY 4
#define LC_MESSAGES 5
#define LC_ALL 6
#define LC_CTYPE_MASK (1 << LC_CTYPE)
#define LC_NUMERIC_MASK (1 << LC_NUMERIC)
#define LC_ALL_MASK 0x1fbf
typedef void *locale_t;
#define LC_GLOBAL_LOCALE ((locale_t)-1L)
struct lconv {
    char *decimal_point; char *thousands_sep; char *grouping; char *int_curr_symbol;
    char *currency_symbol; char *mon_decimal_point; char *mon_thousands_sep; char *mon_grouping;
    char *positive_sign; char *negative_sign; char int_frac_digits; char frac_digits;
    char p_cs_precedes; char p_sep_by_space; char n_cs_precedes; char n_sep_by_space;
    char p_sign_posn; char n_sign_posn;
};
static inline char *setlocale(int cat, const char *name) { (void)cat; (void)name; return (char *)"C"; }
static inline struct lconv *localeconv(void) {
    static struct lconv c = { (char *)".", (char *)"", (char *)"" };
    return &c;
}
static inline locale_t newlocale(int mask, const char *name, locale_t base) { (void)mask; (void)name; (void)base; return (locale_t)1L; }
static inline locale_t duplocale(locale_t l) { return l; }
static inline void freelocale(locale_t l) { (void)l; }
static inline locale_t uselocale(locale_t l) { (void)l; return LC_GLOBAL_LOCALE; }
double strtod(const char *s, char **end);
static inline double strtod_l(const char *s, char **end, locale_t l) { (void)l; return strtod(s, end); }
static inline float strtof_l(const char *s, char **end, locale_t l) { (void)l; return (float)strtod(s, end); }
#endif
