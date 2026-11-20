// std.encoding.json: parsing into Values, walking them, building them,
// writing compact and pretty, and syntax errors with line:column.
import std.encoding.json;

fn show(str text) {
    match json.parse(text) {
        Ok(v) => print("ok   {json.stringify(v)}"),
        Err(e) => print("err  {e.message()}"),
    }
}

fn main() {
    // values of every kind, escapes and UTF-8
    show("\{\"a\": [1, 2.5, -3, true, false, null], \"s\": \"tab\\tnl\\nq\\\"bs\\\\sl\\/\", \"o\": \{\}, \"e\": []\}");
    show("\"caf\\u00e9 \\u20ac \\ud83d\\ude80 \\u0001\"");
    show("\"raw UTF-8: café € 🚀\"");
    show("  \n\t 42 \r\n ");

    // numbers: Int when exact, Float otherwise
    show("[0, -0, 7, -12, 9223372036854775807, -9223372036854775808, 9223372036854775808]");
    show("[1.0, 0.1, -2.5, 1e3, 1E-2, 1.5e+300, 123456789012345678901234567890, 0.000001, 2.2250738585072014e-308]");
    show("[3.141592653589793, 1e22, 1e23, 5e-324, 0.30000000000000004]");

    // syntax errors
    show("");
    show("[1, 2,]");
    show("[1 2]");
    show("\{\"a\" 1\}");
    show("\{\"a\": 1,\}");
    show("\{a: 1\}");
    show("[01]");
    show("[1.]");
    show("[-]");
    show("[1e]");
    show("[.5]");
    show("[+1]");
    show("[1e999]");
    show("tru");
    show("nul");
    show("[1] [2]");
    show("\"unterminated");
    show("\"bad \\x escape\"");
    show("\"\\u12\"");
    show("\"\\ud800 alone\"");
    show("\"\\udc00\"");
    show("\"tab\tinside\"");
    show("\n\n  \{\"k\": [true,\n    falsy]\}");
    show("\{\"é\": 1, \"x\": @\}");
    show("[\"\xff\"]");
    show("[\"\xc3\x28\"]");
    show("[\"\xe0\x80\xaf\"]");
    show("[\"\xed\xa0\x80\"]");
    show("[\"\xf4\x90\x80\x80\"]");
    show("NaN");

    // nesting limit
    var deep = StrBuf.new();
    for i in 0..600 { ref deep.writeByte(91); }
    show(ref deep.take());

    // walking a document
    let doc = json.parse("\{\"asset\": \{\"version\": \"2.0\"\}, \"nodes\": [\{\"mesh\": 0, \"name\": \"cube\", \"translation\": [1, 2.5, -3]\}, \{\"children\": [0], \"scale\": 2\}], \"count\": 2, \"name\": \"first\", \"name\": \"last\"\}").expect("parse");
    print("version {doc["asset"]["version"].str() ?? "?"}");
    print("mesh {doc["nodes"][0]["mesh"].int() ?? -1}, name {doc["nodes"][0]["name"].str() ?? "-"}");
    print("missing {doc["nodes"][5]["mesh"].int() ?? -1} {doc["nope"]["deeper"][3].isNull()} {doc["count"][0].isNull()}");
    print("translation x {doc["nodes"][0]["translation"][0].float() ?? 0.0} y {doc["nodes"][0]["translation"][1].float() ?? 0.0}");
    print("scale as int {doc["nodes"][1]["scale"].int() ?? -1}, as float {doc["nodes"][1]["scale"].float() ?? 0.0}");
    print("2.5 as int {doc["nodes"][0]["translation"][1].int() == null}");
    print("by position {doc[0]["version"].str() ?? "?"} {doc[2].int() ?? -1}");
    print("duplicate key: last wins: {doc["name"].str() ?? ""}");
    print("kinds {doc.kind()} {doc["nodes"].kind()} {doc["count"].kind()} {doc["asset"]["version"].kind()} {doc["x"].kind()}");
    print("len {doc.len()} {doc["nodes"].len()} {doc["count"].len()}");
    print("has {doc.has("nodes")} {doc.has("nodez")} keys {doc.keys()}");
    var n = 0;
    for node in doc["nodes"] {
        print("node {n}: {node.len()} members, first key {node.keys()[0]}");
        n += 1;
    }
    for m in doc["asset"].members() { print("member {m.key} = {m.value.toJson()}"); }
    var f64 total = 0.0;
    for x in doc["nodes"][0]["translation"].items() { total += x.float() ?? 0.0; }
    print("sum {total}");

    // building one
    var o = json.object();
    ref o.set("name", json.Value.Str("ryan"));
    ref o.set("hp", json.Value.Int(100));
    var tags = json.array();
    ref tags.push(json.Value.Str("a"));
    ref tags.push(json.Value.Float(0.5));
    ref tags.push(json.Value.Null);
    ref o.set("tags", tags);
    ref o.set("hp", json.Value.Int(90));
    ref o.set("empty", json.object());
    ref o.set("none", json.array());
    print(json.stringify(o));
    print(json.pretty(o));
    print(json.pretty(o, indent: 4));
    let r1 = ref o.remove("tags");
    let r2 = ref o.remove("tags");
    print("removed {r1} {r2}: {o.toJson()}");
    print("pretty scalar {json.pretty(json.Value.Int(1))}");

    // writing back what was read: the same text
    let text = "\{\"a\":[1,2.5,-3,true,false,null,\"\\u0000\\u001f\\\"\\\\\"],\"b\":\{\"c\":\{\}\},\"d\":[[]],\"e\":1e+100\}";
    let again = json.stringify(json.parse(text).expect("again"));
    print("{again} same {again == text}");

    // bytes
    let List<u8> bytes = [91, 49, 44, 32, 50, 93];
    print("bytes {json.stringify(json.parseBytes(bytes).expect("bytes"))}");

    // errors carry their position
    match json.parse("[1,\n 2,\n  x]") {
        Ok(v) => print("?"),
        Err(e) => print("line {e.line()} col {e.col()}: {e}"),
    }
}
