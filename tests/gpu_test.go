package tests

import (
	"bytes"
	"encoding/binary"
	"encoding/hex"
	"math"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
)

// TestComputeShaderGPU runs tests/gpu/compute.bi's compute stage three
// ways: natively on the CPU (bic run), in the IR interpreter (bic run
// --interp), and on a Vulkan device (bic shader, then tests/gpu/vkcompute.c
// dispatching the SPIR-V), and checks that they agree. Without a C
// compiler or a Vulkan device (lavapipe will do) the GPU half is skipped.
func TestComputeShaderGPU(t *testing.T) {
	exe := bic(t)
	dir := t.TempDir()
	run := func(args ...string) string {
		t.Helper()
		cmd := exec.Command(exe, args...)
		cmd.Dir = "gpu"
		out, err := cmd.CombinedOutput()
		if err != nil {
			t.Fatalf("bic %s: %v\n%s", strings.Join(args, " "), err, out)
		}
		return string(out)
	}
	cpu := parseBuffers(t, run("run", "--no-lint", "compute.bi"))
	interp := parseBuffers(t, run("run", "--interp", "--no-lint", "compute.bi"))
	compareBuffers(t, "interpreter", cpu, interp, 0)

	run("shader", "--no-lint", "-o", dir, "compute.bi")
	spv := filepath.Join(dir, "crunch.spv")
	if val, err := exec.LookPath("spirv-val"); err == nil {
		if out, err := exec.Command(val, "--target-env", "vulkan1.1", spv).CombinedOutput(); err != nil {
			t.Fatalf("spirv-val: %v\n%s", err, out)
		}
	}
	cc, err := exec.LookPath("cc")
	if err != nil {
		t.Skip("no C compiler for the Vulkan harness")
	}
	harness := filepath.Join(dir, "vkcompute")
	if out, err := exec.Command(cc, "-O1", "-o", harness, "gpu/vkcompute.c", "-ldl").CombinedOutput(); err != nil {
		t.Skipf("building the Vulkan harness: %v\n%s", err, out)
	}
	// Params { f32 scale = 1.5; i32 count = 37; f32 bias = -0.25; u32 mask = 0x5A }
	var params bytes.Buffer
	for _, v := range []any{float32(1.5), int32(37), float32(-0.25), uint32(0x5A)} {
		binary.Write(&params, binary.LittleEndian, v)
	}
	pfile := filepath.Join(dir, "params.bin")
	os.WriteFile(pfile, params.Bytes(), 0o644)
	const n = 37
	cmd := exec.Command(harness, spv, "crunch_main", strconv.Itoa((n+7)/8), "u:"+pfile,
		"s:"+strconv.Itoa(n*32)+":ramp:n", "s:"+strconv.Itoa(n*16)+":zero:f", "s:"+strconv.Itoa(n*4)+":zero:i")
	out, err := cmd.CombinedOutput()
	if ee, ok := err.(*exec.ExitError); ok && ee.ExitCode() == 77 {
		t.Skipf("no Vulkan device: %s", out)
	}
	if err != nil {
		t.Fatalf("vkcompute: %v\n%s", err, out)
	}
	gpu := parseBuffers(t, string(out))
	compareBuffers(t, "GPU", cpu, gpu, 1e-4)
	t.Logf("CPU and GPU agree on %d values", len(cpu["binding 2:"])+len(cpu["binding 3:"]))
}

