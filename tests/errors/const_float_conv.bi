// A constant float that an integer conversion cannot hold would panic at
// run time, so it is a compile error.
// error: 7:23: error: 300.5 does not fit in u8
// error: 8:21: error: -1 does not fit in u64
// error: 9:20: error: -129 does not fit in i8
const f64 A = -1.0;
fn main() { let a = u8(300.5); print("{a}"); }
fn f() { let b = u64(A); print("{b}"); }
fn g() { let c = i8(-129.0); print("{c}"); }
