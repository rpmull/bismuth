// error: xs would point into the value of get(...), a temporary freed at the end of this statement
// error: s would point into the value of mk(...), a temporary freed at the end of this statement
import std.encoding.json;

fn mk() : List<int> { [1, 2, 3] }

fn main() {
    let xs = json.parse("\{\"a\":[\"x\",\"y\"]\}")!.get("a")!.items();
    let s = mk().asSlice().sub(0, 2);
    print("{xs.len()} {s}");
}
