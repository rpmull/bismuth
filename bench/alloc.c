#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define WORKERS 8
#define ROUNDS 200000
#define WINDOW 512
#define SEND_EVERY 16
typedef struct { char *p; long len, cap; } Str;
typedef struct { long *p; long len, cap; } Ints;
typedef struct Batch { Str *strs; long ns, cs; Ints *lists; long nl, cl; struct Batch *next; } Batch;
typedef struct { pthread_mutex_t mu; pthread_cond_t cv; Batch *head, *tail; int closed; } Chan;
static uint64_t rnext(uint64_t *s){ *s^=*s>>12; *s^=*s<<25; *s^=*s>>27; return (*s*0x2545f4914f6cdd1dULL)>>33; }
static long size(uint64_t *r){ long k=rnext(r)%100; if(k<70) return 8+rnext(r)%56; if(k<97) return 64+rnext(r)%960; return 4096+rnext(r)%28672; }
static void sput(Str *s, const char *x, long n){ if(s->len+n+1>s->cap){ long c=s->cap?s->cap*2:16; while(c<s->len+n+1) c*=2; s->p=realloc(s->p,c); s->cap=c; } memcpy(s->p+s->len,x,n); s->len+=n; s->p[s->len]=0; }
static Str makeStr(uint64_t *r, long i){ long n=size(r); Str s={0,0,0}; char b[32]; int k=snprintf(b,32,"w%ld:",i); sput(&s,b,k); while(s.len<n) sput(&s,"abcdefghijklmnopqrstuvwxyz0123456789",36); return s; }
static Ints makeList(uint64_t *r){ long n=1+rnext(r)%200; Ints l={0,0,0}; for(long i=0;i<n;i++){ if(l.len==l.cap){ l.cap=l.cap?l.cap*2:4; l.p=realloc(l.p,l.cap*sizeof(long)); } l.p[l.len++]=i; } return l; }
static void freeBatch(Batch *b){ for(long i=0;i<b->ns;i++) free(b->strs[i].p); for(long i=0;i<b->nl;i++) free(b->lists[i].p); free(b->strs); free(b->lists); free(b); }
static Batch *newBatch(void){ return calloc(1,sizeof(Batch)); }
static void send(Chan *c, Batch *b){ pthread_mutex_lock(&c->mu); if(c->tail) c->tail->next=b; else c->head=b; c->tail=b; pthread_cond_broadcast(&c->cv); pthread_mutex_unlock(&c->mu); }
static Batch *recv(Chan *c, int wait){ pthread_mutex_lock(&c->mu); while(wait && !c->head && !c->closed) pthread_cond_wait(&c->cv,&c->mu); Batch *b=c->head; if(b){ c->head=b->next; if(!c->head) c->tail=0; } pthread_mutex_unlock(&c->mu); return b; }
static void closeChan(Chan *c){ pthread_mutex_lock(&c->mu); c->closed=1; pthread_cond_broadcast(&c->cv); pthread_mutex_unlock(&c->mu); }
static Chan chans[WORKERS];
static long sums[WORKERS];
static void *worker(void *arg){
    long id=(long)arg; uint64_t r=(uint64_t)(id+1)*0x9e3779b97f4a7c15ULL; long sum=0;
    Str window[WINDOW]; long nw=0; Ints lists[64]; long nl=0; Batch *batch=newBatch();
    Chan *in=&chans[id], *out=&chans[(id+1)%WORKERS];
    for(long round=0;round<ROUNDS;round++){
        Str s=makeStr(&r,round); sum+=s.len;
        if(nw<WINDOW) window[nw++]=s; else { long at=rnext(&r)%WINDOW; free(window[at].p); window[at]=s; }
        Ints l=makeList(&r); sum+=l.len;
        if(round%3==0){ if(batch->nl==batch->cl){ batch->cl=batch->cl?batch->cl*2:4; batch->lists=realloc(batch->lists,batch->cl*sizeof(Ints)); } batch->lists[batch->nl++]=l; }
        else if(nl<64) lists[nl++]=l; else { long at=rnext(&r)%64; free(lists[at].p); lists[at]=l; }
        char t[48]; sum+=snprintf(t,48,"tmp-%ld-%ld",round,id);
        Str bs=makeStr(&r,id);
        if(batch->ns==batch->cs){ batch->cs=batch->cs?batch->cs*2:4; batch->strs=realloc(batch->strs,batch->cs*sizeof(Str)); } batch->strs[batch->ns++]=bs;
        if(round%SEND_EVERY==SEND_EVERY-1){ send(out,batch); batch=newBatch(); }
        Batch *got; while((got=recv(in,0))){ sum+=got->ns; freeBatch(got); }
    }
    closeChan(out);
    Batch *got; while((got=recv(in,1))){ sum+=got->ns; freeBatch(got); }
    for(long i=0;i<nw;i++) free(window[i].p);
    for(long i=0;i<nl;i++) free(lists[i].p);
    freeBatch(batch);
    sums[id]=sum; return 0;
}
int main(){
    pthread_t th[WORKERS];
    for(int i=0;i<WORKERS;i++){ pthread_mutex_init(&chans[i].mu,0); pthread_cond_init(&chans[i].cv,0); }
    for(long i=0;i<WORKERS;i++) pthread_create(&th[i],0,worker,(void*)i);
    long total=0; for(int i=0;i<WORKERS;i++){ pthread_join(th[i],0); total+=sums[i]; }
    printf("%ld\n",total);
}
