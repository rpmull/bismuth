// opttests: registers and dispatches this area's unit tests (see tests/t.bi):
// the ports of compiler/opt/*_test.go.

import tests.t;
import tests.opt_passes;
import tests.opt_fuzz;
import tests.opt_sroa_fuzz;

fn register(ref t.Suite s) {
    opt_passes.register(ref s);
    opt_fuzz.register(ref s);
    opt_sroa_fuzz.register(ref s);
}

// run runs test name if it is this area's, and reports whether it was.
fn run(str name, ref t.T tt) : bool {
    if opt_passes.run(name, ref tt) { return true; }
    if opt_fuzz.run(name, ref tt) { return true; }
    if opt_sroa_fuzz.run(name, ref tt) { return true; }
    false
}
