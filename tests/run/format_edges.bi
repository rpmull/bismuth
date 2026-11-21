// format specs: NaN has no sign, -0.0 keeps its own minus under +, plain
// enums and null take a width, and precision cuts whole characters (#137)
enum C { Red, Green }
fn idf(f64 x) : f64 { x }
fn main() {
    let nan = idf(0.0) / idf(0.0);
    print("[{nan}] [{nan:.2}] [{nan:+.1}] [{idf(-0.0):+}] [{idf(1.5):+.1}] [{idf(-2.0):.1}]");
    print("[{C.Red:>6}] [{C.Green:<7}] [{C.Red}] [{C.Red:?}]");
    let int? z = null;
    let int? w = 42;
    print("[{z:>6}] [{w:>6}] [{z}]");
    print("[{"héllo":.2}] [{"日本語":.1}] [{"abc":.5}]");
    let List<C> cs = [C.Red, C.Green];
    print("{cs} {cs:?}");
}
