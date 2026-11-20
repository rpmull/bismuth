package compiler

import (
	"bytes"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strings"
	"testing"

	"git.philab.io/ryan/bismuth/compiler/shader"
	"git.philab.io/ryan/bismuth/std"
)

// compileShaders compiles a program and returns its shader stages by name.
func compileShaders(t *testing.T, src string) map[string]*ShaderOut {
	t.Helper()
	ResetState()
	dir := t.TempDir()
	p := filepath.Join(dir, "main.bi")
	if err := os.WriteFile(p, []byte(src), 0o644); err != nil {
		t.Fatal(err)
	}
	res := CompileFile(p, std.Source{}, &Config{NoLint: true})
	if res.Diags.HasErrors() {
		t.Fatalf("compile errors:\n%s", FormatDiags(res.Diags, false))
	}
	r := map[string]*ShaderOut{}
	for _, o := range res.Checker.Shaders {
		r[o.Module.Name] = o
	}
	return r
}

// shaderPrograms exercise the shader subset: every stage kind, the
// interface attributes, uniform and storage layouts, control flow,
// helpers, intrinsics and std functions compiled from their bodies.
var shaderPrograms = map[string]string{
	"builtins": `import std.gfx;
fn main() {
    let all = [core.shader(gfx.colorVs), core.shader(gfx.colorFs), core.shader(gfx.spriteVs),
               core.shader(gfx.spriteFs), core.shader(gfx.uiVs), core.shader(gfx.uiFs)];
}`,
	"subset": `
struct Particle { vec4 pos; vec4 vel; }
struct Params {
    f32 dt;
    i32 count;
    @align(16) vec4 gravity;
    mat4 xf;
    [4]vec4 colors;
}
const STEPS = 4;
enum Mode { Plain, Wavy }
fn wave(f32 x, i32 n) : f32 {
    var s = 0.0;
    for k in 0..n {
        if k > 10 { break; }
        if k % 2 == 1 { continue; }
        s += sin((x * f32(k)).rad);
    }
    s
}
fn pick(bool c, f32 a, f32 b) : f32 { c ? a : b }
fn rowSum(mat4 m, int row) : f32 {
    var s = 0.0;
    for c in 0..4 { s += m.m[c * 4 + row]; }
    s
}
fn modeOf(i32 i) : Mode { i > 2 ? Mode.Wavy : Mode.Plain }
@compute(64)
fn simulate(@globalId ivec3 id, @localIndex i32 li, @uniform view Params p, Slice<Particle> ps, view Slice<f32> weights, Slice<f32> out) {
    let i = int(id.x);
    if i >= int(p.count) { return; }
    var q = ps[i];
    q.vel = q.vel + p.gravity * p.dt;
    q.pos += q.vel * p.dt;
    if q.pos.y < 0.0 && wave(q.pos.x, STEPS) > -2.0 {
        q.pos.y = -q.pos.y;
        q.vel.y *= -0.5;
    }
    ps[i] = q;
    ps[i].vel.w = 1.0;
    var acc = 0.0;
    var j = 0;
    while j < 3 && pick(j == 1, 2.0, 1.0) > 0.0 {
        acc += weights[j] * pick(j == 1, 2.0, 1.0);
        j += 1;
    }
    let m = p.xf.transposed();
    let arr = [1.0, 2.0, 3.0];
    var t = 0.0;
    for x in arr { t += x; }
    for n, x in arr { t += x * f32(n); }
    let w = if modeOf(i32(i)) == Mode.Wavy { wave(1.0, 2) } else { 0.5 };
    let bits = (u32(i) << 2) ^ 0xFFu32 | u32(li) >> 1;
    out[i] = acc + rowSum(m, int(i % 4)) + t + p.colors[2].z + (i > 3 ? wave(1.0, 2) : 0.5) + w + f32(bits & 3);
}
struct VOut { @position vec4 pos; vec2 uv; @flat i32 id; ivec2 cell; }
@vertex
fn quadVs(@vertexIndex i32 vid, @instanceIndex i32 inst) : VOut {
    let x = f32(vid & 1);
    let y = f32((vid >> 1) & 1);
    VOut { pos: vec4(x * 2.0 - 1.0, y * 2.0 - 1.0, 0.0, 1.0), uv: vec2(x, y), id: inst, cell: ivec2(vid, inst) }
}
struct Targets { vec4 color; vec4 extra; @depth f32 depth; }
fn shade(Texture2D t, Sampler s, vec2 uv) : vec4 { t.sample(s, uv) * 0.5 }
@fragment
fn quadFs(VOut i, Texture2D tex, Sampler smp, @frontFacing bool front) : Targets {
    let c = shade(tex, smp, i.uv);
    if c.w < 0.1 { discard(); }
    let size = tex.size();
    let texel = tex.load(ivec2(0, 0));
    var col = vec4(c.xyz.saturate(), 1.0);
    if !front { col = col.zyxw; }
    if i.id == 3 && vec2(1.0, 2.0) == i.uv { col = texel; }
    let r = vec3(1.0, 0.0, 0.0).reflect(vec3(0.0, 1.0, 0.0)).cross(vec3(0.0, 0.0, 1.0));
    let m = mat4.rotateZ(90.deg) * mat4.perspective(60.deg, 1.5, 0.1, 100.0);
    Targets { color: col + m * vec4(r, 0.0), extra: vec4(f32(size.x), fract(i.uv.x * 4.0), mix(0.0, 1.0, 0.25), smoothstep(0.0, 1.0, i.uv.y)), depth: i.pos.z + exp(0.5) + ln(2.0) + atan(1.0).radians }
}
fn main() {}`,
	"instanced": `
struct Corner { vec2 pos; }
struct Inst { vec4 rect; Rgba8 color; u32 flags; }
struct Out { @position vec4 pos; vec4 color; @flat u32 flags; }
@vertex
fn instVs(Corner c, @instance Inst i) : Out {
    Out { pos: vec4(i.rect.xy + c.pos * i.rect.zw, 0.0, 1.0), color: i.color.toVec4(), flags: i.flags }
}
@fragment
fn instFs(Out o) : vec4 { (o.flags & 1u32) != 0u32 ? o.color : vec4(o.color.xyz, 1.0) }
fn main() {}`,
}

