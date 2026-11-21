// Arithmetic on typed constants has the constants' type and wraps as at
// run time, so converting it to its own type (or a wider one) gives the
// wrapped value too (#165).

const i8 D = 100;
const u8 B = 200;
const i8 E = D + D;
const u16 W = 65535;

fn main() {
    print("{i8(D + D)} {u8(B * 2)} {u8(B + 56)}");
    let u8 r = B * 2;
    let x = D + D;
    print("{r} {x} {E}");
    print("{i16(D + D)} {u16(B * 2)} {int(~B)} {u8(B << 1)}");
    print("{u16(W + 1)} {i8(-E - 100)}");
    let d = D;
    let b = B;
    print("{i8(d + d)} {u8(b * 2)} {u8(b + 56)} {i16(d + d)}");
}
