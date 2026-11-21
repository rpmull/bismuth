// error: cannot be serialized: map keys must be str
// error: @serde(skipIfNull) needs a nullable field, not i64
// error: @serde(flatten) needs a struct or a Map<str, V> field, not i64
// error: @serde(nope) is not an option for a field
// error: @serde(renameAll: "Title Case"): use lowercase
// error: of an enum with @serde(tag: ...) can't hold several unnamed values
// error: of an enum with @serde(tag: ...) holds i64: it needs named values, one struct or one Map<str, V>
// error: @serde(other) goes on a variant without data
// error: @serde(untagged) and @serde(tag: ...) don't go together
// error: @serde(content: ...) needs tag: too
import std.encoding.json;

struct Bad {
    @serde(skipIfNull) int a;
    @serde(flatten) int b;
    @serde(nope) int c;
}

@serde(renameAll: "Title Case")
struct Cased { int a; }

@serde(tag: "type")
enum Tagged {
    Pair(int, int),
    One(int),
    @serde(other) Other(int x),
}

@serde(untagged, tag: "t")
enum Both { A, B(int x) }

@serde(content: "c")
enum NoTag { A, B(int x) }

fn main() {
    var m = Map<int, str>();
    ref m.set(1, "one");
    print(json.encode(m));
    print(json.encode(Bad { a: 1, b: 2, c: 3 }));
    print(json.encode(Cased { a: 1 }));
    print(json.encode(Tagged.One(1)));
    print(json.encode(Both.A));
    print(json.encode(NoTag.A));
}
