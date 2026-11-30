// error: the count in [value; count] must be a constant integer
// error: the count in [value; count] is -2; it must not be negative
// error: [value; count] makes a fixed array [count]T, not a List<i64>
// error: array literal has 5 elements, [4]u8 needs 4
fn main() {
    var n = 3;
    let a = [0; n];
    let b = [0; -2];
    let List<int> c = [0; 4];
    let [4]u8 d = [0; 5];
}
