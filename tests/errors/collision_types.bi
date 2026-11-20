// error: no overload of cast matches these arguments
// error: vec2 has no method cellSpan
import std.collision;

fn main() {
    let s = collision.Sphere.new(vec3(0), 1.0);
    let hit = collision.Ray2.new(vec2(0), vec2(1, 0)).cast(s);    // a 2D ray and a 3D shape
    var g = collision.Grid<vec2>.new(1.0);                         // grids hold Aabb2 or Aabb3
    let id = ref g.insert(vec2(1, 2));
}