func TestShaderOutputsValidate(t *testing.T) {
	spirvVal, _ := exec.LookPath("spirv-val")
	glslang, _ := exec.LookPath("glslangValidator")
	names := make([]string, 0, len(shaderPrograms))
	for n := range shaderPrograms {
		names = append(names, n)
	}
	sort.Strings(names)
	for _, name := range names {
		t.Run(name, func(t *testing.T) {
			outs := compileShaders(t, shaderPrograms[name])
			if len(outs) == 0 {
				t.Fatal("no shader stages")
			}
			dir := t.TempDir()
			for _, o := range outs {
				m := o.Module
				if len(o.SPIRV) < 20 || !bytes.Equal(o.SPIRV[:4], []byte{3, 2, 0x23, 7}) {
					t.Errorf("%s: not a SPIR-V module", m.Name)
				}
				checkMSL(t, m, o.MSL)
				if !strings.Contains(o.HLSL, m.EntryName()+"(") {
					t.Errorf("%s: HLSL has no entry point %s", m.Name, m.EntryName())
				}
				spv := filepath.Join(dir, m.Name+".spv")
				os.WriteFile(spv, o.SPIRV, 0o644)
				if spirvVal != "" {
					if out, err := exec.Command(spirvVal, "--target-env", "vulkan1.1", spv).CombinedOutput(); err != nil {
						t.Errorf("%s: spirv-val: %v\n%s", m.Name, err, out)
					}
				}
				if glslang != "" {
					hl := filepath.Join(dir, m.Name+".hlsl")
					os.WriteFile(hl, []byte(o.HLSL), 0o644)
					stage := map[shader.Stage]string{shader.Vertex: "vert", shader.Fragment: "frag", shader.Compute: "comp"}[m.Stage]
					out, err := exec.Command(glslang, "-D", "-V", "-S", stage, "-e", m.EntryName(), "-o", filepath.Join(dir, m.Name+".hlsl.spv"), hl).CombinedOutput()
					if err != nil {
						t.Errorf("%s: glslangValidator (HLSL): %v\n%s\n%s", m.Name, err, out, o.HLSL)
					}
				}
			}
			if spirvVal == "" || glslang == "" {
				t.Log("spirv-val or glslangValidator not found: outputs not validated")
			}
		})
	}
}

// checkMSL checks what can be checked without a Metal compiler: the entry
// point, its stage keyword and balanced brackets.
func checkMSL(t *testing.T, m *shader.Module, src string) {
	t.Helper()
	kw := map[shader.Stage]string{shader.Vertex: "vertex ", shader.Fragment: "fragment ", shader.Compute: "kernel void "}[m.Stage]
	if !strings.Contains(src, "#include <metal_stdlib>") || !strings.Contains(src, kw) || !strings.Contains(src, " "+m.EntryName()+"(") {
		t.Errorf("%s: MSL lacks its %s entry point %s:\n%s", m.Name, kw, m.EntryName(), src)
	}
	for _, p := range []string{"{}", "()", "[]"} {
		if strings.Count(src, p[:1]) != strings.Count(src, p[1:]) {
			t.Errorf("%s: MSL has unbalanced %s", m.Name, p)
		}
	}
}

