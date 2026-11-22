// A compute shader run two ways: on the CPU (main calls crunch once per
// invocation; bic run, and bic run --interp) and on the GPU (tests/rt_gpu.bi
// compiles crunch to SPIR-V and dispatches it through Vulkan). Both print
// the output buffers in vkcompute's format and the test compares them.

struct Params {
    f32 scale;
    i32 count;
    f32 bias;
    u32 mask;
}

struct Item {
    vec4 a;
    vec4 b;
}

fn falloff(f32 d) : f32 { 1.0 / (1.0 + d * d) }

// classify counts positive components minus those below -1.
fn classify(vec4 v) : i32 {
    var n = 0;
    for k in 0..4 {
        let c = k == 0 ? v.x : (k == 1 ? v.y : (k == 2 ? v.z : v.w));
        if c > 0.0 {
            n += 1;
        } else if c < -1.0 {
            n -= 1;
        }
    }
    i32(n)
}

fn rotate(vec2 p, f32 a) : vec2 {
    let c = cos(a.rad);
    let s = sin(a.rad);
    vec2(p.x * c - p.y * s, p.x * s + p.y * c)
}

@compute(8)
fn crunch(@globalId ivec3 id, @uniform Params p, view Slice<Item> items, MutSlice<vec4> out, MutSlice<i32> counts) {
    let i = int(id.x);
    if i >= int(p.count) { return; }
    let it = items[i];
    let m = mat4.translate(it.a.xyz) * mat4.scale(vec3(p.scale));
    let t = m * it.b;
    let r = rotate(it.a.xy, it.b.w);
    let d = it.a.xyz.distance(it.b.xyz);
    var acc = vec4(0.0);
    var k = 0;
    while k < 3 {
        acc = acc + vec4(r, falloff(d + f32(k)), f32(k) * p.bias);
        k += 1;
    }
    let sel = i % 3 == 0 ? t : acc;
    out[i] = sel + vec4(it.a.lengthSq().sqrt().min(5.0), fract(it.b.y * 1.5), it.a.clamp(vec4(-1.0), vec4(1.0)).z, abs(it.b.x));
    counts[i] = classify(it.a) * 100 + classify(t) + i32(u32(i) & p.mask);
}

// ramp is vkcompute's fill: 32-bit word k of a buffer.
fn ramp(int k) : f32 { f32(k % 17) * 0.25 - 2.0 }

fn main() {
    let n = 37;
    var items = List<Item>();
    var out = List<vec4>();
    var counts = List<i32>();
    for j in 0..n {
        let k = j * 8;
        ref items.push(Item {
            a: vec4(ramp(k), ramp(k + 1), ramp(k + 2), ramp(k + 3)),
            b: vec4(ramp(k + 4), ramp(k + 5), ramp(k + 6), ramp(k + 7)),
        });
        ref out.push(vec4(0.0));
        ref counts.push(0);
    }
    let p = Params { scale: 1.5, count: 37, bias: -0.25, mask: 0x5A };
    for i in 0..n {
        crunch(ivec3(i32(i), 0, 0), p, items.asSlice(), out.asMutSlice(), counts.asMutSlice());
    }
    print("binding 2:");
    for v in out {
        print("{v.x}");
        print("{v.y}");
        print("{v.z}");
        print("{v.w}");
    }
    print("binding 3:");
    for c in counts { print("{c}"); }
}
