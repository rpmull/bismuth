// be_falsedep: instructions that write only the low lane of an XMM
// register (sqrtss/sd, cvtss2sd, cvtsd2ss) clear their destination first
// when it differs from the source, so they don't wait for its old value
// (issue #81).

import tests.t;
import tests.be_help as h;
import mir.ir;
import mir.parse;
import mbe.backend;

const SRC = "func @f(f64) f64 \{
b0:
  v0:f64 = Param [0]
  v1:f64 = FSqrt v0
  v2:f64 = FAdd v1 v0
  Ret v2
\}

func @g(f32) f64 \{
b0:
  v0:f32 = Param [0]
  v1:f64 = FPExt v0
  v2:f32 = FSqrt v0
  v3:f64 = FPExt v2
  v4:f64 = FAdd v1 v3
  v5:f32 = FAdd v0 v2
  v6:f64 = FPExt v5
  v7:f64 = FAdd v4 v6
  Ret v7
\}

func @main(i32, ptr) i32 cabi export \{
b0:
  v0:i32 = Const [0]
  Ret v0
\}
";

fn register(ref t.Suite s) { ref s.add("TestPartialWritesBreakDependency"); }

fn run(str name, ref t.T tt) : bool {
    if name == "TestPartialWritesBreakDependency" { TestPartialWritesBreakDependency(ref tt); return true; }
    false
}

// isRex reports whether b is a REX prefix.
fn isRex(u8 b) : bool { b >= u8(64) && b <= u8(79) }

// TestPartialWritesBreakDependency compiles functions whose sqrt and
// conversions have their source still live afterwards (so destination and
// source differ) and checks that each such instruction follows a xorps of
// its destination.
fn TestPartialWritesBreakDependency(ref t.T tt) {
    if h.testArch() == "arm64" {
        ref tt.skip("x86-64 encodings");
        return;
    }
    var m = parse.parseModule(SRC);
    let img = backend.compile(ref m, h.opts());
    var found = 0;
    var i = 4;
    while i + 3 < img.len() {
        // F2/F3 [REX] 0F 51 (sqrtsd/ss) or 0F 5A (cvtsd2ss/cvtss2sd)
        let p = img[i];
        if p == u8(242) || p == u8(243) {
            var j = i + 1;
            if isRex(img[j]) { j += 1; }
            if img[j] == u8(15) && (img[j + 1] == u8(81) || img[j + 1] == u8(90)) {
                let modrm = int(img[j + 2]);
                // register-to-register forms with different registers
                if (modrm >> 6) == 3 && ((modrm >> 3) & 7) != (modrm & 7) {
                    found += 1;
                    // the xorps before: [REX] 0F 57 /r with reg == rm == dst
                    var k = i - 3;
                    if isRex(img[i - 4]) && img[i - 3] == u8(15) { k = i - 3; }
                    if !(img[k] == u8(15) && img[k + 1] == u8(87) && ((int(img[k + 2]) >> 3) & 7) == ((modrm >> 3) & 7)) {
                        ref tt.errorf("{h.hex(i)}: a partial-write instruction without a xorps of its destination before it");
                    }
                }
            }
        }
        i += 1;
    }
    if found < 3 { ref tt.errorf("found {found} partial-write instructions between different registers, want at least 3"); }
}
