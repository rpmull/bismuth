/* unused.c: a member of libstat.a that nothing needs, so it is not linked;
 * if it were, the program could not start (not_defined_anywhere is in no
 * library). */
extern int not_defined_anywhere(void);
int unused_member(void) { return not_defined_anywhere(); }