// TestDrawShadersGPU draws std.gfx's color and GUI shaders twice: on the
// CPU, by tests/gpu/draw.bi's software rasterizer calling the stages as
// functions, and through Vulkan from their SPIR-V (tests/gpu/vkdraw.c).
// The pixels must agree, which pins the conventions the shaders and the
// renderer share: y-up clip space, column-major uniform matrices, uv (0,
// 0) at the top-left texel, Rgba8 vertex colors, set 0 for vertex and set
// 1 for fragment bindings.
func TestDrawShadersGPU(t *testing.T) {
	exe := bic(t)
	dir := t.TempDir()
	cmd := exec.Command(exe, "run", "--no-lint", "draw.bi")
	cmd.Dir = "gpu"
	out, err := cmd.CombinedOutput()
	if err != nil {
		t.Fatalf("bic run draw.bi: %v\n%s", err, out)
	}
	cpu := string(out)
	if out, err := exec.Command(exe, "shader", "--no-lint", "-o", dir, "gpu/draw.bi").CombinedOutput(); err != nil {
		t.Fatalf("bic shader: %v\n%s", err, out)
	}
	cc, err := exec.LookPath("cc")
	if err != nil {
		t.Skip("no C compiler for the Vulkan harness")
	}
	harness := filepath.Join(dir, "vkdraw")
	if out, err := exec.Command(cc, "-O1", "-o", harness, "gpu/vkdraw.c", "-ldl").CombinedOutput(); err != nil {
		t.Skipf("building the Vulkan harness: %v\n%s", err, out)
	}
	file := func(name string, vals ...any) string {
		var b bytes.Buffer
		for _, v := range vals {
			binary.Write(&b, binary.LittleEndian, v)
		}
		p := filepath.Join(dir, name)
		os.WriteFile(p, b.Bytes(), 0o644)
		return p
	}
	f := func(xs ...float32) []float32 { return xs }
	// the same data as draw.bi
	colorVtx := file("color.vtx", f(-0.95, 0.9, 0, 1, 0, 0, 1), f(0.85, 0.95, 0, 0, 1, 0, 1), f(-0.9, -0.7, 0, 0, 0, 1, 0.5))
	colorUni := file("color.uni", f(1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0.05, -0.05, 0, 1))
	type uiv struct {
		Pos, UV [2]float32
		Color   [4]uint8
	}
	white, half := [4]uint8{255, 255, 255, 255}, [4]uint8{255, 255, 255, 128}
	corners := []uiv{{[2]float32{1, 1}, [2]float32{0, 0}, white}, {[2]float32{7, 1}, [2]float32{1, 0}, white},
		{[2]float32{7, 7}, [2]float32{1, 1}, half}, {[2]float32{1, 7}, [2]float32{0, 1}, half}}
	var tris []any
	for _, i := range []int{0, 1, 2, 0, 2, 3} {
		tris = append(tris, corners[i])
	}
	uiVtx := file("ui.vtx", tris...)
	uiUni := file("ui.uni", f(2.0/8, -2.0/8, -1, 1))
	uiTex := file("ui.tex", []uint8{255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 128})
	spv := func(n string) string { return filepath.Join(dir, n+".spv") }
	for _, pass := range []struct {
		name string
		args []string
	}{
		{"color", []string{spv("colorVs"), "colorVs_main", spv("colorFs"), "colorFs_main", colorVtx, "28", "3", "0:f3:0,1:f4:12", colorUni}},
		{"ui", []string{spv("uiVs"), "uiVs_main", spv("uiFs"), "uiFs_main", uiVtx, "20", "6", "0:f2:0,1:f2:8,2:u8n4:16", uiUni, uiTex, "2", "2"}},
	} {
		out, err := exec.Command(harness, append([]string{"8", "8"}, pass.args...)...).CombinedOutput()
		if ee, ok := err.(*exec.ExitError); ok && ee.ExitCode() == 77 {
			t.Skipf("no Vulkan device: %s", out)
		}
		if err != nil {
			t.Fatalf("vkdraw %s: %v\n%s", pass.name, err, out)
		}
		want := section(cpu, pass.name+":")
		got := strings.Split(strings.TrimSpace(string(out)), "\n")
		if len(want) != 64 || len(got) != 64 {
			t.Fatalf("%s: %d CPU and %d GPU pixels, want 64", pass.name, len(want), len(got))
		}
		covered := 0
		for i := range want {
			w, g := strings.Fields(want[i]), strings.Fields(got[i])
			for c := 2; c < 6; c++ {
				a, _ := strconv.Atoi(w[c])
				b, _ := strconv.Atoi(g[c])
				if a-b > 1 || b-a > 1 {
					t.Errorf("%s pixel (%s, %s): GPU %v, CPU %v", pass.name, w[0], w[1], g[2:], w[2:])
					break
				}
			}
			if w[5] != "0" {
				covered++
			}
		}
		if covered < 16 {
			t.Errorf("%s: only %d pixels drawn", pass.name, covered)
		}
	}
}