// The emitters are deterministic: the same source gives the same bytes.
func TestShaderDeterministic(t *testing.T) {
	a := compileShaders(t, shaderPrograms["subset"])
	b := compileShaders(t, shaderPrograms["subset"])
	for n, o := range a {
		if !bytes.Equal(o.SPIRV, b[n].SPIRV) || o.MSL != b[n].MSL || o.HLSL != b[n].HLSL {
			t.Errorf("%s: two compilations differ", n)
		}
	}
}

// Interfaces come from the types: vertex buffers and attributes from the
// vertex structs, bindings from the resource parameters.
func TestShaderInterface(t *testing.T) {
	outs := compileShaders(t, shaderPrograms["instanced"])
	vs := outs["instVs"]
	if len(vs.Bufs) != 2 || vs.Bufs[0] != (shader.VertexBuffer{Stride: 8}) || vs.Bufs[1] != (shader.VertexBuffer{Stride: 24, Instance: true}) {
		t.Errorf("vertex buffers %+v", vs.Bufs)
	}
	want := []shader.VertexAttr{
		{Location: 0, Buffer: 0, Offset: 0, Format: shader.FFloat2},
		{Location: 1, Buffer: 1, Offset: 0, Format: shader.FFloat4},
		{Location: 2, Buffer: 1, Offset: 16, Format: shader.FUnorm8x4},
		{Location: 3, Buffer: 1, Offset: 20, Format: shader.FUint},
	}
	if len(vs.Attrs) != len(want) {
		t.Fatalf("attrs %+v", vs.Attrs)
	}
	for i := range want {
		if vs.Attrs[i] != want[i] {
			t.Errorf("attr %d = %+v, want %+v", i, vs.Attrs[i], want[i])
		}
	}
	sub := compileShaders(t, shaderPrograms["subset"])
	var kinds []string
	for _, p := range sub["simulate"].Module.Params {
		if p.Kind == shader.PBuiltin {
			continue
		}
		b := p.Binding
		kinds = append(kinds, fmt.Sprintf("%s:%d:%d:%d:%d:%d:%d", p.V.Name, b.Kind, b.Set, b.Binding, b.Metal, b.HLSL, b.Size))
	}
	got := strings.Join(kinds, " ")
	if w := "p:0:0:0:0:0:160 ps:3:0:1:1:0:32 weights:4:0:2:2:0:4 out:3:0:3:3:1:4"; got != w {
		t.Errorf("bindings %s, want %s", got, w)
	}
	fs := sub["quadFs"].Module
	if b := fs.Params[1].Binding; b.Set != 1 || b.Kind != shader.BindTexture {
		t.Errorf("fragment texture binding %+v", b)
	}
}

// Config.Precompile runs once per stage after it compiles, and a failure
// is a warning: the stage is still compiled, and loads from source.
func TestShaderPrecompileHook(t *testing.T) {
	ResetState()
	dir := t.TempDir()
	p := filepath.Join(dir, "main.bi")
	if err := os.WriteFile(p, []byte(shaderPrograms["builtins"]), 0o644); err != nil {
		t.Fatal(err)
	}
	var seen []string
	cfg := &Config{NoLint: true, Precompile: func(o *ShaderOut) error {
		seen = append(seen, o.Module.Name)
		if o.Module.Name == "uiFs" {
			return fmt.Errorf("no compiler")
		}
		o.DXBC = []byte("DXBC" + o.Module.Name)
		return nil
	}}
	res := CompileFile(p, std.Source{}, cfg)
	if res.Diags.HasErrors() {
		t.Fatalf("compile errors:\n%s", FormatDiags(res.Diags, false))
	}
	if len(seen) != 6 {
		t.Errorf("Precompile ran for %v, want the 6 stages", seen)
	}
	for _, o := range res.Checker.Shaders {
		want := "DXBC" + o.Module.Name
		if o.Module.Name == "uiFs" {
			want = ""
		}
		if string(o.DXBC) != want {
			t.Errorf("%s: DXBC %q, want %q", o.Module.Name, o.DXBC, want)
		}
	}
	if d := FormatDiags(res.Diags, false); !strings.Contains(d, "shader uiFs: no precompiled binary (no compiler)") {
		t.Errorf("no warning for the failed stage:\n%s", d)
	}
}
