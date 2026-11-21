#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
typedef struct { float x, y, z; } vec3;
typedef struct { vec3 pos, vel; } Particle;
static vec3 add(vec3 a, vec3 b) { return (vec3){ a.x + b.x, a.y + b.y, a.z + b.z }; }
static vec3 scale(vec3 a, float s) { return (vec3){ a.x * s, a.y * s, a.z * s }; }
static float dot(vec3 a, vec3 b) { return a.x * b.x + a.y * b.y + a.z * b.z; }
static float rnd(uint64_t *s) {
    *s ^= *s << 13; *s ^= *s >> 7; *s ^= *s << 17;
    return (float)(int64_t)(*s >> 40) / 16777216.0f;
}
int main(void) {
    int n = 4096;
    uint64_t s = 88172645463325252ULL;
    Particle *ps = malloc(sizeof(Particle) * n);
    for (int i = 0; i < n; i++) {
        float px = rnd(&s) * 20.0f - 10.0f;
        float py = rnd(&s) * 20.0f;
        float pz = rnd(&s) * 20.0f - 10.0f;
        float vx = rnd(&s) * 10.0f - 5.0f;
        float vy = rnd(&s) * 10.0f - 5.0f;
        float vz = rnd(&s) * 10.0f - 5.0f;
        ps[i] = (Particle){ { px, py, pz }, { vx, vy, vz } };
    }
    vec3 gravity = { 0, -9.8f, 0 };
    float dt = 0.002f, damping = 0.9995f, bounce = 0.8f;
    long bounces = 0;
    for (int step = 0; step < 8000; step++) {
        for (int i = 0; i < n; i++) {
            Particle *p = &ps[i];
            p->vel = scale(add(p->vel, scale(gravity, dt)), damping);
            p->pos = add(p->pos, scale(p->vel, dt));
            if (p->pos.y < 0.0f) {
                p->pos.y = -p->pos.y;
                p->vel.y = -p->vel.y * bounce;
                bounces++;
            }
        }
    }
    double sx = 0.0, sy = 0.0, sz = 0.0, ke = 0.0;
    for (int i = 0; i < n; i++) {
        sx += (double)ps[i].pos.x;
        sy += (double)ps[i].pos.y;
        sz += (double)ps[i].pos.z;
        ke += (double)dot(ps[i].vel, ps[i].vel);
    }
    printf("%.4f %.4f %.4f %.4f %ld\n", sx, sy, sz, ke, bounces);
    return 0;
}
