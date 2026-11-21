// opt_measure: the test of compiler/opt/measure_test.go: static and
// dynamic instruction counts of sample functions before and after
// optimization (informational). Go logs them with t.Logf (shown by
// go test -v); the port prints them when BI_TESTLOG is set, and fails, as
// Go does, only if a sample does not run.

import tests.t;
import tests.opt_helpers as h;
import tests.opt_frontend as fe;
import mir.ir;
import mir.parse;
import mir.interp;
import mopt.opt;
import std.os;

fn logf(view str s) {
    if (os.env("BI_TESTLOG") ?? "") != "" { print(s); }
}

fn sample(ref t.T t, view str src, int level) : ir.Module {
    if level == 0 { return parse.parseModule(src); }
    h.optimized(ref t, src, level)
}

fn TestMeasure(ref t.T t) {
    var xs = List<int>();
    var i = 0;
    while i < 1000 {
        ref xs.push(i * 7);
        i += 1;
    }
    var level = 0;
    while level <= 3 {
        let m = sample(ref t, fe.LIST_SUM_SRC, level);
        if t.failed() { return; }
        var it = interp.newInterpreter(m);
        let l = fe.makeList(ref it, xs);
        let r = h.icall(ref it, m, "sum", [l]);
        if r.err != "" {
            ref t.errorf(r.err);
            return;
        }
        logf("list sum (1000 elems) O{level}: static {opt.countInstrs(h.fnOf(m, "sum"))} instrs, dynamic {it.ops} ops");
        level += 1;
    }
    level = 0;
    while level <= 3 {
        let m = sample(ref t, fe.VEC3_SRC, level);
        if t.failed() { return; }
        var it = interp.newInterpreter(m);
        let p = ref it.alloc(24);
        let q = ref it.alloc(24);
        h.icall(ref it, m, "f", [p, q]);
        let f = h.fnOf(m, "f");
        logf("vec3 f O{level}: static {opt.countInstrs(f)} instrs, dynamic {it.ops} ops, {opt.countOps(f, [ir.OP_LOAD, ir.OP_STORE, ir.OP_MEMCPY, ir.OP_ALLOCA])} memory ops");
        level += 1;
    }
    level = 0;
    while level <= 3 {
        let m = sample(ref t, fe.HIGHER_ORDER_SRC, level);
        if t.failed() { return; }
        var it = interp.newInterpreter(m);
        let arr = ref it.alloc(8 * 1000);
        h.icall(ref it, m, "evens", [arr, 1000]);
        logf("count_if(closure) 1000 elems O{level}: static {opt.countInstrs(h.fnOf(m, "evens"))} instrs, dynamic {it.ops} ops");
        level += 1;
    }
}

fn register(ref t.Suite s) { ref s.add("TestMeasure"); }

fn run(str name, ref t.T tt) : bool {
    if name == "TestMeasure" { TestMeasure(ref tt); return true; }
    false
}
