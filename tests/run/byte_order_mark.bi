// This file starts with a UTF-8 byte order mark (EF BB BF), as Windows
// PowerShell 5 and some editors write: bic skips it (#679).
import std.os;

fn main() {
    let n = os.args().len();
    print("ok {n}");
}
