// error: shader twoVs: @uniform b: slot 0 is a's too
// error: shader farFs: @uniform(slot: 16): slots are 0 to 15
struct P { vec4 v; }
struct Out { @position vec4 pos; }

@vertex
fn twoVs(@uniform P a, @uniform(slot: 0) P b) : Out { Out { pos: a.v + b.v } }

@fragment
fn farFs(Out o, @uniform(slot: 16) P p) : vec4 { p.v }

fn main() {}
