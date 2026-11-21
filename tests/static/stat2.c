/* stat2.c: the second member of libstat.a; it calls into stat1.c, and is
 * built with -fcommon so shared_count is a common symbol. */
extern int bump(void);
int shared_count;

int bump_twice(void) {
    bump();
    return bump() * 100 + shared_count;
}
