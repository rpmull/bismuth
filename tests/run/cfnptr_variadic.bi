// Variadic C function pointers: `extern c fn(*u8, u64, *u8, ...) : i32`
// called with C's default promotions (f32 to f64, small integers to int),
// past the argument registers onto the stack, and with floats (SysV sets
// AL to the vector register count; Win64 passes variadic floats in the
// integer registers too; AAPCS64 on Linux treats them as fixed ones).
// snprintf comes from the C runtime; on Windows, whose ucrtbase.dll only
// exports __stdio_common_vsprintf, it is msvcrt.dll's _snprintf.
import std.interop.dl;

type Snprintf = extern c fn(*u8, u64, *u8, ...) : i32;

fn snprintfFn() : Snprintf unsafe {
    let ms = dl.open("msvcrt.dll");
    if ms != null {
        let lib = ms;
        return core.bitcast<Snprintf>(lib.sym("_snprintf"));
    }
    core.bitcast<Snprintf>(dl.c().sym("snprintf"))
}

fn show(*u8 buf, i32 n) unsafe {
    print("{n}: {core.strFromBytes(buf, core.strlen(buf))}");
}

fn main() {
    unsafe {
        let f = snprintfFn();
        let buf = mem.alloc<u8>(256);
        show(buf, f(buf, 256, "plain".cstr()));
        show(buf, f(buf, 256, "%d %s %c %x".cstr(), i32(42), "bismuth", i32(65), u32(255)));
        let i8 small = -3;
        let f32 third = 0.25;
        show(buf, f(buf, 256, "%d %.3f %.2f".cstr(), small, third, 1.5));
        // 10 doubles (more than the 8 vector registers) and 7 ints (more
        // than the integer registers left)
        show(buf, f(buf, 256, "%.1f %.1f %.1f %.1f %.1f %.1f %.1f %.1f %.1f %.1f".cstr(),
            1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0, 9.0, 10.0));
        show(buf, f(buf, 256, "%d %d %d %d %d %d %d".cstr(),
            i32(1), i32(2), i32(3), i32(4), i32(5), i32(6), i32(7)));
        show(buf, f(buf, 256, "%d %.2f %d %.2f %d %.2f %d %.2f %d %.2f".cstr(),
            i32(1), 0.5, i32(2), 1.5, i32(3), 2.5, i32(4), 3.5, i32(5), 4.5));
        // as a struct field, through a pointer, as Wayland's listener and
        // marshal tables hold them
        let t = [f];
        show(buf, t[0](buf, 64, "%s|%5.1f".cstr(), "through a table", 2.5));
        mem.free(buf);
    }
}
