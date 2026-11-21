// unittest: runs the compiler's unit tests (selfhost/tests/*.bi):
//
//     bic run unittest.bi [-v] [-run SUBSTRING]
//
// Each test module registers its tests by name; run dispatches to them.
// Exit status 1 if any test failed. Each area (tests/irtests.bi, ...) lists
// its own tests.

import tests.t;
import tests.irtests;
import tests.opttests;
import tests.betests;
import tests.tooltests;
import std.os;

fn main() {
    let args = os.args();
    var verbose = false;
    var filter = "";
    var i = 1;
    while i < args.len() {
        if args[i] == "-v" { verbose = true; }
        if args[i] == "-run" && i + 1 < args.len() {
            i += 1;
            filter = args[i];
        }
        i += 1;
    }
    var s = t.newSuite();
    register(ref s);
    var pass = 0;
    var fail = 0;
    var skip = 0;
    for name in s.names {
        if filter != "" && !name.contains(filter) { continue; }
        var tt = t.newT(name);
        run(name, ref tt);
        if tt.skipped {
            skip += 1;
            if verbose { print("SKIP {name}: {tt.skipReason}"); }
        } else if tt.failed() {
            fail += 1;
            print("FAIL {name}");
            for e in tt.errors { print("    {e}"); }
        } else {
            pass += 1;
            if verbose { print("ok   {name}"); }
        }
    }
    print("{pass} passed, {fail} failed, {skip} skipped");
    if fail > 0 { os.exit(1); }
}

// register adds every module's tests.
fn register(ref t.Suite s) {
    irtests.register(ref s);
    opttests.register(ref s);
    betests.register(ref s);
    tooltests.register(ref s);
}

// run dispatches a test by name to its module.
fn run(str name, ref t.T tt) {
    if irtests.run(name, ref tt) { return; }
    if opttests.run(name, ref tt) { return; }
    if betests.run(name, ref tt) { return; }
    if tooltests.run(name, ref tt) { return; }
    ref tt.errorf("no such test");
}