// TestGfxDrawGPU draws through std.gfx itself on a headless device
// (tests/gpu/gfxdraw.bi): draw.bi's color and GUI triangles, whose pixels
// must match draw.bi's CPU rasterizer, then checks of scissors, depth,
// culling, blending, encoder order across threads, uniforms per draw,
// image updates and stale handles, each printing ok or FAIL. It skips
// where no backend opens (no Vulkan driver; lavapipe will do).
func TestGfxDrawGPU(t *testing.T) {
	exe := bic(t)
	cmd := exec.Command(exe, "run", "--no-lint", "draw.bi")
	cmd.Dir = "gpu"
	out, err := cmd.CombinedOutput()
	if err != nil {
		t.Fatalf("bic run draw.bi: %v\n%s", err, out)
	}
	cpu := string(out)
	// the shader packages gfxdraw.bi loads
	shaders := t.TempDir()
	cmd = exec.Command(exe, "shader", "--no-lint", "-o", shaders, "draw.bi")
	cmd.Dir = "gpu"
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("bic shader draw.bi: %v\n%s", err, out)
	}
	cmd = exec.Command(exe, "run", "--no-lint", "gfxdraw.bi")
	cmd.Dir = "gpu"
	cmd.Env = append(os.Environ(), "BISMUTH_TEST_SHADERS="+shaders)
	var stdout, stderr bytes.Buffer
	cmd.Stdout, cmd.Stderr = &stdout, &stderr
	if err := cmd.Run(); err != nil {
		t.Fatalf("bic run gfxdraw.bi: %v\n%s%s", err, stdout.String(), stderr.String())
	}
	gpu := stdout.String()
	if strings.HasPrefix(gpu, "skip:") {
		t.Skip(strings.TrimSpace(gpu))
	}
	t.Log(strings.TrimSpace(stderr.String()))
	pixels := func(s, name string) []string {
		var r []string
		for _, line := range section(s, name) {
			if line != "" && line[0] >= '0' && line[0] <= '9' {
				r = append(r, line)
			}
		}
		return r
	}
	for _, name := range []string{"color:", "ui:"} {
		want, got := pixels(cpu, name), pixels(gpu, name)
		if len(want) != 64 || len(got) != 64 {
			t.Fatalf("%s %d CPU and %d GPU pixels, want 64", name, len(want), len(got))
		}
		for i := range want {
			w, g := strings.Fields(want[i]), strings.Fields(got[i])
			for c := 2; c < 6; c++ {
				a, _ := strconv.Atoi(w[c])
				b, _ := strconv.Atoi(g[c])
				if a-b > 1 || b-a > 1 {
					t.Errorf("%s pixel (%s, %s): GPU %v, CPU %v", name, w[0], w[1], g[2:], w[2:])
					break
				}
			}
		}
	}
	checks := 0
	for _, line := range strings.Split(gpu, "\n") {
		if strings.HasPrefix(line, "FAIL ") {
			t.Error(line)
		}
		if strings.HasPrefix(line, "ok ") {
			checks++
		}
	}
	if checks < 15 {
		t.Errorf("%d checks passed, want 15:\n%s", checks, gpu)
	}
}

