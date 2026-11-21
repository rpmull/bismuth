// tooltests: registers and dispatches this area's unit tests (see tests/t.bi).

import tests.t;

fn register(ref t.Suite s) {
}

// run runs test name if it is this area's, and reports whether it was.
fn run(str name, ref t.T tt) : bool {
    false
}
