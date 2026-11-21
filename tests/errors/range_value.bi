// a range is not a value: it is iterated where it is written (#140)
// error: a range is not a value: it can only be used in for loops, match patterns and slicing
// error: a range can only be iterated where it is written: for i in lo..hi
fn main() {
    let r = 0..=4;
    for i in r { print("{i}"); }
}
