// std.encoding.json: the Pull parser fed one byte at a time and all at
// once, streams of documents, its errors; Writer.drain for streamed
// output; Value.equals, get, pointer (RFC 6901), toValue and fromValue.
import std.encoding.json;

struct Point {
    int x;
    int y;
}

fn tokenText(view json.Token t) : str {
    match t {
        BeginObject => "\{",
        EndObject => "}",
        BeginArray => "[",
        EndArray => "]",
        Key(k) => "key({k})",
        Str(s) => "str({s})",
        Int(i) => "int({i})",
        Float(f) => "float({f})",
        Bool(b) => "bool({b})",
        Null => "null",
        NeedMore => "more",
        End => "end",
    }
}

// tokens reads text through a Pull fed step bytes at a time.
fn tokens(view str text, int step, bool many) : str {
    var p = json.Pull.new(many);
    let bytes = text.bytes();
    var out = StrBuf.new();
    var at = 0;
    var ends = 0;
    loop {
        match ref p.next() {
            Ok(t) => {
                match t {
                    NeedMore => {
                        if at >= bytes.len {
                            ref p.finish();
                        } else {
                            var chunk = List<u8>();
                            var k = 0;
                            while k < step && at < bytes.len {
                                ref chunk.push(bytes[at]);
                                at += 1;
                                k += 1;
                            }
                            ref p.feed(chunk);
                        }
                        continue;
                    },
                    End => {
                        ends += 1;
                        if many || ends == 1 { ref out.write("end "); }
                        if ends > 10 || (at >= bytes.len && p.buffered() == 0) { break; }
                        if !many && at < bytes.len {
                            // the rest must be whitespace: next() says so once it has come
                            var rest = List<u8>();
                            while at < bytes.len {
                                ref rest.push(bytes[at]);
                                at += 1;
                            }
                            ref p.feed(rest);
                            ref p.finish();
                        }
                        continue;
                    },
                    _ => {},
                }
                ref out.write(tokenText(t));
                ref out.write(" ");
            },
            Err(e) => {
                ref out.write("error {e.message()}");
                break;
            },
        }
    }
    ref out.take()
}

fn main() {
    let doc = " \{\"name\": \"caf\\u00e9 \u{1f600}\", \"n\": [1, -20, 3.5e2, 12345678901234567890, true, false, null], \"o\": \{\}, \"a\": [], \"deep\": [[\{\"k\": \"v\"\}]]\} ";
    let whole = tokens(doc, 1000, false);
    print(whole);
    var same = true;
    for step in [1, 2, 3, 7] { if tokens(doc, step, false) != whole { same = false; } }
    print("same in pieces: {same}");
    print(tokens("42", 1, false));
    print(tokens("tru", 1, false));
    print(tokens("\{\"a\" 1\}", 1, false));
    print(tokens("[1, 2,]", 2, false));
    print(tokens("[1 2]", 1, false));
    print(tokens("\"abc", 1, false));
    print(tokens("\"a\\qb\"", 1, false));
    print(tokens("[01]", 1, false));
    print(tokens("\{\} x", 1, false));
    print(tokens("\{\"a\":1\}\n\{\"a\":2\}\n[3]\n", 3, true));

    // writing in pieces
    var w = json.Writer.new();
    var sent = StrBuf.new();
    ref w.beginArray(3);
    var i = 0;
    while i < 3 {
        ref w.beginObject(1);
        ref w.key("i");
        ref w.writeInt(i);
        ref w.endObject();
        ref sent.write(ref w.drain());
        ref sent.write("|");
        i += 1;
    }
    ref w.endArray();
    ref sent.write(ref w.drain());
    print(sent.str());

    // Value
    let a = json.parse("\{\"x\": 1, \"y\": [1.0, \"s\", null], \"z\": \{\"q\": true\}\}").expect("a");
    let b = json.parse("\{\"z\": \{\"q\": true\}, \"y\": [1, \"s\", null], \"x\": 1.0\}").expect("b");
    let c = json.parse("\{\"z\": \{\"q\": false\}, \"y\": [1, \"s\", null], \"x\": 1\}").expect("c");
    print("equals {a.equals(b)} {a.equals(c)} {json.Value.Int(2).equals(json.Value.Float(2.5))}");
    print("get {json.stringify(a.get("y") ?? json.Value.Null)} {a.get("missing") == null}");
    let ptrDoc = json.parse("\{\"foo\": [\"bar\", \"baz\"], \"\": 0, \"a/b\": 1, \"m~n\": 8, \"k\": \{\"l\": [5, \{\"deep\": \"yes\"\}]\}\}").expect("ptr");
    for ptr in ["", "/foo", "/foo/0", "/foo/1", "/", "/a~1b", "/m~0n", "/k/l/1/deep", "/foo/2", "/foo/01", "/nope", "x"] {
        let v = ptrDoc.pointer(ptr);
        if v == null { print("pointer \"{ptr}\" -> none"); } else { print("pointer \"{ptr}\" -> {json.stringify(v)}"); }
    }
    let pv = json.toValue(Point { x: 3, y: -4 });
    print("toValue {json.stringify(pv)} {pv["y"].int() ?? 0}");
    let pt = json.fromValue<Point>(pv).expect("fromValue");
    print("fromValue {pt.x} {pt.y}");
    match json.fromValue<Point>(json.parse("\{\"x\": 1\}").expect("x")) {
        Ok(q) => print("fromValue {q.x}"),
        Err(e) => print("fromValue error {e.message()}"),
    }
}
