#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
static uint64_t hh(uint64_t x){x^=x>>33;x*=0xff51afd7ed558ccdULL;x^=x>>33;x*=0xc4ceb9fe1a85ec53ULL;x^=x>>33;return x;}
typedef struct{long *k,*v;unsigned char*u;long n,cap;}M;
static void ins(M*m,long k,long v){long mask=m->cap-1,i=hh(k)&mask;while(m->u[i]){if(m->k[i]==k){m->v[i]=v;return;}i=(i+1)&mask;}m->k[i]=k;m->v[i]=v;m->u[i]=1;m->n++;}
static void grow(M*m){M o=*m;long nc=m->cap?m->cap*2:8;m->k=malloc(nc*8);m->v=malloc(nc*8);m->u=calloc(nc,1);m->cap=nc;m->n=0;for(long i=0;i<o.cap;i++)if(o.u[i])ins(m,o.k[i],o.v[i]);free(o.k);free(o.v);free(o.u);}
static void set(M*m,long k,long v){if((m->n+1)*4>m->cap*3)grow(m);ins(m,k,v);}
static long* get(M*m,long k){if(!m->cap)return 0;long mask=m->cap-1,i=hh(k)&mask;while(m->u[i]){if(m->k[i]==k)return &m->v[i];i=(i+1)&mask;}return 0;}
int main(void){M m={0};long n=2000000;for(long i=0;i<n;i++)set(&m,i*7919%4000037,i);long s=0;for(long i=0;i<n*2;i++){long*p=get(&m,i);s+=p?*p:1;}printf("%ld %ld\n",m.n,s);return 0;}
