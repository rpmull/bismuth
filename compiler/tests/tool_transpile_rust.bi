// tool_transpile_rust: unit tests for mrust (Rust to Bismuth transpiler).

import tests.t;
import mrust.transpile;

fn register(ref t.Suite s) {
    ref s.add("TestRustSmoke");
}

fn run(str name, ref t.T tt) : bool {
    if name == "TestRustSmoke" { TestRustSmoke(ref tt); return true; }
    false
}

fn TestRustSmoke(ref t.T tt) {
    let List<str> args = ["--help"];
    if transpile.rustMain(args) != 0 { ref tt.errorf("--help failed"); }
}
