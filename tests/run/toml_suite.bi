// std.encoding.toml against toml-test (github.com/toml-lang/toml-test,
// v1.6.0, MIT; see toml-test/LICENSE): every TOML 1.0 case. Valid
// documents print in toml-test's JSON form, checked against its expected
// JSON when the fixtures were added, and must read back the same after
// encode; invalid ones print their error.
import std.encoding.toml;
import std.io.fs;

fn json(ref StrBuf b, view str s) {
    ref b.writeByte(34);
    var i = 0;
    while i < s.len {
        let c = s.byteAt(i);
        if c == 34 { ref b.write("\\\""); }
        else if c == 92 { ref b.write("\\\\"); }
        else if c < 32 || c == 127 { ref b.write("\\u{int(c):04x}"); }
        else { ref b.writeByte(c); }
        i += 1;
    }
    ref b.writeByte(34);
}

fn dump(ref StrBuf b, view toml.Value v) {
    match v {
        Table(t) => {
            ref b.writeByte(123);
            var first = true;
            for k, x in t {
                if !first { ref b.writeByte(44); }
                first = false;
                json(ref b, k);
                ref b.writeByte(58);
                dump(ref b, x);
            }
            ref b.writeByte(125);
        },
        Array(a) => {
            ref b.writeByte(91);
            var i = 0;
            while i < a.len() {
                if i > 0 { ref b.writeByte(44); }
                dump(ref b, a[i]);
                i += 1;
            }
            ref b.writeByte(93);
        },
        String(s) => {
            ref b.write("{{\"type\":\"string\",\"value\":");
            json(ref b, s);
            ref b.writeByte(125);
        },
        _ => {
            ref b.write("{{\"type\":\"{v.typeName()}\",\"value\":");
            json(ref b, v.str());
            ref b.writeByte(125);
        },
    }
}

fn main() : void ! fs.IoError {
    var good = 0;
    for name in fs.listDir("toml-test/valid")? {
        let text = fs.readText("toml-test/valid/{name}")?;
        match toml.parse(text) {
            Ok(doc) => {
                var b = StrBuf.new();
                dump(ref b, toml.Value.Table(doc));
                print("{name}: {b.str()}");
                match toml.parse(toml.encode(doc)) {
                    Ok(back) => {
                        if back.equals(doc) { good += 1; } else { print("  encode changed {name}"); }
                    },
                    Err(e) => print("  encode broke {name}: {e.message()}"),
                }
            },
            Err(e) => print("{name}: unexpected error {e.message()}"),
        }
    }
    var rejected = 0;
    for name in fs.listDir("toml-test/invalid")? {
        let text = fs.readText("toml-test/invalid/{name}")?;
        match toml.parse(text) {
            Ok(doc) => print("{name}: accepted, should fail"),
            Err(e) => {
                print("{name}: {e.message()}");
                rejected += 1;
            },
        }
    }
    print("{good} valid documents read and round-tripped, {rejected} invalid ones rejected");
}
