// A scalar on either side of a vector operator: 2.0 * v, 1.0 / v, 1.0 - v,
// 1.0 + v (literals and typed scalars), for float and integer vectors;
// each is one component-wise vector operation.

struct Money {
    int cents;
    fn opMul(self, int k) : Money { Money { cents: self.cents * k } }
    fn opRMul(self, int k) : Money { Money { cents: k * self.cents } }
}

fn scale(vec3 v, f32 s) : vec3 { s * v }
fn recip(vec4 v) : vec4 { 1.0 / v }

struct Tint { vec4 color; f32 k; }
struct Varyings { @position vec4 pos; vec3 n; }

// in a shader the scalar is splatted: native vector arithmetic
@fragment
fn tintFs(Varyings i, @uniform Tint t) : vec4 {
    let a = 2.0 * i.n + t.k * i.n;
    let b = 1.0 / (1.0 + i.n);
    let g = 3 * ivec2(i32(i.pos.x), 1);
    vec4(a + b, f32(g.x)) * (1.0 - t.color)
}

fn main() {
    let sh = core.shader(tintFs);
    print("{sh.name}: {sh.stage}, msl {sh.msl.contains(sh.entry)}, hlsl {sh.hlsl.contains(sh.entry)}, spirv {sh.spirv.len() > 0}");
    let out = tintFs(Varyings { pos: vec4(2.0, 0.0, 0.0, 1.0), n: vec3(1.0, 0.0, 3.0) }, Tint { color: vec4(0.5), k: 1.0 });
    print("{out}");
    let v = vec3(1.0, 2.0, 4.0);
    let f32 s = 2.0;
    print("{2.0 * v} {v * 2.0} {s * v} {2 * v}");
    print("{8.0 / v} {s / v} {1.0 - v} {1.0 + v} {-2.0 * v}");
    print("{0.5 * vec4(2.0, 4.0, 6.0, 8.0)} {1.0 / vec2(4.0, 8.0)} {1.0 - vec2(0.25, 0.5)}");
    let i32 k = 3;
    let iv = ivec2(2, 5);
    print("{k * iv} {2 * iv} {10 / iv} {1 - iv} {1 + iv} {2 * ivec3(1, 2, 3)} {12 / ivec3(1, 2, 3)}");
    print("{scale(v, 0.5)} {recip(vec4(1.0, 2.0, 4.0, 8.0))}");
    var acc = vec3(0.0);
    acc += 0.5 * v;
    acc -= 1.0 - v;
    print("{acc} {(2.0 * 45.deg).degrees():.1} {3 * Money { cents: 5 }}");
}
