// Only C function pointer types can end in `...`; their variadic part
// still needs the fixed arguments.
type Printf = extern c fn(*u8, ...) : i32;
type Bad = fn(int, ...) : int;          // error: only a C function pointer type (extern c fn) can be variadic

fn main() {
    unsafe {
        let p = core.bitcast<Printf>(mem.null<u8>());
        p();                            // error: missing argument
    }
}
