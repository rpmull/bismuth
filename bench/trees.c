#include <stdio.h>
#include <stdlib.h>
typedef struct N { struct N *l, *r; } N;
static N* make(int d){ N* n=malloc(sizeof(N)); if(d==0){n->l=n->r=0;} else {n->l=make(d-1); n->r=make(d-1);} return n; }
static long check(N* n){ long c=1; if(n->l) c+=check(n->l); if(n->r) c+=check(n->r); return c; }
static void fr(N* n){ if(!n) return; fr(n->l); fr(n->r); free(n); }
int main(){ long t=0; for(int i=0;i<40;i++){ N* x=make(16); t+=check(x); fr(x);} printf("%ld\n",t); }
