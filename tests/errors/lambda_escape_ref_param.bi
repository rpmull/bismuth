// a lambda stored through a ref parameter (or ref self) outlives the
// locals and parameters it captures by reference (#129)
// error: this lambda captures n by reference and is stored in out, which outlives n; pass n as a parameter of the lambda or keep it in a Shared
// error: this lambda captures n by reference and is stored in out, which outlives n; pass n as a parameter of the lambda or keep it in a Shared
// error: this lambda captures k by reference and is stored in self, which outlives k; pass k as a parameter of the lambda or keep it in a Shared
struct H { fn(int) : int f; }
impl H {
    fn set(ref self, int k) { self.f = x => x * k; }
}
fn mk(int n, ref List<fn(int) : int> out) { ref out.push(x => x + n); }
fn mk2(int n, ref H out) { out.f = x => x - n; }
fn ok(ref List<fn(int) : int> out) { ref out.push(x => x + 1); }
fn main() {
    var List<fn(int) : int> fs = [];
    mk(7, ref fs);
    ok(ref fs);
    var h = H { f: x => x };
    mk2(3, ref h);
    ref h.set(2);
}
