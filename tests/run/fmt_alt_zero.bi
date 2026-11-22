// Zero padding goes after a sign and a # prefix, and :? prints a float
// as plain interpolation does.
struct P { f64 y; f32 z; }
fn main() {
    print("[{255:#010x}] [{5:#08b}] [{8:#06o}] [{255:#06X}] [{-255:#08x}] [{255:010x}]");
    print("[{f64(1.5):?}] [{f32(0.1):?}] [{P { y: 1.5, z: 2.0 }:?}] [{f64(1.5):.2}]");
}
