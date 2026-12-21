// C linked into an OSMX program with bic build --target osmx --link-static
// osmx.o (rt_cinterop.bi, testStaticOsmx): calls both ways with arguments in
// registers and on the stack, and the object's .data, .bss and pointers.

extern c fn osmxc_op(i32 op, i32 a, i32 b, i32 c, i32 d, i32 e) : i32;
extern c fn osmxc_calls() : i32;
extern c fn osmxc_name(i32 i) : i64;

export c fn osmxc_twice(i32 x) : i32 { x * 2 }

fn main() {
    print("plus {osmxc_op(0, 3, 4, 5, 6, 7)} times {osmxc_op(1, 3, 4, 5, 6, 7)} calls {osmxc_calls()}");
    print("names {osmxc_name(0)} {osmxc_name(1)} {osmxc_name(2)}");
}
