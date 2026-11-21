// C linked statically: libstat.a (stat1.c, stat2.c and unused.c, built
// by tests/rt_cinterop.bi with cc -fPIC beside this file). Code and data
// relocations, an archive's members taken as needed, C calling the
// program (by name and through a pointer) and the program calling C
// through pointers C returns.

@link(static: "libstat.a") extern c fn add3(i32 a, i32 b, i32 c) : i32;
@link(static: "libstat.a") unsafe extern c fn name_of(i32 i) : *u8;
@link(static: "libstat.a") extern c fn sw(i32 x) : i32;
@link(static: "libstat.a") unsafe extern c fn apply(*u8 f, i32 x) : i32;
@link(static: "libstat.a") unsafe extern c fn get_op(i32 i) : *u8;
@link(static: "libstat.a") extern c fn bump_twice() : i32;
@link(static: "libstat.a") unsafe extern c fn format_into(*u8 buf, i32 n, i32 v) : i32;
@link(static: "libstat.a") extern c fn length_of(str s) : i32;
@link(static: "libstat.a") extern c fn has_hook() : i32;

type Op = extern c fn(i32) : i32;

export c fn bis_callback(i32 x) : i32 { x + 100 }

export c fn bis_square(i32 x) : i32 { x * x }

fn cstr(*u8 p) : str unsafe { core.strFromBytes(p, core.strlen(p)) }

fn main() {
    print("add3 {add3(1, 2, 3)}");
    unsafe {
        var i = 0;
        while i < 8 {
            print("name_of {i} {cstr(name_of(i32(i)))} sw {sw(i32(i))}");
            i += 1;
        }
        print("sw 99 {sw(99)}");
        // a Bismuth function to C, and C's functions back
        print("apply square 7 {apply(core.fnAddr(bis_square), 7)}");
        let Op twice = core.bitcast<Op>(get_op(0));
        let Op thrice = core.bitcast<Op>(get_op(1));
        print("twice 21 {twice(21)} thrice 5 {thrice(5)}");
        print("apply thrice 7 {apply(get_op(1), 7)}");
        let buf = core.calloc(1, 64);
        let n = format_into(buf, 64, 42);
        print("format_into {n} {cstr(buf)}");
        core.free(buf);
    }
    print("bump_twice {bump_twice()} {bump_twice()}");
    print("length_of {length_of("bismuth")}");
    print("has_hook {has_hook()}");
}
