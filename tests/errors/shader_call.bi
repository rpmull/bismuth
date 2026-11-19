// error: core.shader: helper is not a shader stage; mark it @vertex, @fragment or @compute(x, y, z)
// error: core.shader needs the name of a function marked @vertex, @fragment or @compute
fn helper() : vec4 { vec4(0.0) }

fn main() {
    let a = core.shader(helper);
    let b = core.shader(1);
}
