package tests

import (
	"bytes"
	"encoding/binary"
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
