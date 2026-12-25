/* A hash of each math function's results over special values and random
 * inputs, to compare one libm with another:
 *
 *   zig cc -target x86_64-linux-musl -static -O1 -fno-builtin -w check.c -o musl -lm
 *   cc -O1 -fno-builtin -w check.c libm-work/libm.c libm-work/shim.c -o ours -lm
 *
 * must print the same (libm-work is genlibm.py's). With -DBI -DN=5000 the
 * first writes tests/uefi/libmhashes.bi, which libmcases.bi compares the
 * Bismuth functions with on UEFI. */
#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include "decl.h"
static uint64_t s;
static uint64_t rnd(void){ s+=0x9e3779b97f4a7c15ull; uint64_t z=s; z=(z^(z>>30))*0xbf58476d1ce4e5b9ull; z=(z^(z>>27))*0x94d049bb133111ebull; return z^(z>>31);}
static double D(uint64_t u){double d;memcpy(&d,&u,8);return d;}
static uint64_t U(double d){uint64_t u;if(d!=d)return 0x7ff8000000000000ull;memcpy(&u,&d,8);return u;}
static float F(uint32_t u){float d;memcpy(&d,&u,4);return d;}
static uint32_t V(float d){uint32_t u;if(d!=d)return 0x7fc00000u;memcpy(&u,&d,4);return u;}
/* class k: 0 all bits, 1 |x| in 2^-30..2^2, 2 in 2^-4..2^12, 3 small integers and halves, 4 near 1, 5 huge */
static double gen(int k){ uint64_t r=rnd(); uint64_t m=r&0x800fffffffffffffull; uint64_t e=(rnd()>>32);
 switch(k){case 0:return D(r);case 1:return D(m|(1023-30+e%32)<<52);case 2:return D(m|(1023-4+e%16)<<52);
 case 3:return (double)((int64_t)(r%4097)-2048)*0.5;case 4:return D(0x3ff0000000000000ull+(int64_t)(r>>20)-(1ll<<43));default:return D(m|(1023+40+e%900)<<52);}}
static float genf(int k){ uint64_t r=rnd(); uint32_t m=(uint32_t)r&0x807fffffu; uint32_t e=(uint32_t)(rnd()>>32);
 switch(k){case 0:return F((uint32_t)r);case 1:return F(m|(127-30+e%32)<<23);case 2:return F(m|(127-4+e%12)<<23);
 case 3:return (float)((int32_t)(r%4097)-2048)*0.5f;case 4:return F(0x3f800000u+(uint32_t)(r>>44)-(1u<<19));default:return F(m|(127+20+e%100)<<23);}}
static const double sp[]={0.0,-0.0,1,-1,0.5,-0.5,2,-2,3,10,1e10,1e17,1e300,-1e300,709.7,709.79,-745.2,-746,1023.5,1024,-1074,-1075.5,0x1p-1022,0x1p-1074,-0x1p-1074,0x1.fffffffffffffp1023,1e-8,0.7853981633974483,1.5707963267948966,3.141592653589793,6.283185307179586,22.0,1e22,4503599627370495.5,9007199254740993.0,0.3333333333333333,-3,-7};
#define NS (int)(sizeof sp/sizeof sp[0])
static uint64_t h; static void mix(uint64_t v){ h=(h^v)*0x100000001b3ull; h^=h>>29; }
#ifndef N
#define N 200000
#endif
static void out(const char *f,int k){
#ifdef BI
 printf(k<0?"    0x%016llx,":k<5?" 0x%016llx,":" 0x%016llx, // %s\n",(unsigned long long)h,f);
#else
 printf("%s %d %016llx\n",f,k,(unsigned long long)h);
#endif
}
#define ONE(f) for(int k=-1;k<6;k++){ h=0; s=1234+k; if(k<0){ for(int i=0;i<NS+2;i++){ double x=i<NS?sp[i]:D(i==NS?0x7ff0000000000000ull:0xfff0000000000000ull); mix(U(f(x))); if(VERB)printf("  %s %016llx = %016llx\n",#f,(unsigned long long)U(x),(unsigned long long)U(f(x)));} } else for(int i=0;i<N;i++) mix(U(f(gen(k)))); out(#f,k);}
#define TWO(f) for(int k=-1;k<6;k++){ h=0; s=1234+k; if(k<0){ for(int i=0;i<NS+2;i++)for(int j=0;j<NS+2;j++){ double x=i<NS?sp[i]:D(i==NS?0x7ff0000000000000ull:0xfff0000000000000ull),y=j<NS?sp[j]:D(j==NS?0x7ff0000000000000ull:0xfff0000000000000ull); mix(U(f(x,y)));} } else for(int i=0;i<N;i++){ double x=gen(k); double y=gen(i&1?k:2); mix(U(f(x,y)));} out(#f,k);}
#define ONEF(f) for(int k=-1;k<6;k++){ h=0; s=1234+k; if(k<0){ for(int i=0;i<NS+2;i++){ float x=i<NS?(float)sp[i]:F(i==NS?0x7f800000u:0xff800000u); mix(V(f(x)));} } else for(int i=0;i<N;i++) mix(V(f(genf(k)))); out(#f,k);}
#define TWOF(f) for(int k=-1;k<6;k++){ h=0; s=1234+k; if(k<0){ for(int i=0;i<NS+2;i++)for(int j=0;j<NS+2;j++){ float x=i<NS?(float)sp[i]:F(i==NS?0x7f800000u:0xff800000u),y=j<NS?(float)sp[j]:F(j==NS?0x7f800000u:0xff800000u); mix(V(f(x,y)));} } else for(int i=0;i<N;i++){ float x=genf(k); float y=genf(i&1?k:2); mix(V(f(x,y)));} out(#f,k);}
#ifndef VERB
#define VERB 0
#endif
int main(void){
#ifdef BI
 printf("// The hashes of musl 1.2.5's math functions (tools/libm/check.c -DBI); DO NOT EDIT.\nconst INPUTS = %d;\n\nconst [294]u64 HASHES = [\n",N);
#endif
#include "calls.h"
#ifdef BI
 printf("];\n");
#endif
 return 0; }
