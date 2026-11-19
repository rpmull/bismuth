// Virtual calls through hand-written vtables (what C++ virtual compiles to).
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

typedef struct Comp Comp;
typedef struct { void (*update)(Comp *, int64_t); } VTable;
struct Comp { const VTable *vt; int64_t state; int64_t rate; };

static void adder(Comp *c, int64_t t) { c->state += t; }
static void mixer(Comp *c, int64_t t) { c->state ^= t * 3; }
static void hasher(Comp *c, int64_t t) { c->state = (c->state * 31 + t) & 0xFFFFFFFF; }
static void decay(Comp *c, int64_t t) { (void)t; c->state -= c->rate; }
static const VTable vts[4] = {{adder}, {mixer}, {hasher}, {decay}};

int main(void) {
    enum { N = 1000 };
    Comp *comps[N];
    int64_t seed = 12345;
    for (int i = 0; i < N; i++) {
        seed = (seed * 1103515245 + 12345) & 0x7FFFFFFF;
        int k = (int)((seed >> 16) % 4);
        Comp *c = malloc(sizeof *c);
        c->vt = &vts[k];
        c->state = i;
        c->rate = 7;
        comps[i] = c;
    }
    for (int64_t t = 0; t < 20000; t++)
        for (int i = 0; i < N; i++)
            comps[i]->vt->update(comps[i], t);
    int64_t sum = 0;
    for (int i = 0; i < N; i++) {
        sum += comps[i]->state;
        free(comps[i]);
    }
    printf("%lld\n", (long long)sum);
    return 0;
}
