// opt_helpers: the helpers the optimizer's tests share (Go's runPasses,
// sameBehaviour, optimized, loopBlocks, errKind and opt.RunPass).

import tests.t;
import mir.ir;
import mir.parse;
import mir.print as irp;
import mir.verify;
import mir.interp;
import mir.analysis;
import mopt.opt;
import mopt.inline;
import std.os;

// runPass runs the named function pass over every defined function of m
// (Go's opt.RunPass); it returns "" or an error.
fn runPass(ref ir.Module m, view str name) : str {
    if name == "inline" || name == "globaldce" {
        var c = opt.newCtx(mem.take(m), 2, false);
        if name == "inline" { inline.inlineModule(ref c); } else { inline.globalDCE(ref c); }
        m = mem.take(c.m);
        return verify.verifyModule(m);
    }
    let p = opt.passByName(name);
    if p < 0 { return "unknown pass \"{name}\""; }
    var c = opt.newCtx(mem.take(m), 2, false);
    inline.computeAttrs(ref c);
    var err = "";
    var i = 0;
    while i < c.m.funcs.len() {
        if opt.defined(c.m.funcs[i]) {
            var f = opt.takeFunc(ref c, i);
            opt.dispatch(ref c, ref f, p);
            let e = verify.verifyFunc(f);
            opt.putFunc(ref c, i, ref f);
            if e != "" {
                err = "after {name}: {e}";
                break;
            }
        }
        i += 1;
    }
    m = mem.take(c.m);
    err
}

// runPasses parses src, runs the named passes in order on every function
// (verifying after each) and returns the module; on an error t fails.
fn runPasses(ref t.T t, view str src, view List<str> passes) : ir.Module {
    var m = parse.parseModule(src);
    let e = verify.verifyModule(m);
    if e != "" {
        ref t.errorf("input: {e}");
        return m;
    }
    for p in passes {
        let e2 = runPass(ref m, p);
        if e2 != "" {
            ref t.errorf("{p}: {e2}\n{irp.moduleString(m)}");
            return m;
        }
    }
    m
}

// optimized parses src and optimizes it at level with verification.
fn optimized(ref t.T t, view str src, int level) : ir.Module {
    var m = parse.parseModule(src);
    let e = verify.verifyModule(m);
    if e != "" {
        ref t.errorf(e);
        return m;
    }
    var c = opt.newCtx(mem.take(m), level, false);
    c.verify = true;
    let e2 = opt.optimizeWith(ref c, level);
    if e2 != "" { ref t.errorf(e2); }
    mem.take(c.m)
}

// errKind classifies an interpreter error (Go's errKind): the trap kind
// (with the message for panic and abort), exit(n), "undef" for an undefined
// result, "other:..." for anything else.
fn errKind(view str err0) : str {
    if err0 == "" { return ""; }
    if err0 == "result is undef" { return "undef"; }
    var err = stripWraps(err0);
    if err.startsWith("exit(") { return err; }
    let k = colon(err);
    if k > 0 {
        let kind = err.sub(0, k);
        if kind == "panic" || kind == "abort" { return err; }
        if kind == "ub" || kind == "steps" || kind == "depth" || kind == "extern" { return kind; }
    }
    "other:{err}"
}

fn colon(view str s) : int {
    var i = 0;
    while i + 1 < s.len() {
        if s.byteAt(i) == u8(58) && s.byteAt(i + 1) == u8(32) { return i; }
        i += 1;
    }
    -1
}

// stripWraps removes the "fn vN: " prefixes the interpreter wraps a
// callee's error in (Go's errors.As looks through them).
fn stripWraps(view str s0) : str {
    var s = s0;
    while true {
        let sp = indexByte(s, 32);
        if sp <= 0 || sp + 2 >= s.len() || s.byteAt(sp + 1) != u8(118) { break; }
        var j = sp + 2;
        while j < s.len() && s.byteAt(j) >= u8(48) && s.byteAt(j) <= u8(57) { j += 1; }
        if j == sp + 2 || j + 1 >= s.len() || s.byteAt(j) != u8(58) || s.byteAt(j + 1) != u8(32) { break; }
        s = s.sub(j + 2, s.len());
    }
    s
}

fn indexByte(view str s, int c) : int {
    var i = 0;
    while i < s.len() {
        if s.byteAt(i) == u8(c) { return i; }
        i += 1;
    }
    -1
}

fn argsString(view List<int> xs) : str {
    var sb = StrBuf.new();
    ref sb.write("[");
    var i = 0;
    while i < xs.len() {
        if i > 0 { ref sb.write(" "); }
        ref sb.write("{xs[i]}");
        i += 1;
    }
    ref sb.write("]");
    sb.str()
}

// sameBehaviour checks fn on one argument vector before/after (Go's takes
// several; call it once per vector). It reports whether they agree.
fn sameBehaviour(ref t.T t, view ir.Module before, view ir.Module after, view str fname, view List<int> xs) : bool {
    let r0 = interp.interp(before, fname, xs);
    let r1 = interp.interp(after, fname, xs);
    if errKind(r0.err) != errKind(r1.err) || r0.err == "" && r0.r != r1.r || r0.out != r1.out {
        ref t.errorf("{fname}{argsString(xs)}: before ({r0.r} \"{r0.out}\" {r0.err}) after ({r1.r} \"{r1.out}\" {r1.err})\n{irp.moduleString(after)}");
        return false;
    }
    true
}

// fnOf is the function named name (Go's m.Func(name)).
fn fnOf(view ir.Module m, view str name) : ir.Func { m.funcs[m.funcIndex(name)] }

fn hasFn(view ir.Module m, view str name) : bool { m.funcIndex(name) >= 0 }

// loopBlocks lists the blocks of every loop of f.
fn loopBlocks(view ir.Func f) : List<int> {
    let lf = analysis.loops(f, analysis.dominators(f));
    var out = List<int>();
    var l = 0;
    while l < lf.count() {
        for b in lf.blocks[l] { ref out.push(b); }
        l += 1;
    }
    out
}

fn funcText(view ir.Module m, view ir.Func f) : str { irp.funcString(m, f) }

fn modText(view ir.Module m) : str { irp.moduleString(m) }

// short reports whether the long tests run their -short counts (Go's
// testing.Short): they do unless BI_TESTLONG is set, which selects Go's
// full counts.
fn short() : bool { (os.env("BI_TESTLONG") ?? "") == "" }

// icall calls fname on an interpreter whose memory the test prepared (Go's
// it.Call): every call starts without the previous call's error.
fn icall(ref interp.Interpreter it, view ir.Module m, view str fname, view List<int> args) : interp.Result {
    it.failed = false;
    it.msg = "";
    let r = ref it.call(m, fname, args);
    var err = "";
    if it.failed {
        err = it.msg;
    } else if it.rUnd != 0 {
        err = "result is undef";
    }
    interp.Result { r: r, out: it.stdout.str(), err: err }
}

// ops makes an op list for opt.countOps.
fn ops1(int a) : List<int> {
    var l = List<int>();
    ref l.push(a);
    l
}
