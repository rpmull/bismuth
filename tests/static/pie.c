/* pie.c: built without -fPIC, its reference to stderr (a variable libc
 * defines) needs a copy relocation, which bic does not make: linking it is
 * an error that says to build with -fPIC. */
#include <stdio.h>
int add3(int a, int b, int c) { fputs("pie\n", stderr); return a + b + c; }
