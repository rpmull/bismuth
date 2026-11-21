// unittest: runs the compiler's unit tests (selfhost/tests/*.bi):
//
//     bic run unittest.bi [-v] [-run SUBSTRING]
//
// Each test module registers its tests by name; run dispatches to them.
// Exit status 1 if any test failed. (Add new modules to both lists below.)

import tests.t;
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
}

// run dispatches a test by name to its module.
fn run(str name, ref t.T tt) {
}
