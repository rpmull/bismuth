// T.check and T.clamp of a float truncate toward zero like T(x) (#219).
type Neg = int in -10..-1;   // -10 to -2
type Pos = int in 1..10;     // 1 to 9
fn id(f64 x) : f64 { x }
fn main() {
    print("{u8(id(-0.5))} {u8.clamp(id(-0.5))} {u8.check(id(-0.5))}");
    print("{i8(id(-128.5))} {i8.check(id(-128.5))} {i8.check(id(127.5))}");
    print("{i8.check(id(-129.0))} {i8.check(id(128.0))} {u8.check(id(-1.0))}");
    print("{u64.check(id(-0.5))} {u32.check(id(-0.99))} {int.check(id(-0.5))}");
    print("{Pos.check(id(0.5))} {Pos.check(id(1.5))} {Pos.check(id(10.5))} {Pos.check(id(11.0))}");
    print("{Neg.check(id(-0.5))} {Neg.check(id(-1.5))} {Neg.check(id(-10.5))} {Neg.check(id(-11.0))}");
    print("{Neg.clamp(id(-0.5))} {Pos.clamp(id(0.5))}");
}
