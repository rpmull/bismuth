// opt_dbg: the debugging aids of compiler/opt/dbg_test.go, driven by
// environment variables and skipped without them. TestDbgTBAA and
// TestDbgCover need Go's Ctx.Trace callback (which pass changed which
// function), which the port's Ctx does not have (its trace flag prints
// every pass to stderr instead): they always skip.

import tests.t;
import mir.ir;
import mir.parse;
import mir.print as irp;
import mir.interp;
import mopt.opt;
import mopt.inline;
import std.os;
import std.io.fs;

fn env(str name) : str { os.env(name) ?? "" }

fn atoi(view str s) : int {
    var n = 0;
    var i = 0;
    while i < s.len() {
        let c = int(s.byteAt(i));
        if c < 48 || c > 57 { return n; }
        n = n * 10 + c - 48;
        i += 1;
    }
    n
}

// DBG_IR=file DBG_LEVEL=n DBG_OUT=file: optimize a module and write it out.
fn TestDbgOptimize(ref t.T t) {
    let path = env("DBG_IR");
    if path == "" {
        ref t.skip("DBG_IR not set");
        return;
    }
    let lvl = atoi(env("DBG_LEVEL"));
    var c = opt.newCtx(parse.parseModule(fs.readText(path).or("")), lvl, false);
    c.verify = true;
    let e = opt.optimizeWith(ref c, lvl);
    if e != "" {
        ref t.errorf(e);
        return;
    }
    fs.write(env("DBG_OUT"), irp.moduleString(c.m)).or(());
}

// DBG_PROF=file DBG_LEVEL=n: per-function dynamic profile of main (the
// driver's externs stand in for Go's stubs of isatty, the pthread mutex
// calls, getenv and __errno_location).
fn TestDbgProfile(ref t.T t) {
    let path = env("DBG_PROF");
    if path == "" {
        ref t.skip("DBG_PROF not set");
        return;
    }
    let lvl = atoi(env("DBG_LEVEL"));
    var c = opt.newCtx(parse.parseModule(fs.readText(path).or("")), lvl, false);
    if lvl > 0 {
        let e = opt.optimizeWith(ref c, lvl);
        if e != "" {
            ref t.errorf(e);
            return;
        }
    }
    let m = mem.take(c.m);
    var it = interp.newInterpreter(m);
    it.profileOn = true;
    it.driverExterns = true;
    ref it.call(m, m.entry, List<int>());
    if it.failed { print("error: {it.msg}"); }
    print("total ops {it.ops}");
    // the 15 functions with the most executed values
    var done = List<bool>();
    for x in it.profile { ref done.push(false); }
    var k = 0;
    while k < 15 {
        var best = -1;
        var i = 0;
        while i < it.profile.len() {
            if !done[i] && it.profile[i] > 0 && (best < 0 || it.profile[i] > it.profile[best]) { best = i; }
            i += 1;
        }
        if best < 0 { break; }
        done[best] = true;
        print("{it.profile[best]} {m.funcs[best].name}");
        k += 1;
    }
}

// DBG_TBAA=file: optimize at O2 with TypeBasedAlias and list punning
// functions (needs Ctx.Trace).
fn TestDbgTBAA(ref t.T t) {
    if env("DBG_TBAA") == "" {
        ref t.skip("DBG_TBAA not set");
        return;
    }
    ref t.skip("needs Go's Ctx.Trace callback, which the port does not have");
}

// DBG_PUNALL=file: optimize at O2 with TBAA and every function punning.
fn TestDbgPunAll(ref t.T t) {
    let path = env("DBG_PUNALL");
    if path == "" {
        ref t.skip("DBG_PUNALL not set");
        return;
    }
    var c = opt.newCtx(parse.parseModule(fs.readText(path).or("")), 2, false);
    c.typeBasedAlias = true;
    for f in c.m.funcs { ref c.punning.put(f.name, 1); }
    ref c.refresh();
    inline.computeAttrs(ref c);
    var i = 0;
    while i < c.m.funcs.len() {
        if opt.defined(c.m.funcs[i]) {
            var f = opt.takeFunc(ref c, i);
            opt.cleanup(ref c, ref f, false);
            opt.putFunc(ref c, i, ref f);
        }
        i += 1;
    }
    inline.inlineModule(ref c);
    ref c.refresh();
    i = 0;
    while i < c.m.funcs.len() {
        if opt.defined(c.m.funcs[i]) {
            var f = opt.takeFunc(ref c, i);
            opt.mainPipeline(ref c, ref f);
            opt.putFunc(ref c, i, ref f);
        }
        i += 1;
    }
}

// DBG_COVER=1: how often each pass changes something on fuzz programs
// (needs Ctx.Trace).
fn TestDbgCover(ref t.T t) {
    if env("DBG_COVER") == "" {
        ref t.skip("DBG_COVER not set");
        return;
    }
    ref t.skip("needs Go's Ctx.Trace callback, which the port does not have");
}

fn register(ref t.Suite s) {
    ref s.add("TestDbgOptimize");
    ref s.add("TestDbgProfile");
    ref s.add("TestDbgTBAA");
    ref s.add("TestDbgPunAll");
    ref s.add("TestDbgCover");
}

fn run(str name, ref t.T tt) : bool {
    if name == "TestDbgOptimize" { TestDbgOptimize(ref tt); return true; }
    if name == "TestDbgProfile" { TestDbgProfile(ref tt); return true; }
    if name == "TestDbgTBAA" { TestDbgTBAA(ref tt); return true; }
    if name == "TestDbgPunAll" { TestDbgPunAll(ref tt); return true; }
    if name == "TestDbgCover" { TestDbgCover(ref tt); return true; }
    false
}
