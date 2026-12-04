// Decimal text to f64 without strtod (std/core/fmt.bi's parseF64, the
// Eisel-Lemire algorithm): str.parseFloat, json and csv give the same bits
// as the C library's strtod, on edge cases and on generated numbers.
import std.encoding.json;
import std.encoding.csv;
import std.rand;

fn bits(f64 x) : u64 { core.bitcast<u64>(x) }

// same reports whether parseFloat and strtod agree on s (both failing counts).
fn same(str s) : bool unsafe {
    let c = strtod(core.strData(s), mem.null<u8>());
    match s.parseFloat() {
        Ok(v) => bits(v) == bits(c),
        Err(e) => false,
    }
}

fn main() {
    // halfway cases, subnormals, the largest and smallest f64, overflow,
    // underflow, more than 19 digits, and the forms around the digits
    let List<str> edges = [
        "0", "-0", "1", "-1.5", "0.1", "0.30000000000000004", "9007199254740993", "9007199254740995",
        "2.2250738585072011e-308", "2.2250738585072014e-308", "4.9406564584124654e-324", "2.4703282292062327e-324",
        "2.4703282292062328e-324", "1.7976931348623157e308", "1.7976931348623158e308", "1.7976931348623159e308",
        "1e309", "1e-400", "123456789012345678901234567890", "3.14159265358979323846264338327950288", "1e23",
        "1.00000000000000011102230246251565404236316680908203125", "1.00000000000000011102230246251565404236316680908203124",
        ".5", "5.", "+1e+10", "1E-5", "  2.5  ",
    ];
    for s in edges {
        let v = s.parseFloat().or(-1.0);
        print("{s:?} -> {bits(v):016x} {unsafe { same(s.trim()) }}");
    }
    // text that is not a plain decimal still goes through strtod
    for s in ["0x1p3", "inf", "-infinity", "1e", "1.2.3", "", "e5", "."] {
        match s.parseFloat() {
            Ok(v) => print("{s:?} -> {v}"),
            Err(e) => print("{s:?} -> error"),
        }
    }
    // generated: shortest and 17- and 20-digit forms of random f64s, and
    // random digit strings with random exponents
    var r = rand.Rng.new(7);
    var n = 0;
    var bad = 0;
    var buf = StrBuf.new();
    for i in 0..4000 {
        let f = core.bitcast<f64>(ref r.next() & 0x7fefffffffffffffu64);
        ref buf.clear();
        let nd = ref r.range(1, 25);
        for k in 0..nd { ref buf.writeChar(char(u32(ref r.range(48, 57)))); }
        let e = ref r.range(-350, 349);
        for s in ["{f}", "{f:.16e}", "{f:.19e}", "{buf.str()}e{e}"] {
            n += 1;
            if !unsafe { same(s) } {
                bad += 1;
                print("differs from strtod: {s}");
            }
        }
    }
    print("{n} generated, {bad} differ");
    // json and csv read numbers the same way
    let doc = json.parse("[0.30000000000000004, 1.7976931348623157e308, 5e-324, 123456789.123456789]").expect("json");
    for k in 0..4 { print("json {bits(doc[k].float() ?? 0.0):016x}"); }
    for row in csv.parse("0.30000000000000004\n2.2250738585072011e-308\n") {
        print("csv {bits(row[0].parseFloat().or(0.0)):016x}");
    }
}
