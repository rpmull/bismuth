// error: shader slopeVs: ddx() is a screen-space derivative; it is only available in a fragment stage, not a vertex stage
// error: shader intSlope: ddy takes f32 or vec2 to vec4
struct Out { @position vec4 pos; vec4 color; @flat i32 id; }

@vertex
fn slopeVs(@vertexIndex i32 vid) : Out {
    let x = f32(vid);
    Out { pos: vec4(ddx(x), 0.0, 0.0, 1.0), color: vec4(1.0), id: vid }
}

@fragment
fn intSlope(Out o) : vec4 { vec4(f32(ddy(o.id)), 0.0, 0.0, 1.0) }

fn main() {}
