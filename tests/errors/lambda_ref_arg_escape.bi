// a capturing lambda passed next to a ref argument may be kept in it, so
// it is checked as a store into that argument (#442)
struct Reg { List<fn() : int> fs; }

fn store(ref fn() : int slot, fn() : int f) { slot = f; }
fn keep(ref List<fn() : int> l, fn() : int f) { ref l.push(f); }
fn keepIn(ref Reg r, fn() : int f) { ref r.fs.push(f); }
fn callOnly(ref int n, fn() : int f) { n += f(); }

fn main() {
    var g = () => 0;
    var List<fn() : int> fs = [];
    var reg = Reg { fs: List<fn() : int>() };
    var n = 0;
    {
        let List<int> zz = [11, 22, 33];
        store(ref g, () => zz[1]);      // error: this lambda captures zz by reference and is stored in g
        keep(ref fs, () => zz[0]);      // error: this lambda captures zz by reference and is stored in fs
        keepIn(ref reg, () => zz[2]);   // error: this lambda captures zz by reference and is stored in reg
        callOnly(ref n, () => zz[0]);   // an int can't hold the lambda: fine
    }
    print("{g()} {fs.len()} {reg.fs.len()} {n}");
}
