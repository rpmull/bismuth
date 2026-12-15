#include <errno.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
void __mc_assert_fail(const char *e,const char *f,int l,const char *fn){fprintf(stderr,"%s:%d: %s: assert %s\n",f,l,fn,e);abort();}
int __mc_isnan(double x){return isnan(x);} int __mc_isinf(double x){return isinf(x);}
int __mc_isfinite(double x){return isfinite(x);} int __mc_signbit(double x){return signbit(x)!=0;}
int __mc_fpclassify(double x){return fpclassify(x);}
int *__mc_errno(void){return &errno;}
