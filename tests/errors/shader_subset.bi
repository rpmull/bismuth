// error: shader shade: strings are not available in shader code
// error: shader shade: f64 is not available on the GPU (Metal has no doubles); use f32
// error: shader shade: new allocates on the heap, which shader code can't use
// error: shader shade: closures are not available in shader code
// error: shader shade: helper calls itself: recursion is not available in shader code
// error: shader shade: null is not available in shader code
// error: shader shade: match is not available in shader code yet; use if
// error: shader shade: char is not available in shader code
struct Out { @position vec4 pos; vec4 color; }
struct Node { f32 v; }

fn helper(f32 x) : f32 { x > 1.0 ? helper(x * 0.5) : x }

@fragment
fn shade(Out o) : vec4 {
    let name = "red";
    let f64 big = 1.0;
    let n = new Node { v: 1.0 };
    let twice = (f32 x) => x * 2.0;
    print("hi");
    let h = helper(o.color.x);
    let f32? maybe = null;
    let k = match 2 { 1 => 1.0, _ => 2.0 };
    let c = 'x';
    o.color
}

fn main() {}
