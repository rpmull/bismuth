// tool_transpile_go: unit tests for mgo (Go to Bismuth transpiler).

import tests.t;
import mgo.transpile;

fn register(ref t.Suite s) {
    ref s.add("TestGoSmoke");
}

fn run(str name, ref t.T tt) : bool {
    if name == "TestGoSmoke" { TestGoSmoke(ref tt); return true; }
    false
}

fn TestGoSmoke(ref t.T tt) {
    let List<str> args = ["--help"];
    if transpile.goMain(args) != 0 { ref tt.errorf("--help failed"); }
}
