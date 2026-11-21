// t: the unit test framework of the compiler's own tests (compiler/tests).
// A test module has a function per Go test, taking `ref t.T t`, and a
// `fn register(ref t.Suite s)` that adds them with s.add(name); unittest.bi
// dispatches by name (Bismuth has no function values here).
//
//     fn TestFoldAdd(ref t.T t) {
//         if got != want { t.errorf("fold: got {got}, want {want}"); }
//     }

struct T {
    str name;
    List<str> errors;
    bool skipped;
    str skipReason;

    // errorf records a failure and lets the test go on (Go's t.Errorf).
    fn errorf(ref self, str msg) { ref self.errors.push(msg); }

    // skip marks the test skipped (Go's t.Skip); the test should return.
    fn skip(ref self, str why) {
        self.skipped = true;
        self.skipReason = why;
    }

    fn failed(view self) : bool { self.errors.len() > 0 }
}

fn newT(str name) : T { T { name: name, errors: List<str>(), skipped: false, skipReason: "" } }

struct Suite {
    List<str> names;

    fn add(ref self, str name) { ref self.names.push(name); }
}

fn newSuite() : Suite { Suite { names: List<str>() } }
