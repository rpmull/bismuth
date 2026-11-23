// json.fromValue's errors (#366): a Value that doesn't fit the type is
// reported as Rust's serde_json::from_value reports it, so a ported API
// answers its clients with the same text, and without a line and column
// (a Value has no text to point into). decode keeps its own wording.
import std.encoding.json;

struct User {
    str name;
    bool admin = false;
    int age = 0;
    u8 level = 0;
    i32 rank = 0;
    List<int> ids = [];
    str? nick = null;
    f64 score = 0.0;
    u64 big = 0;
    char initial = 'x';
}

@serde(denyUnknownFields)
struct Strict {
    int a = 0;
}

enum Color { Red, Blue }

struct Paint {
    Color color = .Red;
}

struct Pair {
    (int, int) p = (0, 0);
}

fn tryUser(str text) {
    let v = json.parse(text).expect("parse");
    match json.fromValue<User>(v) {
        Ok(u) => print("ok {u.name}"),
        Err(e) => print("{e.message()}"),
    }
}

fn main() {
    tryUser("\{\"admin\": true\}");
    tryUser("\{\"name\": 5\}");
    tryUser("\{\"name\": \"a\", \"admin\": \"yes\"\}");
    tryUser("\{\"name\": \"a\", \"age\": 1.5\}");
    tryUser("\{\"name\": \"a\", \"age\": \"3\"\}");
    tryUser("\{\"name\": \"a\", \"level\": 300\}");
    tryUser("\{\"name\": \"a\", \"rank\": null\}");
    tryUser("\{\"name\": \"a\", \"ids\": \{\}\}");
    tryUser("\{\"name\": \"a\", \"ids\": [1, true]\}");
    tryUser("\{\"name\": \"a\", \"nick\": 1\}");
    tryUser("\{\"name\": \"a\", \"score\": \"high\"\}");
    tryUser("\{\"name\": \"a\", \"big\": -1\}");
    tryUser("\{\"name\": \"a\", \"initial\": \"ab\"\}");
    tryUser("\{\"name\": \"a\", \"age\": \"q\\\"uote\\nline\\u0001\"\}");
    tryUser("\{\"name\": \"a\", \"age\": [1]\}");
    tryUser("\{\"name\": \"a\", \"name\": \"b\"\}");
    tryUser("[1, 2]");
    tryUser("\{\"name\": \"fits\", \"age\": 2.0\}");
    match json.fromValue<Strict>(json.parse("\{\"a\": 1, \"z\": 2\}").expect("parse")) {
        Ok(s) => print("ok {s.a}"),
        Err(e) => print("{e.message()}"),
    }
    match json.fromValue<Paint>(json.parse("\{\"color\": \"Green\"\}").expect("parse")) {
        Ok(p) => print("ok {p.color}"),
        Err(e) => print("{e.message()}"),
    }
    match json.fromValue<Paint>(json.parse("\{\"color\": 3\}").expect("parse")) {
        Ok(p) => print("ok {p.color}"),
        Err(e) => print("{e.message()}"),
    }
    match json.fromValue<Pair>(json.parse("\{\"p\": [1]\}").expect("parse")) {
        Ok(p) => print("ok {p.p}"),
        Err(e) => print("{e.message()}"),
    }
    match json.fromValue<Pair>(json.parse("\{\"p\": [1, 2, 3]\}").expect("parse")) {
        Ok(p) => print("ok {p.p}"),
        Err(e) => print("{e.message()}"),
    }
    match json.fromValue<User>(json.parse("\{\"name\": 5\}").expect("parse")) {
        Ok(u) => print("ok"),
        Err(e) => print("as a value: {e} line {e.line()} col {e.col()}"),
    }
    // decode, from text, keeps its wording and position
    match json.decode<User>("\{\"name\": 5\}") {
        Ok(u) => print("ok"),
        Err(e) => print("decode: {e.message()}"),
    }
}
