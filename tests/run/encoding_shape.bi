import std.encoding.shape;
enum Mode { Idle, Run, Jump }
struct Inner { f32 a = 1.0; vec2 b = vec2(1.0, 2.0); Mode m = .Jump; }
struct Ref { @serde(rename: "$prefab") str guid = ""; }
struct S {
    f32 speed = 1.0;
    int count = 2;
    i32 small = 3;
    bool on = true;
    str name = "x";
    Mode m = .Run;
    Inner i = Inner {};
    vec3 p = vec3(0.0, 0.0, 0.0);
    vec4 c = vec4(0.0, 0.0, 0.0, 0.0);
    Ref r = Ref {};
    Map<str, Mode> mm = Map<str, Mode>();
    List<Inner> li = List<Inner>();
    List<Mode> lm = List<Mode>();
    int? maybe = null;
    priv int hidden = 0;
}
fn dump(view shape.Shape s, int n, int depth) {
    let node = s.nodes[n];
    let pad = "  ".repeat(depth);
    print("{pad}{node.kind} names={node.names} lo={node.lo} len={node.len} type={node.typeName} null={node.nullable}");
    for c in node.children { dump(s, c, depth + 1); }
}
fn main() {
    let s = shape.of<S>();
    print("complete {s.complete} nodes {s.nodes.len()}");
    dump(s, 0, 0);
}
