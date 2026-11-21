// Literals above int's maximum (#189): typed as u64 they keep their value,
// and T.clamp and T.check see the value they say.
const BIG = 18446744073709551615;

fn main() {
    let u64 a = BIG;
    let u64 b = 18446744073709551615;
    let c = u64(9223372036854775808);
    print("{a} {b} {c}");
    print("{i64.check(18446744073709551615).isErr()} {i64.clamp(18446744073709551615)}");
    print("{i64.clamp(9223372036854775808)} {u8.clamp(300)}");
    let m = -9223372036854775808;
    print("{m} {0xFFFFFFFFFFFFFFFF}");
}
