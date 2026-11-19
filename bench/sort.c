#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
static int cmp(const void*a,const void*b){long x=*(long*)a,y=*(long*)b;return x<y?-1:x>y;}
int main(void){long n=5000000;long*xs=malloc(n*8);uint64_t x=88172645463325252ULL;for(long i=0;i<n;i++){x^=x<<13;x^=x>>7;x^=x<<17;xs[i]=(long)(x>>20);}qsort(xs,n,8,cmp);uint64_t h=0;for(long i=0;i<n;i++)h=h*31+(uint64_t)xs[i];printf("%ld %ld %lu\n",xs[0],xs[n-1],h);return 0;}
