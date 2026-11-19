package tests

// An ArenaSlice used after its arena's reset() or free() panics instead of
// reading reused or freed memory; --unchecked builds leave the check out.

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

const arenaStaleSrc = `struct Particle { vec3 pos; f32 life; }
fn main() {
    let frame = Arena(1.kb);
    defer frame.free();
    var old = frame.alloc<Particle>(1);
    old[0].life = 1.0;
    print("before {old[0].life}");
    frame.%s();
    var fresh = frame.alloc<Particle>(1);
    fresh[0].life = 42.0;
    print("{old[0].life}");
}
`

func TestArenaSliceStale(t *testing.T) {
	exe := bic(t)
	dir := t.TempDir()
	for _, tc := range []struct {
		op      string // reset or free
		flags   []string
		wantErr bool
		want    string
	}{
		{"reset", nil, true, "panic: arena slice used after reset/free"},
		{"reset", []string{"-O0"}, true, "panic: arena slice used after reset/free"},
		{"reset", []string{"--interp"}, true, "arena slice used after reset/free"},
		{"reset", []string{"--unchecked"}, false, "before 1.0\n42.0\n"},
	} {
		src := strings.Replace(arenaStaleSrc, "%s", tc.op, 1)
		f := filepath.Join(dir, "stale.bi")
		if err := os.WriteFile(f, []byte(src), 0o644); err != nil {
			t.Fatal(err)
		}
		args := append([]string{"run", "--no-lint"}, tc.flags...)
		out, err := exec.Command(exe, append(args, f)...).CombinedOutput()
		if (err != nil) != tc.wantErr || !strings.Contains(string(out), tc.want) {
			t.Errorf("%s %v: err=%v, output:\n%s\nwant %q", tc.op, tc.flags, err, out, tc.want)
		}
	}
	// after free(): the check reads the arena's bookkeeping, which free()
	// keeps, so it panics before touching the freed block
	src := `fn main() {
    let a = Arena(256);
    var xs = a.alloc<int>(4);
    xs[1] = 7;
    a.free();
    print("{xs[1]}");
}
`
	f := filepath.Join(dir, "freed.bi")
	if err := os.WriteFile(f, []byte(src), 0o644); err != nil {
		t.Fatal(err)
	}
	out, err := exec.Command(exe, "run", "--no-lint", f).CombinedOutput()
	if err == nil || !strings.Contains(string(out), "panic: arena slice used after reset/free") {
		t.Errorf("use after free: err=%v, output:\n%s", err, out)
	}
	// alloc after free() is refused too
	src = `fn main() {
    let a = Arena(256);
    a.free();
    var xs = a.alloc<int>(4);
    print("{xs.len()}");
}
`
	if err := os.WriteFile(f, []byte(src), 0o644); err != nil {
		t.Fatal(err)
	}
	out, err = exec.Command(exe, "run", "--no-lint", f).CombinedOutput()
	if err == nil || !strings.Contains(string(out), "panic: arena: alloc after free()") {
		t.Errorf("alloc after free: err=%v, output:\n%s", err, out)
	}
}
