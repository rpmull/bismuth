// irtests: registers and dispatches this area's unit tests (see tests/t.bi):
// the ports of compiler/ir/*_test.go.

import tests.t;
import tests.ir_analysis;
import tests.ir_debug;
import tests.ir_parse;

fn register(ref t.Suite s) {
    ir_analysis.register(ref s);
    ir_debug.register(ref s);
    ir_parse.register(ref s);
}

// run runs test name if it is this area's, and reports whether it was.
fn run(str name, ref t.T tt) : bool {
    if ir_analysis.run(name, ref tt) { return true; }
    if ir_debug.run(name, ref tt) { return true; }
    if ir_parse.run(name, ref tt) { return true; }
    false
}
