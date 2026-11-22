// x >>= n parses (#373): the lexer gives > then >=, joined back here.
struct S { u8 b = 200; }
fn main() {
    var x = -64;
    x >>= 2;
    var u = u32(0x80000000);
    u >>= 4;
    var s = S {};
    s.b >>= 3;
    var List<List<int>> xs = [[1]];
    xs[0][0] <<= 3;
    var List<int> ys = [256];
    ys[0] >>= ys[0] >> 6;
    let ok = x >= -16 && x > -17;
    print("{x} {u:x} {s.b} {xs} {ys} {ok}");
}
