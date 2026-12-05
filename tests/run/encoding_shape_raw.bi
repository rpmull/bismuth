import std.encoding.json;
import std.encoding.shape;

struct WithRaw {
    str name = "";
    json.RawValue payload = {};
    List<json.RawValue> items = [];
}

fn dump(view shape.Shape s, int n, int depth) {
    let node = s.nodes[n];
    let pad = "  ".repeat(depth);
    print("{pad}{node.kind} names={node.names}");
    for c in node.children { dump(s, c, depth + 1); }
}

fn main() {
    let s = shape.of<WithRaw>();
    print("complete {s.complete} nodes {s.nodes.len()}");
    dump(s, 0, 0);
}
