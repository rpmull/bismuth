#include <stdio.h>
#include <stdint.h>
#include <math.h>
typedef struct { float x, y, z; } vec3;
typedef struct { vec3 center; float radius; vec3 color; float refl; } Sphere;
typedef struct { float t; int idx; } Hit; /* idx: a sphere, -2 the floor plane, -1 nothing */
static vec3 v3(float x, float y, float z) { return (vec3){ x, y, z }; }
static vec3 add(vec3 a, vec3 b) { return v3(a.x + b.x, a.y + b.y, a.z + b.z); }
static vec3 sub(vec3 a, vec3 b) { return v3(a.x - b.x, a.y - b.y, a.z - b.z); }
static vec3 mul(vec3 a, float s) { return v3(a.x * s, a.y * s, a.z * s); }
static vec3 dvs(vec3 a, float s) { return v3(a.x / s, a.y / s, a.z / s); }
static float dot(vec3 a, vec3 b) { return a.x * b.x + a.y * b.y + a.z * b.z; }
static vec3 normalized(vec3 a) { float l = sqrtf(dot(a, a)); return l > 0.0f ? dvs(a, l) : a; }
static float sphereT(const Sphere *s, vec3 o, vec3 d) {
    vec3 oc = sub(o, s->center);
    float b = dot(oc, d);
    float c = dot(oc, oc) - s->radius * s->radius;
    float disc = b * b - c;
    if (disc < 0.0f) return -1.0f;
    float sq = sqrtf(disc);
    float t = -b - sq;
    if (t < 0.001f) t = -b + sq;
    return t;
}
static Hit nearest(const Sphere *ss, int n, vec3 o, vec3 d) {
    Hit h = { 1.0e30f, -1 };
    if (d.y < 0.0f) {
        float t = -o.y / d.y;
        if (t > 0.001f) h = (Hit){ t, -2 };
    }
    for (int i = 0; i < n; i++) {
        float t = sphereT(&ss[i], o, d);
        if (t > 0.001f && t < h.t) h = (Hit){ t, i };
    }
    return h;
}
static int occluded(const Sphere *ss, int n, vec3 o, vec3 d) {
    for (int i = 0; i < n; i++)
        if (sphereT(&ss[i], o, d) > 0.001f) return 1;
    return 0;
}
static float clamp01(float x) { return x < 0.0f ? 0.0f : (x > 1.0f ? 1.0f : x); }
static vec3 trace(const Sphere *ss, int n, vec3 light, vec3 o, vec3 d) {
    vec3 col = v3(0, 0, 0);
    float weight = 1.0f;
    for (int bounce = 0; bounce < 4; bounce++) {
        Hit h = nearest(ss, n, o, d);
        if (h.idx == -1) {
            vec3 sky = mul(v3(0.5f, 0.7f, 1.0f), d.y * 0.5f + 0.5f);
            col = add(col, mul(sky, weight));
            break;
        }
        vec3 p = add(o, mul(d, h.t));
        vec3 nrm = v3(0, 1, 0);
        vec3 color = v3(0.8f, 0.8f, 0.8f);
        float refl = 0.3f;
        if (h.idx == -2) {
            long cx = (long)floorf(p.x);
            long cz = (long)floorf(p.z);
            if (((cx + cz) & 1) != 0) color = v3(0.2f, 0.2f, 0.2f);
        } else {
            Sphere s = ss[h.idx];
            nrm = dvs(sub(p, s.center), s.radius);
            color = s.color;
            refl = s.refl;
        }
        vec3 q = add(p, mul(nrm, 0.001f));
        float lambert = dot(nrm, light);
        if (lambert < 0.0f) lambert = 0.0f;
        if (lambert > 0.0f && occluded(ss, n, q, light)) lambert = 0.0f;
        vec3 shade = mul(color, 0.1f + 0.9f * lambert);
        col = add(col, mul(shade, weight * (1.0f - refl)));
        weight = weight * refl;
        if (weight < 0.01f) break;
        d = normalized(sub(d, mul(nrm, 2.0f * dot(d, nrm))));
        o = q;
    }
    return col;
}
int main(void) {
    int w = 384, h = 384;
    Sphere ss[11];
    int n = 0;
    for (int gz = 0; gz < 3; gz++)
        for (int gx = 0; gx < 3; gx++) {
            int k = gz * 3 + gx;
            vec3 c = v3(0.3f + 0.2f * (float)gx, 0.3f + 0.2f * (float)gz, 0.9f - 0.15f * (float)(k % 4));
            ss[n++] = (Sphere){ v3((float)gx * 2.0f - 2.0f, 0.5f, -4.0f - (float)gz * 2.5f), 0.5f, c, 0.1f * (float)(k % 3) };
        }
    ss[n++] = (Sphere){ v3(0.0f, 1.5f, -12.0f), 1.5f, v3(0.9f, 0.9f, 0.9f), 0.8f };
    ss[n++] = (Sphere){ v3(-3.5f, 1.0f, -9.0f), 1.0f, v3(0.9f, 0.3f, 0.2f), 0.4f };
    vec3 light = normalized(v3(1.0f, 2.0f, 1.0f));
    vec3 eye = v3(0.0f, 1.5f, 2.0f);
    uint64_t hash = 0;
    long total = 0;
    for (int py = 0; py < h; py++)
        for (int px = 0; px < w; px++) {
            vec3 sum = v3(0, 0, 0);
            for (int sy = 0; sy < 2; sy++)
                for (int sx = 0; sx < 2; sx++) {
                    float u = ((float)px + ((float)sx + 0.5f) * 0.5f) / (float)w * 2.0f - 1.0f;
                    float v = 1.0f - ((float)py + ((float)sy + 0.5f) * 0.5f) / (float)h * 2.0f;
                    vec3 d = normalized(v3(u, v - 0.2f, -1.5f));
                    sum = add(sum, trace(ss, n, light, eye, d));
                }
            vec3 c = mul(sum, 0.25f);
            long r = (long)(clamp01(c.x) * 255.0f + 0.5f);
            long g = (long)(clamp01(c.y) * 255.0f + 0.5f);
            long b = (long)(clamp01(c.z) * 255.0f + 0.5f);
            hash = hash * 31 + (uint64_t)r;
            hash = hash * 31 + (uint64_t)g;
            hash = hash * 31 + (uint64_t)b;
            total += r + g + b;
        }
    printf("%ld %lu\n", total, hash);
    return 0;
}
