// An interpolated expression that fails to check reports its own error,
// not a second "cannot interpolate a void expression" after it.
// error: 6:17: error: char has no member max
// error: 1 error(s)
fn main() {
    print("{char.max}");
}
