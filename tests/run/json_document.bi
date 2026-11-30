// json.parseDocument: a document on one tape, read through Nodes. Every
// input is parsed both ways and the Document must read as the Value does:
// the same kinds, numbers, strings, keys and lookups, the same text written
// back, and the same errors at the same places.
import std.encoding.json;

// same walks a Node and a Value side by side (the other ways to reach an
// element are checked with shallow, so a deep document costs no more).
fn same(json.Node n, view json.Value v) : bool {
    if !shallow(n, v) { return false; }
    if n.isNull() != v.isNull() || n.isBool() != v.isBool() || n.isInt() != v.isInt() { return false; }
    if n.isNumber() != v.isNumber() || n.isStr() != v.isStr() { return false; }
    if n.isArray() != v.isArray() || n.isObject() != v.isObject() { return false; }
    if v.isStr() && !n.strIs(v.str() ?? "") { return false; }
    if v.isArray() {
        var i = 0;
        for x in n.items() {
            if !same(x, v[i]) || !shallow(n.at(i), v[i]) { return false; }
            i += 1;
        }
        if i != v.len() { return false; }
    }
    if v.isObject() {
        var i = 0;
        for m in n.members() {
            let want = v.members()[i];
            if m.key() != want.key || !m.keyIs(want.key) || (n.keyAt(i) ?? "?") != want.key { return false; }
            if !same(m.value, want.value) || !shallow(n.at(i), want.value) { return false; }
            // by key: the last member with it, on both sides
            if !n.has(want.key) || !shallow(n.get(want.key), v[want.key]) { return false; }
            i += 1;
        }
        if i != v.len() || n.keys() != v.keys() { return false; }
    }
    // lookups that find nothing give Null on both sides
    same0(n.get("no such key"), v["no such key"]) && same0(n.at(v.len()), v[v.len()]) && same0(n.at(-1), v[-1])
}

fn shallow(json.Node n, view json.Value v) : bool {
    n.kind() == v.kind() && n.len() == v.len() && n.bool() == v.bool() && n.int() == v.int() && n.float() == v.float()
        && n.str() == v.str()
}

fn same0(json.Node n, view json.Value v) : bool { n.isNull() && v.isNull() && n.len() == 0 }

fn check(str text) {
    match json.parse(text) {
        Ok(v) => match json.parseDocument(text) {
            Ok(doc) => {
                let root = doc.root();
                let ok = same(root, v) && root.toJson() == json.stringify(v) && doc.toValue().equals(v)
                    && json.stringify(root.toValue()) == json.stringify(v) && "{doc}" == json.stringify(v);
                let shown = root.toJson();
                print("{ok ? "same" : "DIFFERENT"} {root.kind()} {doc.slots()} slots: {shown.len() > 120 ? "{shown.len()} bytes" : shown}");
            },
            Err(e) => print("DIFFERENT: the document failed: {e.message()}"),
        },
        Err(e) => match json.parseDocument(text) {
            Ok(doc) => print("DIFFERENT: the document parsed: {doc}"),
            Err(f) => print("{e == f ? "same" : "DIFFERENT"} error {f.message()}"),
        },
    }
}

