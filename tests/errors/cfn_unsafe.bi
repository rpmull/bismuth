// error: calling a C function pointer requires unsafe
// error: a C function pointer's parameters are passed by copy
type F = extern c fn(i32) : i32;
type G = extern c fn(ref i32);
export c fn twice(i32 x) : i32 -> x * 2;
fn main() -> {
    let f = unsafe { core.bitcast<F>(core.fnAddr(twice)) };
    print("{f(2)}");
}
