// f64(1 << 3) folds the shift as integers and converts the result (#370),
// as do the other integer-only operators inside a float conversion.
const K = 1 << 3;
const F = f64(1 << 31);

fn main() {
    let x = 5;
    print("{f64(1 << 3)} {f32(6 >> 1)} {f64(6 & 3)} {f64(4 | 1)} {f32(~0)} {f64((1 << 4) + 1)}");
    print("{f64(K)} {F} {f32(K | 1)} {f64(1 << 31) * 2.0} {f64(x << 1)} {f64(7 / 2)}");
}