// TestUIFrameGPU draws a std.ui frame (tests/gpu/guiframe.bi) through
// Vulkan as docs/graphics.md §5 says the renderer will: gfx.uiVs and uiFs,
// straight alpha blending, no culling, a scissor rectangle per draw command
// and the atlas as RGBA8; and compares the pixels with std.ui's CPU
// renderer, which the ui_* tests check everywhere else.
func TestUIFrameGPU(t *testing.T) {
	exe := bic(t)
	dir := t.TempDir()
	cmd := exec.Command(exe, "run", "--no-lint", "guiframe.bi")
	cmd.Dir = "gpu"
	out, err := cmd.CombinedOutput()
	if err != nil {
		t.Fatalf("bic run guiframe.bi: %v\n%s", err, out)
	}
	cpu := string(out)
	if out, err := exec.Command(exe, "shader", "--no-lint", "-o", dir, "gpu/draw.bi").CombinedOutput(); err != nil {
		t.Fatalf("bic shader: %v\n%s", err, out)
	}
	cc, err := exec.LookPath("cc")
	if err != nil {
		t.Skip("no C compiler for the Vulkan harness")
	}
	harness := filepath.Join(dir, "vkdraw")
	if out, err := exec.Command(cc, "-O1", "-o", harness, "gpu/vkdraw.c", "-ldl").CombinedOutput(); err != nil {
		t.Skipf("building the Vulkan harness: %v\n%s", err, out)
	}
	size := strings.Fields(section(cpu, "frame:")[0])
	w, _ := strconv.Atoi(size[0])
	h, _ := strconv.Atoi(size[1])
	// the triangles' vertices in draw order: x y u v r g b a, as UiVertex's 20 bytes
	var vb bytes.Buffer
	for _, line := range section(cpu, "vertices:") {
		f := strings.Fields(line)
		for _, s := range f[:4] {
			v, _ := strconv.ParseFloat(s, 32)
			binary.Write(&vb, binary.LittleEndian, float32(v))
		}
		for _, s := range f[4:] {
			v, _ := strconv.Atoi(s)
			vb.WriteByte(byte(v))
		}
	}
	var db bytes.Buffer
	draws := section(cpu, "draws:")
	for _, line := range draws {
		for _, s := range strings.Fields(line) {
			v, _ := strconv.Atoi(s)
			binary.Write(&db, binary.LittleEndian, int32(v))
		}
	}
	// the atlas's coverage bytes as white RGBA8 texels with that alpha (Atlas.rgba)
	atlas := section(cpu, "atlas:")
	asize := strings.Fields(atlas[0])
	var tb bytes.Buffer
	for _, row := range atlas[1:] {
		b, err := hex.DecodeString(row)
		if err != nil {
			t.Fatalf("atlas row: %v", err)
		}
		for _, a := range b {
			tb.Write([]byte{255, 255, 255, a})
		}
	}
	write := func(name string, b []byte) string {
		p := filepath.Join(dir, name)
		os.WriteFile(p, b, 0o644)
		return p
	}
	var ub bytes.Buffer
	binary.Write(&ub, binary.LittleEndian, []float32{2 / float32(w), -2 / float32(h), -1, 1})
	spv := func(n string) string { return filepath.Join(dir, n+".spv") }
	run := exec.Command(harness, size[0], size[1], spv("uiVs"), "uiVs_main", spv("uiFs"), "uiFs_main",
		write("gui.vtx", vb.Bytes()), "20", strconv.Itoa(vb.Len()/20), "0:f2:0,1:f2:8,2:u8n4:16",
		write("gui.uni", ub.Bytes()), write("gui.tex", tb.Bytes()), asize[0], asize[1])
	run.Env = append(os.Environ(), "VKDRAW_DRAWS="+write("gui.draws", db.Bytes()))
	out, err = run.CombinedOutput()
	if ee, ok := err.(*exec.ExitError); ok && ee.ExitCode() == 77 {
		t.Skipf("no Vulkan device: %s", out)
	}
	if err != nil {
		t.Fatalf("vkdraw: %v\n%s", err, out)
	}
	want := section(cpu, "cpu:")
	got := strings.Split(strings.TrimSpace(string(out)), "\n")
	if len(want) != w*h || len(got) != w*h {
		t.Fatalf("%d CPU and %d GPU pixels, want %d", len(want), len(got), w*h)
	}
	// blending rounds a little differently on GPUs: allow a few steps
	off, bad := 0, 0
	for i := range want {
		a, b := strings.Fields(want[i]), strings.Fields(got[i])
		worst := 0
		for c := 2; c < 6; c++ {
			x, _ := strconv.Atoi(a[c])
			y, _ := strconv.Atoi(b[c])
			if d := x - y; d > worst {
				worst = d
			} else if -d > worst {
				worst = -d
			}
		}
		if worst > 1 {
			off++
		}
		if worst > 3 {
			if bad++; bad <= 10 {
				t.Errorf("pixel (%s, %s): GPU %v, CPU %v", a[0], a[1], b[2:], a[2:])
			}
		}
	}
	t.Logf("%d draws, %d triangles; %d of %d pixels differ by more than 1, %d by more than 3", len(draws), vb.Len()/60, off, w*h, bad)
}

