// A decimal literal above int's maximum is an error where it becomes an
// int (#189), instead of wrapping to a negative number. Hex, octal and
// binary literals are bit patterns and may wrap.
// error: 18446744073709551615 does not fit in int
// error: 9223372036854775808 does not fit in int
const BIG = 18446744073709551615;

fn main() {
    let x = 9223372036854775808;
    print("{BIG} {x} {0xFFFFFFFFFFFFFFFF}");
}
