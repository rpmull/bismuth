// error: shader shade: core.mulHi is not available in shader code
struct Out { @position vec4 pos; vec4 color; }

@fragment
fn shade(Out o) : vec4 {
    core.mulHi(
        u64(3), u64(4));
    o.color
}

fn main() {}