// section returns the lines after a header line, up to the next header.
func section(s, header string) []string {
	var r []string
	in := false
	for _, line := range strings.Split(strings.TrimSpace(s), "\n") {
		if strings.HasSuffix(line, ":") {
			in = line == header
			continue
		}
		if in {
			r = append(r, line)
		}
	}
	return r
}

// parseBuffers reads "binding N:" sections of one number per line.
func parseBuffers(t *testing.T, s string) map[string][]float64 {
	t.Helper()
	r := map[string][]float64{}
	cur := ""
	for _, line := range strings.Split(strings.TrimSpace(s), "\n") {
		line = strings.TrimSpace(line)
		if strings.HasPrefix(line, "binding ") {
			cur = line
			continue
		}
		v, err := strconv.ParseFloat(line, 64)
		if err != nil || cur == "" {
			t.Fatalf("bad output line %q in:\n%s", line, s)
		}
		r[cur] = append(r[cur], v)
	}
	return r
}

func compareBuffers(t *testing.T, what string, want, got map[string][]float64, tol float64) {
	t.Helper()
	if len(want) == 0 {
		t.Fatal("no output buffers")
	}
	for k, w := range want {
		g := got[k]
		if len(g) != len(w) {
			t.Fatalf("%s %s: %d values, want %d", what, k, len(g), len(w))
		}
		for i := range w {
			if d := math.Abs(w[i] - g[i]); d > tol*(1+math.Abs(w[i])) {
				t.Errorf("%s %s[%d] = %v, CPU says %v", what, k, i, g[i], w[i])
			}
		}
	}
}

// TestUIDrawGPU draws std.ui frames through std.gfx with ui.gpu on a
// headless device (tests/gpu/uidraw.bi), which compares each with the CPU
// renderer's pixels and prints ok or FAIL lines. It skips where no
// backend opens (no Vulkan driver; lavapipe will do).
func TestUIDrawGPU(t *testing.T) {
	exe := bic(t)
	cmd := exec.Command(exe, "run", "--no-lint", "uidraw.bi")
	cmd.Dir = "gpu"
	var stdout, stderr bytes.Buffer
	cmd.Stdout, cmd.Stderr = &stdout, &stderr
	if err := cmd.Run(); err != nil {
		t.Fatalf("bic run uidraw.bi: %v\n%s%s", err, stdout.String(), stderr.String())
	}
	out := stdout.String()
	if strings.HasPrefix(out, "skip:") {
		t.Skip(strings.TrimSpace(out))
	}
	t.Log(strings.TrimSpace(stderr.String()))
	oks := 0
	for _, line := range strings.Split(out, "\n") {
		if strings.HasPrefix(line, "FAIL") {
			t.Error(line)
		}
		if strings.HasPrefix(line, "ok ") {
			oks++
		}
	}
	if oks != 3 {
		t.Errorf("%d ok lines, want 3:\n%s", oks, out)
	}
}
