// error: a COM method takes the object pointer (this) as its first parameter
// error: a COM method's first parameter is the object pointer (this), not i32
// error: an export c fn parameter cannot own memory (str is not a C type)
// error: an export c fn result cannot own memory (List<i32> is not a C type)
type M0 = extern com fn() : i32;
type M1 = extern com fn(i32, i32) : i32;
export c fn name(str s) : i32 { 0 }
export c fn items(i32 n) : List<i32> { List<i32>.new() }
fn main() {}
