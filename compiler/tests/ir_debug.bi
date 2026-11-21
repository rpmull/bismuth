// ir_debug: the tests of compiler/ir/debug_test.go (source positions and
// inlined-at chains). Go's ir.Pos {File, Line, Col, Inl} is a packed int
// here (ir.mkPos) and its process-wide file table is the module's
// (Module.fileIndex).

import tests.t;
import mir.ir;
import mir.parse;

fn TestPosRoundTrip(ref t.T t) {
    var m = ir.newModule();
    let p = ir.mkPos(ref m.fileIndex("std/core/list.bi"), 12, 5, 3);
    let s = m.posString(p);
    if s != "std/core/list.bi:12:5 inl=3" {
        ref t.errorf("String: \"{s}\"");
        return;
    }
    let q = parse.parsePos(ref m, s);
    if q != p {
        ref t.errorf("ParsePos(\"{s}\") = {m.posString(q)}");
        return;
    }
    if m.posString(0) != "" || ir.posKnown(0) {
        ref t.errorf("the zero position is unknown and prints as nothing");
        return;
    }
    let a1 = ref m.fileIndex("a.bi");
    let a2 = ref m.fileIndex("a.bi");
    if a1 != a2 || m.fileName(a1) != "a.bi" { ref t.errorf("file table"); }
}

// AddInlines appends the callee's own inlined-at chain under the new call
// site. Go returns the remapping closure; here addInlines returns the site
// and ir.remapInl(p, site, calleeInlines) is the closure.
fn TestAddInlines(ref t.T t) {
    var m = ir.newModule();
    let file = ref m.fileIndex("x.bi");
    var callee = ir.emptyFunc("g", [], ir.VOID);
    ref callee.inlCallee.push("h");
    ref callee.inlCall.push(ir.mkPos(file, 7, 0, 0));
    var f = ir.emptyFunc("f", [], ir.VOID);
    ref f.inlCallee.push("k");
    ref f.inlCall.push(ir.mkPos(file, 1, 0, 0));
    let calleeInlines = callee.inlCallee.len();
    let site = ref f.addInlines(callee, ir.mkPos(file, 20, 0, 0));
    if f.inlCallee.len() != 3 || f.inlCallee[1] != "g" || f.inlCallee[2] != "h" || ir.posInl(f.inlCall[2]) != 2 {
        ref t.errorf("inlines: {f.inlCallee.len()} entries");
        return;
    }
    let got = ir.remapInl(ir.mkPos(file, 3, 0, 0), site, calleeInlines);
    if ir.posInl(got) != 2 {
        ref t.errorf("a callee value: inl={ir.posInl(got)}");
        return;
    }
    let got2 = ir.remapInl(ir.mkPos(file, 9, 0, 1), site, calleeInlines);
    if ir.posInl(got2) != 3 { ref t.errorf("a value the callee inlined from h: inl={ir.posInl(got2)}"); }
}

fn register(ref t.Suite s) {
    ref s.add("TestPosRoundTrip");
    ref s.add("TestAddInlines");
}

fn run(str name, ref t.T tt) : bool {
    if name == "TestPosRoundTrip" { TestPosRoundTrip(ref tt); return true; }
    if name == "TestAddInlines" { TestAddInlines(ref tt); return true; }
    false
}
