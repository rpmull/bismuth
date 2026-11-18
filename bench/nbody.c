#include <stdio.h>
#include <math.h>
typedef struct { float x, y, z; } vec3;
typedef struct { vec3 pos, vel; float mass; } Body;
static float dot(vec3 a, vec3 b) { return a.x*b.x + a.y*b.y + a.z*b.z; }
static float energy(Body *bs, int n) {
    float e = 0;
    for (int i = 0; i < n; i++) {
        e += 0.5f * bs[i].mass * dot(bs[i].vel, bs[i].vel);
        for (int j = i + 1; j < n; j++) {
            vec3 d = { bs[i].pos.x - bs[j].pos.x, bs[i].pos.y - bs[j].pos.y, bs[i].pos.z - bs[j].pos.z };
            e -= bs[i].mass * bs[j].mass / sqrtf(dot(d, d));
        }
    }
    return e;
}
static void step(Body *bs, int n, float dt) {
    for (int i = 0; i < n; i++)
        for (int j = i + 1; j < n; j++) {
            vec3 d = { bs[i].pos.x - bs[j].pos.x, bs[i].pos.y - bs[j].pos.y, bs[i].pos.z - bs[j].pos.z };
            float d2 = dot(d, d);
            float mag = dt / (d2 * sqrtf(d2));
            float mi = bs[i].mass, mj = bs[j].mass;
            bs[i].vel.x -= d.x * (mj * mag); bs[i].vel.y -= d.y * (mj * mag); bs[i].vel.z -= d.z * (mj * mag);
            bs[j].vel.x += d.x * (mi * mag); bs[j].vel.y += d.y * (mi * mag); bs[j].vel.z += d.z * (mi * mag);
        }
    for (int i = 0; i < n; i++) { bs[i].pos.x += bs[i].vel.x * dt; bs[i].pos.y += bs[i].vel.y * dt; bs[i].pos.z += bs[i].vel.z * dt; }
}
int main(void) {
    Body bs[5];
    for (int k = 0; k < 5; k++) {
        float f = k;
        bs[k] = (Body){ { f, f * 0.5f, -f }, { 0.01f * f, 0, 0.02f }, 1.0f + f * 0.1f };
    }
    printf("%.6f\n", energy(bs, 5));
    for (int s = 0; s < 5000000; s++) step(bs, 5, 0.001f);
    printf("%.6f\n", energy(bs, 5));
    return 0;
}
