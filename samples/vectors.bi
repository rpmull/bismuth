// Vector math from the standard library: vec3 operators, dot, cross,
// length, swizzles, and a small projectile simulation.
//
//   bic run vectors.bi

fn main() -> {
    let a = vec3(1, 2, 3);
    let b = vec3(4, 5, 6);
    print("a + b = {a + b}");
    print("a * 2 = {a * 2.0}");
    print("dot {dot(a, b)}, cross {cross(a, b)}");
    print("|(3, 4, 0)| = {vec3(3, 4, 0).length}");
    print("swizzles: a.xz {a.xz}, a.zyx {a.zyx}");

    // a ball thrown up and forward, stepped at 10 ms until it lands
    let gravity = vec3(0, -9.8, 0);
    var pos = vec3(0, 0, 0);
    var vel = vec3(5, 10, 0);
    let dt = 0.01;
    var steps = 0;
    var peak = 0.0;
    while pos.y >= 0.0 {
        vel = vel + gravity * dt;
        pos = pos + vel * dt;
        if pos.y > peak { peak = pos.y; }
        steps += 1;
    }
    print("landed after {steps} steps at x = {pos.x:.2}, peak height {peak:.2}");
}
