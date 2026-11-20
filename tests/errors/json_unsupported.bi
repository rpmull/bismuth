// error: Shape cannot be serialized: only enums without data are written
// error: cannot be serialized: map keys must be str
import std.encoding.json;

enum Shape { Circle(f32 r), Square(f32 side) }

fn main() {
    print(json.encode(Shape.Circle(1.0)));
    var m = Map<int, str>();
    ref m.set(1, "one");
    print(json.encode(m));
}
