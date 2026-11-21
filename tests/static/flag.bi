// C linked with bic build --link-static stat.o: the functions are declared
// without @link, as C library functions are, and resolve to the object's.

extern c fn add3(i32 a, i32 b, i32 c) : i32;
extern c fn sw(i32 x) : i32;

export c fn bis_callback(i32 x) : i32 { x + 1 }

fn main() { print("add3 {add3(4, 5, 6)} sw {sw(3)}"); }
