// fixed arrays of constants are constants: const NAMES = ["x", "y", "z"];
const NAMES = ["x", "y", "z"];
const [3]int PRIMES = [2, 3, 5];
const GRID = [[1, 2], [3, 4]];
const N = 7;
const MIXED = [N, N * 2, 1 << 4];
fn main() {
    print("{NAMES[1]} {NAMES.len} {PRIMES} {GRID[1][0]} {MIXED}");
    var total = 0;
    for p in PRIMES { total += p; }
    var copy = NAMES;
    copy[0] = "w";
    print("{total} {copy} {NAMES}");
}
