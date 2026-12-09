// floatcases: number formatting and parsing, printed the same on every
// target. The UEFI runtime has no C library (std/core/flt_uefi.bi does
// printf's conversions and strtod itself), so rt_targets runs floats.bi
// on Linux and floats_efi.bi under UEFI and compares what the two print.

const DONE = "floats done";

fn run() {
    let List<f64> vals = [
        0.0, -0.0, 1.0, -1.0, 0.1, 0.2, 0.3, 1.0 / 3.0, 2.0 / 3.0, 100.0, 1e21, 1e22, 1e23, 123456789.0,
        5e-324, 1e-320, 2.2250738585072014e-308, 2.2250738585072009e-308, 1.7976931348623157e308,
        3.141592653589793, 2.718281828459045, 0.5, 1.5, 2.5, 0.125, 0.375, 1e-7, 123.456, 9.999999999999999e22,
        4.35, 0.045, 1234.5, 0.000001234, 6.02214076e23, 1.0e100, 299792458.0,
    ];
    for v in vals {
        print("{v} {v:.0} {v:.2} {v:.6} {v:e} {v:.3e} {v:g} {v:.12g} {f32(v)}");
    }
    let List<str> texts = [
        "0", "1", "-2.5", "0.1", "1e23", "8.98846567431158e307", "2.2250738585072011e-308",
        "4.9406564584124654e-324", "2.4703282292062327e-324", "2.4703282292062328e-324", "1e-400", "1e400",
        "0.30000000000000004", "123456789012345678901234567890", "3.14159265358979323846264338327950288",
        "9007199254740993", "9007199254740995", "1.00000000000000011102230246251565404236316680908203125",
        "7.0e-10", "1_000.5", "  42", "inf", "-inf", "nan", "1e", ".5", "5.",
    ];
    for s in texts {
        match s.parseFloat() {
            Ok(v) => print("{s} -> {core.bitcast<int>(v):x} {v}"),
            Err(e) => print("{s} -> error"),
        }
    }
    print(DONE);
}
