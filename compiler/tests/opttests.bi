// opttests: registers and dispatches this area's unit tests (see tests/t.bi):
// the ports of compiler/opt/*_test.go, one module per Go test file.

import tests.t;
import tests.opt_alias;
import tests.opt_dbg;
import tests.opt_deadloop;
import tests.opt_frontend;
import tests.opt_hoistaddr;
import tests.opt_loopvec;
import tests.opt_fuzz;
import tests.opt_measure;
import tests.opt_nocapture;
import tests.opt_passes;
import tests.opt_sroa_fuzz;
import tests.opt_slp;
import tests.opt_stress;
import tests.opt_version;

fn register(ref t.Suite s) {
    opt_alias.register(ref s);
    opt_dbg.register(ref s);
    opt_deadloop.register(ref s);
    opt_frontend.register(ref s);
    opt_hoistaddr.register(ref s);
    opt_loopvec.register(ref s);
    opt_fuzz.register(ref s);
    opt_measure.register(ref s);
    opt_nocapture.register(ref s);
    opt_passes.register(ref s);
    opt_sroa_fuzz.register(ref s);
    opt_slp.register(ref s);
    opt_stress.register(ref s);
    opt_version.register(ref s);
}

// run runs test name if it is this area's, and reports whether it was.
fn run(str name, ref t.T tt) : bool {
    if opt_alias.run(name, ref tt) { return true; }
    if opt_dbg.run(name, ref tt) { return true; }
    if opt_deadloop.run(name, ref tt) { return true; }
    if opt_frontend.run(name, ref tt) { return true; }
    if opt_hoistaddr.run(name, ref tt) { return true; }
    if opt_loopvec.run(name, ref tt) { return true; }
    if opt_fuzz.run(name, ref tt) { return true; }
    if opt_measure.run(name, ref tt) { return true; }
    if opt_nocapture.run(name, ref tt) { return true; }
    if opt_passes.run(name, ref tt) { return true; }
    if opt_sroa_fuzz.run(name, ref tt) { return true; }
    if opt_slp.run(name, ref tt) { return true; }
    if opt_stress.run(name, ref tt) { return true; }
    if opt_version.run(name, ref tt) { return true; }
    false
}