fn main() : void ! json.JsonError {
    // every kind
    let text = "\{\"name\": \"bismuth\", \"version\": 3, \"ratio\": 0.25, \"ok\": true, \"off\": false, \"none\": null,
        \"tags\": [\"a\", \"b\\tc\", \"\\u00e9\\ud83d\\ude00\", \"π ü\"], \"empty\": [], \"obj\": \{\}, \"nested\": \{\"deep\": [[1], [2, [3]]]\},
        \"name\": \"last\"\}";
    let doc = json.parseDocument(text)?;
    let root = doc.root();
    print("{root.kind()} {root.len()} members, {doc.slots()} slots");
    print("name {root.get("name").str() ?? "-"} (keyAt 0: {root.keyAt(0) ?? "-"}), version {root.get("version").int() ?? 0}");
    print("ratio {root.get("ratio").float() ?? 0.0} ok {root.get("ok").bool() ?? false} off {root.get("off").bool() ?? true} none {root.get("none").isNull()} {root.has("none")} {root.has("nothing")}");
    print("tags {root.get("tags").len()}: {root.get("tags").at(1).str() ?? "-"}|{root.get("tags").at(2).str() ?? "-"}|{root.get("tags").at(3).str() ?? "-"}");
    print("deep {root.get("nested").get("deep").at(1).at(1).at(0).int() ?? -1} {root.pointer("/nested/deep/1/1/0")?.int() ?? -1} {root.pointer("/nested/nope") == null}");
    print("missing chains: {root.get("nope").at(3).get("x").int() ?? -1} {root.get("version").get("x").kind()} {root.get("tags").at(9).kind()}");
    print("strIs {root.get("name").strIs("last")} {root.get("name").strIs("bismuth")} {root.get("version").strIs("3")}");
    print("keys {root.keys()}");
    for m in root.members() {
        if m.keyIs("tags") { print("  tags: {m.value}"); }
    }
    print("same as parse: {same(root, json.parse(text)?)}");

    // toValue gives an owned tree to change; the document stays as it was
    var v = root.get("nested").toValue();
    ref v.set("added", json.Value.Int(1));
    print("{json.stringify(v)} | {root.get("nested")}");
    let back = json.parseDocument(json.stringify(doc.toValue()))?;
    print("round trip {back.toValue().equals(doc.toValue())} {back.root().toJson() == root.toJson()}");

    // a Node keeps its document alive
    var List<json.Node> kept = [];
    for i in 0..3 {
        let d = json.parseDocument("[\{\"i\": {i}\}, \"s{i}\"]")?;
        ref kept.push(d.root().at(0));
    }
    print("kept {kept.map(n => n.get("i").int() ?? -1)}");

    // bytes
    let List<u8> bytes = [123, 34, 107, 34, 58, 91, 49, 44, 50, 93, 125];
    let bd = json.parseDocumentBytes(bytes)?;
    print("bytes {bd} {bd.root().get("k").at(1).int() ?? 0}");
    let List<u8> bad = [91, 34, 0xFF, 34, 93];
    let be = json.parseBytes(bad).err();
    let de = json.parseDocumentBytes(bad).err();
    print("bad UTF-8: {de?.message() ?? "-"} (parse: {be?.message() ?? "-"})");

    // numbers
    check("[0, -0, 1, -1, 9223372036854775807, -9223372036854775808, 9223372036854775808, -9223372036854775809]");
    check("[0.1, -2.5e-8, 1e+16, 1.7976931348623157e308, 5e-324, 123456789012345678901234567890, 1.0, 1e2, 2E-2, 0.000001]");
    check("[3.0, 1e400]");
    check("-");
    check("01");
    check("1.");
    check("1e");
    // strings
    check("\"\"");
    check("\"plain\"");
    check("\"\\\" \\\\ \\/ \\b \\f \\n \\r \\t \\u0041 \\u00e9 \\u20ac \\ud834\\udd1e\"");
    check("\"mixed \\u00e9 ü 日本\"");
    check("\"\\ud800\"");
    check("\"\\udc00\"");
    check("\"\\u12\"");
    check("\"\\x\"");
    check("\"tab\there\"");
    check("\"unterminated");
    // containers
    check("[]");
    check("\{\}");
    check("[[], \{\}, [[]], \{\"a\": \{\}\}]");
    check("\{\"a\": 1, \"a\": 2, \"b\": [1, \{\"a\": 3\}], \"a\": 4\}");
    check("\{\"\": 0, \"\\u0061\": 1, \"a\": 2\}");
    check("[1, 2,]");
    check("[1 2]");
    check("\{\"a\" 1\}");
    check("\{\"a\": 1,\}");
    check("\{1: 2\}");
    check("[1, 2");
    check("\{\"a\": 1");
    // literals and the document's end
    check("true");
    check("  null  ");
    check("nul");
    check("tru");
    check("[1] 2");
    check("");
    check("   ");
    check("@");
    // nesting: 512 levels are fine, 513 are not
    check("{"[".repeat(512)}{"]".repeat(512)}");
    check("{"[".repeat(513)}{"]".repeat(513)}");
    check("{"\{\"a\":".repeat(511)}[1]{"\}".repeat(511)}");
    // where an error is
    check("[1,\n 2,\n  x]");
    check("\{\"k\": \"π\", \"z\": tru\}");
}
