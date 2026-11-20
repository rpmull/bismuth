// std.encoding.toml: reading values, building and writing documents, errors.
import std.encoding.toml;
import std.io.fs;
import std.time;

fn check(str label, str text) {
    match toml.parse(text) {
        Ok(doc) => print("{label}: ok {doc}"),
        Err(e) => print("{label}: {e.message()}"),
    }
}

fn main() : void ! toml.TomlError {
    // toml_values.toml is beside this file
    let text = fs.readText("toml_values.toml").or("");
    let doc = toml.parse(text)?;
    print("title {doc.getStr("title") ?? "?"}");
    print("ints {doc.getInt("version") ?? 0} {doc.getInt("mask") ?? 0} {doc.getInt("flags") ?? 0} {doc.getInt("big") ?? 0} {doc.getInt("small") ?? 0}");
    print("ratio {doc.getFloat("ratio") ?? 0.0} port as float {doc.at("server.port")?.asFloat() ?? 0.0}");
    let limits = doc.getArray("limits") ?? toml.Array.new();
    var names = List<str>();
    for v in limits { ref names.push(v.str()); }
    print("limits {names.join(" ")} ({limits.len()} {limits[0].typeName()})");
    let started = doc.getDateTime("started");
    if started != null {
        print("started {started} kind {started.kind} hour {started.time.hour} ms {started.time.nano / 1000000} offset {started.offset}s, a {started.date.weekday()}, unix {started.instant()?.secs ?? 0}");
    }
    for key in ["local", "day", "alarm"] {
        let v = doc.get(key);
        if v != null { print("{key}: {v.str()} is {v.typeName()}"); }
    }
    print("motd {doc.getStr("motd")?.replace("\n", "|")?.replace("\t", "<tab>") ?? "?"}");
    print("path {doc.getStr("path") ?? "?"}");
    print("tls {doc.at("server.tls.enabled")?.asBool() ?? false} cert {doc.at("server.tls.cert")?.asStr() ?? "?"} body {doc.at("server.limits.body")?.asInt() ?? 0}");
    print("missing {doc.at("server.nope") == null} {doc.at("title.x") == null} wrong type {doc.getInt("title") == null}");
    let users = doc.getArray("users") ?? toml.Array.new();
    for u in users {
        let t = u.asTable() ?? toml.Table.new();
        let roles = t.getArray("roles") ?? toml.Array.new();
        print("user {t.getStr("name") ?? "?"} with {roles.len()} roles, editor {t.at("profile.editor.name")?.asStr() ?? "-"}");
    }
    var keys = List<str>();
    for k, v in doc { ref keys.push("{k}:{v.typeName()}"); }
    print("{keys.join(" ")}");

    // what encode writes reads back as the same document
    let out = toml.encode(doc);
    printRaw(out);
    let again = toml.parse(out)?;
    print("round trip equal {again.equals(doc)}");

    // building a document; copies of a table share it, deepCopy does not
    var cfg = toml.Table.new();
    ref cfg.set("name", toml.Value.String("demo \"one\"\n"));
    ref cfg.set("odd key", toml.Value.Integer(1));
    var db = toml.Table.new();
    ref db.set("ports", toml.Value.Array(toml.Array.new()));
    ref cfg.set("db", toml.Value.Table(db));
    var alias = db;
    ref alias.set("user", toml.Value.String("root"));
    let snapshot = cfg.deepCopy();
    var ports = db.getArray("ports") ?? toml.Array.new();
    ref ports.push(toml.Value.Integer(5432));
    ref ports.push(toml.Value.Float(1.5));
    ref ports.push(toml.Value.DateTime(toml.DateTime { kind: .LocalDate, date: time.Date { year: 2026, month: 1, day: 2 } }));
    ref cfg.set("odd key", toml.Value.Integer(2));
    printRaw(toml.encode(cfg));
    print("snapshot {snapshot}");
    print("equal {cfg.equals(snapshot)} {snapshot.equals(snapshot.deepCopy())}");

    // errors give line:column
    check("dup key", "a = 1\nb = 2\na = 3\n");
    check("dup table", "[x]\n[y]\n[x]\n");
    check("dotted then header", "[fruit]\napple.color = 'red'\n[fruit.apple]\n");
    check("header then dotted", "[a.b.c]\nz = 1\n[a]\nb.c.t = 2\n");
    check("inline is closed", "a = {{ b = 1 }}\n[a.c]\n");
    check("static array", "a = [{{ b = 1 }}]\n[[a]]\n");
    check("bad value", "x = 1\ny = what\n");
    check("bad date", "d = 2026-02-30\n");
    check("bad escape", "s = \"\\q\"\n");
    check("overflow", "n = 9223372036854775808\n");
    check("leading zero", "n = 012\n");
    check("no newline", "a = 1 b = 2\n");
    check("utf-8 column", "s = \"ä\" ö = 1\n");
    check("crlf ok", "a = 1\r\nb = \"\"\"x\r\ny\"\"\"\r\n");
    check("bare cr", "a = 1\rb = 2\n");
}
