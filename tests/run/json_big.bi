// std.encoding.json on a generated document of about 3 MB: parse it,
// write it back compact and pretty, parse what was written, and print
// sizes and checksums, which are the same on every OS.
import std.encoding.json;

fn fnv(view str s) : u64 unsafe {
    var u64 h = 14695981039346656037;
    let p = core.strData(s);
    var i = 0;
    while i < s.len() {
        h = u64.wrap((h ^ u64(p[i])) * 1099511628211);
        i += 1;
    }
    h
}

fn generate(int n) : str {
    var b = StrBuf.withCapacity(n * 280);
    var u64 seed = 12345;
    ref b.write("[\n");
    for i in 0..n {
        seed = u64.wrap(seed * 6364136223846793005 + 1442695040888963407);
        let r = int(seed >> 33);
        if i > 0 { ref b.write(",\n"); }
        ref b.write("  \{\"id\": {i}, \"name\": \"item-{r % 100000}\", \"price\": {r % 100000}.{r % 97}, ");
        ref b.write("\"pos\": [{r % 1000}.5, -{r % 777}.25, {r % 31}e-3], \"active\": {r % 3 == 0}, ");
        ref b.write("\"note\": \"line\\n\\\"quoted\\\" caf\\u00e9 \\ud83d\\ude80 {r % 13}\", ");
        ref b.write("\"tags\": [\"a\", \"bb\", \"ccc\"], \"big\": {r * 1000003}, \"none\": null, ");
        ref b.write("\"nested\": \{\"k\": {r % 5}, \"empty\": [], \"obj\": \{\}\}\}");
    }
    ref b.write("\n]\n");
    ref b.take()
}

fn main() {
    let text = generate(12000);
    let doc = json.parse(text).expect("parse");
    let out = json.stringify(doc);
    let back = json.parse(out).expect("reparse");
    let again = json.stringify(back);
    let pretty = json.pretty(doc);
    let fromPretty = json.stringify(json.parse(pretty).expect("pretty"));
    var active = 0;
    var sum = 0;
    for x in doc {
        if x["active"].bool() ?? false { active += 1; }
        sum += x["nested"]["k"].int() ?? 0;
    }
    print("input {text.len()} bytes, output {out.len()} bytes, pretty {pretty.len()} bytes, {doc.len()} elements");
    print("active {active}, nested sum {sum}, stable {again == out} {fromPretty == out}");
    print("input checksum {fnv(text):x}");
    print("output checksum {fnv(out):x}");
    print("pretty checksum {fnv(pretty):x}");
    print("last {json.stringify(doc[doc.len() - 1])}");
}
