// A capturing lambda stored inside a struct, tuple or list literal outlives
// the local it captures, as a bare stored lambda does (#194).
// error: 9:62: error: this lambda captures local by reference and is stored in hs, which outlives local
// error: 10:49: error: this lambda captures local by reference and is stored in h, which outlives local
// error: 11:69: error: this lambda captures local by reference and is stored in ts, which outlives local
// error: 12:68: error: this lambda captures local by reference and is stored in ls, which outlives local
// error: 15:43: error: this lambda captures k by reference and is stored in hs, which outlives k
struct Holder { fn() : int f; }
fn a3(ref List<Holder> hs, int n) { var local = n * 3; ref hs.push(Holder { f: () => local + 1 }); }
fn a5(ref Holder h, int n) { var local = n * 3; h = Holder { f: () => local + 1 }; }
fn a6(ref List<(int, fn() : int)> ts, int n) { var local = n; ref ts.push((1, () => local)); }
fn a7(ref List<List<fn() : int>> ls, int n) { var local = n; ref ls.push([() => local]); }
fn main() {
    var List<Holder> hs = [];
    for i in 0..3 { let k = i * 10; ref hs.push(Holder { f: () => k }); }
    // fine: nothing captured, or the captured local lives as long as the list
    var List<Holder> ok = [];
    ref ok.push(Holder { f: () => 7 });
    var m = 5;
    ref ok.push(Holder { f: () => m });
    print("{ok[1].f()}");
}
fn wrap(fn() : int f) : Holder { Holder { f: f } }
fn a8(ref List<Holder> hs, int n) { var local = n; let h = Holder { f: () => local }; ref hs.push(h); }
fn a9(ref List<Holder> hs, int n) { var local = n; ref hs.push(wrap(() => local)); }
// a local holding the literal, or a call that builds one around the lambda
// error: 24:93: error: this lambda captures local by reference and is stored in hs, which outlives local
// error: 25:58: error: this lambda captures local by reference and is stored in hs, which outlives local
