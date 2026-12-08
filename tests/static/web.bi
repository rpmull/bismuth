// linked into a web build (#797): libweb.a (web1.c: data and table
// relocations, a constructor, an i64, a call back into Bismuth and one to
// JavaScript), web2.o by --link-static (memcpy, memset, memcmp, strlen)
// and web.js, by @link(js: ...) and --link-js.

@link(static: "libweb.a")
extern c fn c_sum(i32 n) : i32;
@link(static: "libweb.a")
extern c fn c_greeting() : *u8;
@link(static: "libweb.a")
extern c fn c_fill(i32 n) : *u8;
@link(static: "libweb.a")
extern c fn c_big(i64 x) : i64;
@link(static: "libweb.a")
extern c fn c_ctor() : i32;
extern c fn m_test(i32 n) : i32;
@link(js: "web.js")
extern c fn js_notes() : i32;
extern c fn js_twice(i32 x) : i32;

export c fn bi_scale(i32 x) : i32 { x * 10 }

fn cs(*u8 p) : str unsafe { core.strFromBytes(p, core.strlen(p)) }

fn main() {
    print("sum {c_sum(4)} notes {js_notes()}");
    print("ctor {c_ctor()}");
    print("big {c_big(7)}");
    unsafe {
        print("greet {cs(c_greeting())}");
        print("fill {cs(c_fill(5))}");
    }
    print("m {m_test(2)} twice {js_twice(21)}");
}
