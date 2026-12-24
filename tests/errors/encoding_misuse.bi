// Reading a record moves the reader, so the call is marked with ref; a
// field is a view to parse or copy, never a str; and a TOML value is
// checked for its type before it is used as one.
// error: read mutates r: mark the call with ref
// error: type mismatch: expected str, got
// error: ?? needs a nullable value on the left
import std.encoding.csv;
import std.encoding.toml;

fn main() {
    var r = csv.parse("a,b\n");
    let row = r.read();
    for f in csv.parse("x\n") {
        let str s = f[0];
    }
    let doc = toml.parse("n = 1\n").or(toml.Table.new());
    let n = doc.getTable("n").len() ?? 0;
}
