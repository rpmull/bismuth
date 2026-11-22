// Constant fixed arrays of numbers live in read-only data and are read in
// place (#375); copies of them are still the program's to change.
const ZIG = [0, 1, 5, 6, 2, 4, 7, 12, 3, 8, 11, 13, 9, 10, 14, 15];
const NEG = [-1, -128, 127, 0];
const BIG = [18446744073709551615u64, 1u64];
const [4]u8 SMALL = [1, 2, 254, 255];
const HALF = 0.5;
const FS = [1.5, -2.25, HALF, 3.0];
const [2]f64 DS = [0.1, 1e300];
const CS = ['a', 'z', '\n'];
const K = 7;
const MIX = [K, K * 2, 1 << 4, ~0];
const NAMES = ["x", "y"];

@noinline
fn look(int k) : int { ZIG[k & 15] }

fn bump([4]int a) : int {
    a[0] = 100;
    a[0] + a[3]
}

fn main() {
    var s = 0;
    for i in 0..32 { s += look(i); }
    var copy = ZIG;
    copy[1] = 99;
    var total = 0;
    for v in ZIG { total += v; }
    let j = 3;
    print("{s} {copy[1]} {ZIG[1]} {bump(NEG)} {NEG[0]} {total}");
    print("{NEG} {NEG[j]} {BIG[0]} {SMALL} {SMALL[j]}");
    print("{FS} {FS[j - 1]} {DS[1]} {CS} {MIX} {NAMES[j - 2]} {ZIG.len}");
}
